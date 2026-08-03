import Darwin
import Foundation

final class NetworkSpeedMonitor {
    var onUpdate: ((UInt64, UInt64) -> Void)?

    private let queue = DispatchQueue(
        label: "dev.zeyaosiyu.NetXD.network-speed",
        qos: .utility
    )
    private var timer: DispatchSourceTimer?
    private var interfaceName = ""
    private var previous: (received: UInt64, transmitted: UInt64, time: TimeInterval)?

    func start(interfaceName: String) {
        if timer != nil, self.interfaceName == interfaceName {
            return
        }
        stop()
        self.interfaceName = interfaceName
        previous = sample(interfaceName: interfaceName).map {
            ($0.received, $0.transmitted, ProcessInfo.processInfo.systemUptime)
        }

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(150))
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.resume()
    }

    func stop() {
        timer?.setEventHandler {}
        timer?.cancel()
        timer = nil
        previous = nil
    }

    private func tick() {
        guard let current = sample(interfaceName: interfaceName) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard let previous, now > previous.time else {
            self.previous = (current.received, current.transmitted, now)
            return
        }

        let elapsed = now - previous.time
        let received = current.received >= previous.received
            ? UInt64(Double(current.received - previous.received) / elapsed) : 0
        let transmitted = current.transmitted >= previous.transmitted
            ? UInt64(Double(current.transmitted - previous.transmitted) / elapsed) : 0
        self.previous = (current.received, current.transmitted, now)

        DispatchQueue.main.async { [weak self] in
            self?.onUpdate?(received, transmitted)
        }
    }

    private func sample(interfaceName: String) -> (received: UInt64, transmitted: UInt64)? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return nil }
        defer { freeifaddrs(first) }

        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            let address = current.pointee.ifa_addr
            if String(cString: current.pointee.ifa_name) == interfaceName,
               address?.pointee.sa_family == UInt8(AF_LINK),
               let rawData = current.pointee.ifa_data {
                let data = rawData.assumingMemoryBound(to: if_data.self).pointee
                return (UInt64(data.ifi_ibytes), UInt64(data.ifi_obytes))
            }
            pointer = current.pointee.ifa_next
        }
        return nil
    }

    deinit {
        stop()
    }
}
