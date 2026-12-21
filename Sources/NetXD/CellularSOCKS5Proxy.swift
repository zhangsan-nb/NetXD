import Darwin
import Foundation

enum SOCKSProxyState: Equatable {
    case stopped
    case running(port: UInt16, interfaceName: String?, activeConnections: Int)
    case failed(String)

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}

/// Pure Swift RFC 1928 SOCKS5 TCP proxy bound strictly to loopback (127.0.0.1)
/// and forcing every upstream connection out through the active DJI 4G cellular
/// interface via `IP_BOUND_IF` / `IPV6_BOUND_IF` (zero loop with Clash TUN / VPN).
final class CellularSOCKS5Proxy {
    var onStateChange: ((SOCKSProxyState) -> Void)?
    var interfaceProvider: (() -> String?)?

    private let controlQueue = DispatchQueue(label: "dev.zeyaosiyu.NetXD.socks5-control", qos: .userInitiated)
    private let workerQueue = DispatchQueue(
        label: "dev.zeyaosiyu.NetXD.socks5-workers",
        qos: .userInitiated,
        attributes: .concurrent
    )

    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var boundPort: UInt16 = 1080
    private var isRunningFlag = false

    private let connectionLock = NSLock()
    private var activeClientFDs: Set<Int32> = []
    private var activeUpstreamFDs: Set<Int32> = []
    private var activeConnectionCount: Int = 0

    deinit {
        stop()
    }

    static func clashMergeYAML(
        port: UInt16,
        wifiPort: UInt16? = nil,
        cellularProcessNames: [String] = [],
        wifiProcessNames: [String] = []
    ) -> String {
        let includeWiFi = !wifiProcessNames.isEmpty && wifiPort != nil

        var proxyLines = [
            "  - name: \"DJI-4G\"",
            "    type: socks5",
            "    server: 127.0.0.1",
            "    port: \(port)",
            "    udp: false"
        ]
        if includeWiFi, let wifiPort {
            proxyLines.append(contentsOf: [
                "  - name: \"Mac-WiFi\"",
                "    type: socks5",
                "    server: 127.0.0.1",
                "    port: \(wifiPort)",
                "    udp: false"
            ])
        }

        var groupLines = [
            "  - name: \"DJI-4G 分流\"",
            "    type: select",
            "    proxies:",
            "      - \"DJI-4G\"",
            "      - \"DIRECT\""
        ]
        if includeWiFi {
            groupLines.append(contentsOf: [
                "  - name: \"Mac-WiFi 分流\"",
                "    type: select",
                "    proxies:",
                "      - \"Mac-WiFi\"",
                "      - \"DIRECT\""
            ])
        }

        var rulesLines = [
            "  - \"PROCESS-NAME,NetXD,DIRECT\""
        ]
        if cellularProcessNames.isEmpty && wifiProcessNames.isEmpty {
            rulesLines.append("  # 在 NetXD「App 分流规则」窗口中为应用选择 4G 或 Wi-Fi 后会自动生成对应规则：")
            rulesLines.append("  # - \"PROCESS-NAME,WeChat,DJI-4G 分流\"")
        } else {
            if !cellularProcessNames.isEmpty {
                rulesLines.append("  # 走 4G 流量（需开启 Clash Verge TUN 模式）：")
                for proc in cellularProcessNames {
                    let escaped = proc.replacingOccurrences(of: "\"", with: "")
                    rulesLines.append("  - \"PROCESS-NAME,\(escaped),DJI-4G 分流\"")
                }
            }
            if !wifiProcessNames.isEmpty {
                rulesLines.append("  # 强制走 Wi-Fi（绑定物理 Wi-Fi 网卡，即使主网切 LTE 仍走 Wi-Fi）：")
                for proc in wifiProcessNames {
                    let escaped = proc.replacingOccurrences(of: "\"", with: "")
                    rulesLines.append("  - \"PROCESS-NAME,\(escaped),Mac-WiFi 分流\"")
                }
            }
        }

        return """
        # NetXD 双网分流增量覆写（Clash Verge -> 配置 -> 新建/编辑 Merge 扩展覆写配置）
        # 纯增量追加，完全不影响原有订阅节点与规则
        append-proxies:
        \(proxyLines.joined(separator: "\n"))

        prepend-proxy-groups:
        \(groupLines.joined(separator: "\n"))

        prepend-rules:
        \(rulesLines.joined(separator: "\n"))
        """
    }

