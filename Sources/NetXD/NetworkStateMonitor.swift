import CoreWLAN
import Foundation
import Network
import SystemConfiguration

enum ActiveNetwork: Equatable {
    case wifi(signal: Double?)
    case cellular(signal: Double?)
    case offline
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
