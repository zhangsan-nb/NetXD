import CoreWLAN
import Darwin
import Foundation
import Network
import SystemConfiguration

enum ActiveNetwork: Equatable {
    case wifi(signal: Double?)
    case cellular(signal: Double?)
    case offline
}

struct CellularRecoveryState {
    let interfaceName: String?
    let isActive: Bool
    let hasIPv4Address: Bool
    let isDefaultRoute: Bool

    var isRecovered: Bool {
        isActive && hasIPv4Address && isDefaultRoute
    }
}

final class NetworkStateMonitor {
    var onChange: ((ActiveNetwork) -> Void)?

    private let pathMonitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "dev.zeyaosiyu.NetXD.network", qos: .utility)
    private var wifiTimer: DispatchSourceTimer?
    private var lastState: ActiveNetwork?

    private lazy var wifiInterfaceName: String? = {
        CWWiFiClient.shared().interface()?.interfaceName
    }()

    private func cellularInterfaceNames() -> Set<String> {
        guard let preferences = SCPreferencesCreate(nil, "NetXD" as CFString, nil),
              let services = SCNetworkServiceCopyAll(preferences) as? [SCNetworkService] else {
            return []
        }

        var names = Set<String>()
        for service in services {
            guard let interface = SCNetworkServiceGetInterface(service),
                  let bsdName = SCNetworkInterfaceGetBSDName(interface) as String? else {
                continue
            }
            let displayName = (SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?)?.lowercased() ?? ""
            if displayName.contains("eg25") ||
                displayName.contains("qdc507") ||
                displayName.contains("baiwang") {
                names.insert(bsdName)
            }
        }
        return names
    }

    func start() {
        pathMonitor.pathUpdateHandler = { [weak self] _ in
            self?.refresh()
        }
        pathMonitor.start(queue: queue)
        queue.async { [weak self] in self?.refresh() }
    }

    func stop() {
        pathMonitor.cancel()
        onChange = nil
        queue.async { [weak self] in self?.stopWiFiTimer() }
    }

    func activeInterfaceName() -> String? {
        primaryInterfaceName()
    }

    func cellularRecoveryState(
        preferredInterface: String?,
        completion: @escaping (CellularRecoveryState) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            let primary = self.primaryInterfaceName()
            var candidates = self.cellularInterfaceNames()
            if let preferredInterface {
                candidates.insert(preferredInterface)
            }

            let states = self.interfaceLinkStates()
            let selected = candidates.first(where: { name in
                guard let state = states[name] else { return false }
                return state.isActive && self.isLinkActive(name) &&
                    state.hasIPv4Address && primary == name
            }) ?? candidates.first(where: { states[$0] != nil })
                ?? preferredInterface
                ?? candidates.sorted().first
            let link = selected.flatMap { states[$0] }
            let isActive = selected.map { self.isLinkActive($0) } == true &&
                link?.isActive == true
            let result = CellularRecoveryState(
                interfaceName: selected,
                isActive: isActive,
                hasIPv4Address: link?.hasIPv4Address ?? false,
                isDefaultRoute: selected != nil && selected == primary
            )
            DispatchQueue.main.async {
                completion(result)
            }
        }
    }

    func refreshAfterWake() {
        // USB interfaces, DHCP and the default route don't necessarily return
        // at the same moment, so perform a few bounded one-shot checks.
        for delay in [2.0, 10.0, 25.0] {
            queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.refresh()
            }
        }
    }

    private func refresh() {
        let primary = primaryInterfaceName()
        let state: ActiveNetwork

        if primary == nil {
            state = .offline
        } else if primary == wifiInterfaceName {
            state = .wifi(signal: wifiSignal())
        } else if let primary, cellularInterfaceNames().contains(primary) {
            state = .cellular(signal: nil)
        } else {
            // 仅展示本项目关心的 Wi-Fi 与 DJI 4G；其他接口不冒充 4G。
            state = .offline
        }

        updateWiFiTimer(for: state)
        publish(state)
    }

    private func primaryInterfaceName() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "NetXD" as CFString, nil, nil),
              let value = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString)
                as? [String: Any] else {
            return nil
        }
        return value[kSCDynamicStorePropNetPrimaryInterface as String] as? String
    }

    private func isLinkActive(_ interfaceName: String) -> Bool {
        guard let store = SCDynamicStoreCreate(nil, "NetXD.Link" as CFString, nil, nil),
              let value = SCDynamicStoreCopyValue(
                store,
                "State:/Network/Interface/\(interfaceName)/Link" as CFString
              ) as? [String: Any] else {
            return false
        }
        return value[kSCPropNetLinkActive as String] as? Bool == true
    }

    private func interfaceLinkStates() -> [String: (isActive: Bool, hasIPv4Address: Bool)] {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return [:] }
        defer { freeifaddrs(pointer) }

        var result: [String: (isActive: Bool, hasIPv4Address: Bool)] = [:]
        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = current?.pointee {
            let name = String(cString: entry.ifa_name)
            let existing = result[name] ?? (false, false)
            let requiredFlags = UInt32(IFF_UP | IFF_RUNNING)
            let isActive = existing.isActive || (entry.ifa_flags & requiredFlags) == requiredFlags
            let hasIPv4 = existing.hasIPv4Address || hasUsableIPv4Address(entry.ifa_addr)
            result[name] = (isActive, hasIPv4)
            current = entry.ifa_next
        }
        return result
    }

    private func hasUsableIPv4Address(_ address: UnsafeMutablePointer<sockaddr>?) -> Bool {
        guard let address, address.pointee.sa_family == UInt8(AF_INET) else { return false }
        let rawAddress = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
            UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
        }
        // 0.0.0.0 means DHCP has not completed. A 169.254/16 link-local address
        // also does not provide the module-assigned network configuration.
        return rawAddress != 0 && (rawAddress & 0xffff0000) != 0xa9fe0000
    }

    private func wifiSignal() -> Double? {
        guard let interface = CWWiFiClient.shared().interface(),
              interface.powerOn(),
              interface.rssiValue() < 0 else {
            return nil
        }

        // -90 dBm 视为 0，-45 dBm 视为满格，供 SF Symbol 可变图层渲染。
        return min(1, max(0, Double(interface.rssiValue() + 90) / 45))
    }

    private func updateWiFiTimer(for state: ActiveNetwork) {
        if case .wifi = state {
            guard wifiTimer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 10, repeating: 10, leeway: .seconds(2))
            timer.setEventHandler { [weak self] in self?.refresh() }
            wifiTimer = timer
            timer.resume()
        } else {
            stopWiFiTimer()
        }
    }

    private func stopWiFiTimer() {
        wifiTimer?.setEventHandler {}
        wifiTimer?.cancel()
        wifiTimer = nil
    }

    private func publish(_ state: ActiveNetwork) {
        guard state != lastState else { return }
        lastState = state
        DispatchQueue.main.async { [weak self] in
            self?.onChange?(state)
        }
    }

    deinit {
        stop()
    }
}