    static func quantumultXNode(port: UInt16, wifiPort: UInt16? = nil) -> String {
        var lines = [
            "socks5=127.0.0.1:\(port), fast-open=false, udp-relay=false, tag=DJI-4G"
        ]
        if let wifiPort {
            lines.append("socks5=127.0.0.1:\(wifiPort), fast-open=false, udp-relay=false, tag=Mac-WiFi")
        }
        return lines.joined(separator: "\n")
    }

    func start(port: UInt16) {
        controlQueue.async { [weak self] in
            self?.startLocked(port: port)
        }
    }

    func stop() {
        controlQueue.sync {
            self.stopLocked(publishStopped: true)
        }
    }

    func refreshInterfaceStatus() {
        controlQueue.async { [weak self] in
            guard let self, self.isRunningFlag else { return }
            self.publishRunningStateLocked()
        }
    }

    // MARK: - Listener Lifecycle

    private func startLocked(port: UInt16) {
        stopLocked(publishStopped: false)
        boundPort = port

        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            publish(.failed("创建代理套接字失败 (errno \(errno))"))
            return
        }

        var one: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            if err == EADDRINUSE {
                publish(.failed("端口 \(port) 已被占用，请更换端口"))
            } else {
                publish(.failed("监听端口 \(port) 失败 (errno \(err))"))
            }
            return
        }

        guard Darwin.listen(fd, 128) == 0 else {
            let err = errno
            Darwin.close(fd)
            publish(.failed("启动监听失败 (errno \(err))"))
            return
        }

        listenFD = fd
        isRunningFlag = true

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: controlQueue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingClientsLocked()
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        acceptSource = source
        source.resume()

        publishRunningStateLocked()
    }

    private func stopLocked(publishStopped: Bool) {
        isRunningFlag = false
        if let source = acceptSource {
            source.setEventHandler {}
            source.cancel()
            acceptSource = nil
            listenFD = -1
        } else if listenFD >= 0 {
            Darwin.close(listenFD)
            listenFD = -1
        }

        // Shutdown all active sockets so blocked workers exit immediately.
        connectionLock.lock()
        let clients = activeClientFDs
        let upstreams = activeUpstreamFDs
        connectionLock.unlock()

        for fd in clients { _ = Darwin.shutdown(fd, SHUT_RDWR) }
        for fd in upstreams { _ = Darwin.shutdown(fd, SHUT_RDWR) }

        if publishStopped {
            publish(.stopped)
        }
    }

    private func acceptPendingClientsLocked() {
        guard isRunningFlag, listenFD >= 0 else { return }
        while true {
            var clientAddr = sockaddr_in()
            var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(listenFD, sockPtr, &addrLen)
                }
            }
            if clientFD < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    break
                }
                break
            }

            var one: Int32 = 1
            _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            _ = Darwin.setsockopt(clientFD, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))

            workerQueue.async { [weak self] in
                self?.handleClient(clientFD: clientFD)
            }
        }
    }

    // MARK: - Per-Connection RFC 1928 Handler

    private func handleClient(clientFD: Int32) {
        registerClient(clientFD)
        var upstreamFD: Int32 = -1
        defer {
            if upstreamFD >= 0 {
                unregisterUpstream(upstreamFD)
                Darwin.close(upstreamFD)
            }
            unregisterClient(clientFD)
            Darwin.close(clientFD)
        }

        // 1. Handshake: [VER, NMETHODS, METHODS...]
        guard let header = readExact(fd: clientFD, count: 2, timeoutMs: 8000),
              header[0] == 0x05 else {
            return
        }
        let nMethods = Int(header[1])
        guard nMethods > 0,
              let methods = readExact(fd: clientFD, count: nMethods, timeoutMs: 8000) else {
            return
        }
        guard methods.contains(0x00) else {
            _ = writeAll(fd: clientFD, bytes: [0x05, 0xFF], timeoutMs: 3000)
            return
        }
        guard writeAll(fd: clientFD, bytes: [0x05, 0x00], timeoutMs: 3000) else {
            return
        }

        // 2. Request: [VER, CMD, RSV, ATYP, DST.ADDR, DST.PORT]
        guard let reqHead = readExact(fd: clientFD, count: 4, timeoutMs: 10000),
              reqHead[0] == 0x05 else {
            return
        }
        let cmd = reqHead[1]
        let atyp = reqHead[3]

        guard cmd == 0x01 else {
            sendReply(clientFD: clientFD, code: 0x07) // Command not supported
            return
        }

        let targetHost: String
        let numericFamily: Int32?
        switch atyp {
        case 0x01: // IPv4
            guard let raw = readExact(fd: clientFD, count: 4, timeoutMs: 8000) else { return }
            targetHost = "\(raw[0]).\(raw[1]).\(raw[2]).\(raw[3])"
            numericFamily = AF_INET
        case 0x03: // Domain
            guard let lenBuf = readExact(fd: clientFD, count: 1, timeoutMs: 8000) else { return }
            let domainLen = Int(lenBuf[0])
            guard domainLen > 0,
                  let domainBytes = readExact(fd: clientFD, count: domainLen, timeoutMs: 8000),
                  let domain = String(bytes: domainBytes, encoding: .utf8) else {
                sendReply(clientFD: clientFD, code: 0x04)
                return
            }
            targetHost = domain
            numericFamily = nil
        case 0x04: // IPv6
            guard let raw = readExact(fd: clientFD, count: 16, timeoutMs: 8000) else { return }
            var in6 = in6_addr()
            raw.withUnsafeBytes { bytes in
                _ = memcpy(&in6, bytes.baseAddress!, 16)
            }
            var strBuf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            guard inet_ntop(AF_INET6, &in6, &strBuf, socklen_t(INET6_ADDRSTRLEN)) != nil else {
                sendReply(clientFD: clientFD, code: 0x04)
                return
            }
            targetHost = String(cString: strBuf)
            numericFamily = AF_INET6
        default:
            sendReply(clientFD: clientFD, code: 0x08) // Address type not supported
            return
        }

        guard let portBytes = readExact(fd: clientFD, count: 2, timeoutMs: 8000) else { return }
        let targetPort = (UInt16(portBytes[0]) << 8) | UInt16(portBytes[1])
        guard targetPort > 0 else {
            sendReply(clientFD: clientFD, code: 0x04)
            return
        }

        // 3. Resolve active 4G interface & bind upstream socket strictly to it
        guard let ifaceName = interfaceProvider?(),
              !ifaceName.isEmpty else {
            sendReply(clientFD: clientFD, code: 0x03) // Network unreachable
            return
        }
        let ifIndex = if_nametoindex(ifaceName)
        guard ifIndex != 0 else {
            sendReply(clientFD: clientFD, code: 0x03)
            return
        }

        let (connectedFD, replyCode) = connectBoundUpstream(
            host: targetHost,
            port: targetPort,
            numericFamily: numericFamily,
            interfaceIndex: ifIndex
        )
        guard connectedFD >= 0 else {
            sendReply(clientFD: clientFD, code: replyCode)
            return
        }
        upstreamFD = connectedFD
        registerUpstream(upstreamFD)

        // 4. Send SOCKS5 success reply
        guard sendReply(clientFD: clientFD, code: 0x00) else {
            return
        }

        // 5. Bidirectional TCP relay (single-thread poll loop, handles half-close cleanly)
        relayBidirectional(clientFD: clientFD, upstreamFD: upstreamFD)
    }

    private func connectBoundUpstream(
        host: String,
        port: UInt16,
        numericFamily: Int32?,
        interfaceIndex: UInt32
    ) -> (Int32, UInt8) {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP
        hints.ai_family = numericFamily ?? AF_UNSPEC
        if numericFamily != nil {
            hints.ai_flags = AI_NUMERICHOST
        }

        var resultPtr: UnsafeMutablePointer<addrinfo>?
        let gaiStatus = getaddrinfo(host, String(port), &hints, &resultPtr)
        guard gaiStatus == 0, let first = resultPtr else {
            return (-1, 0x04) // Host unreachable
        }
        defer { freeaddrinfo(first) }

        var lastReplyCode: UInt8 = 0x04
        var current: UnsafeMutablePointer<addrinfo>? = first

        // Prefer IPv4 addresses first, then IPv6, since many LTE APN links are IPv4-first.
        var ordered: [UnsafeMutablePointer<addrinfo>] = []
        while let ptr = current {
            ordered.append(ptr)
            current = ptr.pointee.ai_next
        }
        ordered.sort { lhs, rhs in
            (lhs.pointee.ai_family == AF_INET ? 0 : 1) < (rhs.pointee.ai_family == AF_INET ? 0 : 1)
        }

        for entry in ordered {
            let family = entry.pointee.ai_family
            guard family == AF_INET || family == AF_INET6 else { continue }
            guard let addr = entry.pointee.ai_addr else { continue }

            let fd = Darwin.socket(family, SOCK_STREAM, IPPROTO_TCP)
            guard fd >= 0 else { continue }

            var one: Int32 = 1
            _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            _ = Darwin.setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))

            // Bind strictly to the physical 4G interface (bypasses system default route & Clash TUN).
            var idx = interfaceIndex
            let bindOptResult: Int32
            if family == AF_INET {
                bindOptResult = Darwin.setsockopt(
                    fd,
                    IPPROTO_IP,
                    IP_BOUND_IF,
                    &idx,
                    socklen_t(MemoryLayout<UInt32>.size)
                )
            } else {
                bindOptResult = Darwin.setsockopt(
                    fd,
                    IPPROTO_IPV6,
                    IPV6_BOUND_IF,
                    &idx,
                    socklen_t(MemoryLayout<UInt32>.size)
                )
            }
            guard bindOptResult == 0 else {
                Darwin.close(fd)
                lastReplyCode = 0x03
                continue
            }

            // Non-blocking connect with 8s timeout
            let origFlags = Darwin.fcntl(fd, F_GETFL, 0)
            if origFlags >= 0 {
                _ = Darwin.fcntl(fd, F_SETFL, origFlags | O_NONBLOCK)
            }

            let connResult = Darwin.connect(fd, addr, entry.pointee.ai_addrlen)
            if connResult == 0 {
                if origFlags >= 0 { _ = Darwin.fcntl(fd, F_SETFL, origFlags) }
                return (fd, 0x00)
            }

            if errno == EINPROGRESS {
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let polled = Darwin.poll(&pfd, 1, 8000)
                if polled > 0 {
                    var soErr: Int32 = 0
                    var soErrLen = socklen_t(MemoryLayout<Int32>.size)
                    if Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &soErr, &soErrLen) == 0 && soErr == 0 {
                        if origFlags >= 0 { _ = Darwin.fcntl(fd, F_SETFL, origFlags) }
                        return (fd, 0x00)
                    }
                    lastReplyCode = (soErr == ECONNREFUSED) ? 0x05 : 0x04
                } else {
                    lastReplyCode = 0x06 // TTL / timeout
                }
            } else {
                lastReplyCode = (errno == ECONNREFUSED) ? 0x05 : 0x04
            }

            Darwin.close(fd)
        }

        return (-1, lastReplyCode)
    }

    private func relayBidirectional(clientFD: Int32, upstreamFD: Int32) {
        var buffer = [UInt8](repeating: 0, count: 16384)
        var clientEOF = false
        var upstreamEOF = false

        while !(clientEOF && upstreamEOF) {
            var pfds = [
                pollfd(fd: clientEOF ? -1 : clientFD, events: Int16(POLLIN), revents: 0),
                pollfd(fd: upstreamEOF ? -1 : upstreamFD, events: Int16(POLLIN), revents: 0)
            ]

            let ready = Darwin.poll(&pfds, 2, 180_000) // 3-minute idle timeout
            if ready <= 0 {
                if ready < 0 && errno == EINTR { continue }
                break
            }

            // Client -> Upstream
            if !clientEOF && (pfds[0].revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 {
                let n = Darwin.recv(clientFD, &buffer, buffer.count, 0)
                if n > 0 {
                    if !writeAll(fd: upstreamFD, buffer: buffer, count: n, timeoutMs: 15_000) {
                        break
                    }
                } else {
                    clientEOF = true
                    _ = Darwin.shutdown(upstreamFD, SHUT_WR)
                }
            }

            // Upstream -> Client
            if !upstreamEOF && (pfds[1].revents & Int16(POLLIN | POLLHUP | POLLERR)) != 0 {
                let n = Darwin.recv(upstreamFD, &buffer, buffer.count, 0)
                if n > 0 {
                    if !writeAll(fd: clientFD, buffer: buffer, count: n, timeoutMs: 15_000) {
                        break
                    }
                } else {
                    upstreamEOF = true
                    _ = Darwin.shutdown(clientFD, SHUT_WR)
                }
            }
        }
    }

    // MARK: - Socket I/O Helpers

    @discardableResult
    private func sendReply(clientFD: Int32, code: UInt8) -> Bool {
        let reply: [UInt8] = [0x05, code, 0x00, 0x01, 0, 0, 0, 0, 0, 0]
        return writeAll(fd: clientFD, bytes: reply, timeoutMs: 3000)
    }

    private func readExact(fd: Int32, count: Int, timeoutMs: Int32) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let polled = Darwin.poll(&pfd, 1, timeoutMs)
            guard polled > 0 else {
                if polled < 0 && errno == EINTR { continue }
                return nil
            }
            let n = out.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.recv(fd, base.advanced(by: offset), count - offset, 0)
            }
            if n <= 0 {
                if n < 0 && errno == EINTR { continue }
                return nil
            }
            offset += n
        }
        return out
    }

    private func writeAll(fd: Int32, bytes: [UInt8], timeoutMs: Int32) -> Bool {
        writeAll(fd: fd, buffer: bytes, count: bytes.count, timeoutMs: timeoutMs)
    }

    private func writeAll(fd: Int32, buffer: [UInt8], count: Int, timeoutMs: Int32) -> Bool {
        var offset = 0
        while offset < count {
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let polled = Darwin.poll(&pfd, 1, timeoutMs)
            guard polled > 0 else {
                if polled < 0 && errno == EINTR { continue }
                return false
            }
            let n = buffer.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.send(fd, base.advanced(by: offset), count - offset, 0)
            }
            if n <= 0 {
                if n < 0 && errno == EINTR { continue }
                return false
            }
            offset += n
        }
        return true
    }

    // MARK: - Connection Tracking

    private func registerClient(_ fd: Int32) {
        connectionLock.lock()
        activeClientFDs.insert(fd)
        activeConnectionCount = activeClientFDs.count
        connectionLock.unlock()
        controlQueue.async { [weak self] in
            self?.publishRunningStateLocked()
        }
    }

    private func unregisterClient(_ fd: Int32) {
        connectionLock.lock()
        activeClientFDs.remove(fd)
        activeConnectionCount = activeClientFDs.count
        connectionLock.unlock()
        controlQueue.async { [weak self] in
            self?.publishRunningStateLocked()
        }
    }

    private func registerUpstream(_ fd: Int32) {
        connectionLock.lock()
        activeUpstreamFDs.insert(fd)
        connectionLock.unlock()
    }

    private func unregisterUpstream(_ fd: Int32) {
        connectionLock.lock()
        activeUpstreamFDs.remove(fd)
        connectionLock.unlock()
    }

    private func publishRunningStateLocked() {
        guard isRunningFlag else { return }
        connectionLock.lock()
        let count = activeConnectionCount
        connectionLock.unlock()
        let iface = interfaceProvider?()
        publish(.running(port: boundPort, interfaceName: iface, activeConnections: count))
    }

    private func publish(_ state: SOCKSProxyState) {
        DispatchQueue.main.async { [weak self] in
            self?.onStateChange?(state)
        }
    }
}
