import CoreWLAN
import Darwin
import Foundation
import Network
import Security
import SystemConfiguration

enum ActiveNetwork: Equatable {
    case wifi(signal: Double?)
    case cellular
    case offline
}

enum NetworkRouteTarget: Equatable {
    case wifi
    case cellular
}

enum NetworkRouteSwitchOutcome {
    case switched(NetworkRouteTarget)
    case alreadyActive(NetworkRouteTarget)
    case cancelled
    case unavailable(String)
    case failed(String)
}

struct NetworkSnapshot: Equatable {
    let activeNetwork: ActiveNetwork
    let primaryInterface: String?
    let cellularInterfaces: Set<String>
    let hasActiveCellularLink: Bool

    static let offline = NetworkSnapshot(
        activeNetwork: .offline,
        primaryInterface: nil,
        cellularInterfaces: [],
        hasActiveCellularLink: false
    )
}

struct CellularRecoveryState {
    let interfaceName: String?
    let hasInterface: Bool
    let isActive: Bool
    let hasIPv4Address: Bool
    let isDefaultRoute: Bool

    var isLinkHealthy: Bool {
        hasInterface && isActive && hasIPv4Address
    }

    var isRecovered: Bool {
        isLinkHealthy && isDefaultRoute
    }

    func isSatisfied(requireDefaultRoute: Bool) -> Bool {
        requireDefaultRoute ? isRecovered : isLinkHealthy
    }
}

final class NetworkStateMonitor {
    var onSnapshotChange: ((NetworkSnapshot) -> Void)?

    private let pathMonitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "dev.zeyaosiyu.NetXD.network", qos: .utility)
    private var wifiTimer: DispatchSourceTimer?
    private var lastSnapshot: NetworkSnapshot?
    private var displayAsleep = false

    // Reused across all checks on `queue` (avoids creating a new Mach IPC session every tick).
    private lazy var dynamicStore: SCDynamicStore? = {
        SCDynamicStoreCreate(nil, "NetXD.Monitor" as CFString, nil, nil)
    }()

    // Cached on `queue` and refreshed only on path changes / wake / explicit reload.
    private var cachedCellularInterfaces: Set<String> = []
    private var hasLoadedCellularInterfaces = false

    private lazy var wifiInterfaceName: String? = {
        CWWiFiClient.shared().interface()?.interfaceName
    }()

    private func reloadCellularInterfacesLocked() -> Set<String> {
        guard let preferences = SCPreferencesCreate(nil, "NetXD" as CFString, nil),
              let services = SCNetworkServiceCopyAll(preferences) as? [SCNetworkService] else {
            cachedCellularInterfaces = []
            hasLoadedCellularInterfaces = true
            return []
        }

        var names = Set<String>()
        for service in services {
            guard let interface = SCNetworkServiceGetInterface(service),
                  let bsdName = SCNetworkInterfaceGetBSDName(interface) as String? else {
                continue
            }
            if Self.isCellularInterface(interface) {
                names.insert(bsdName)
            }
        }
        cachedCellularInterfaces = names
        hasLoadedCellularInterfaces = true
        return names
    }

    private func currentCellularInterfacesLocked(forceReload: Bool) -> Set<String> {
        if forceReload || !hasLoadedCellularInterfaces {
            return reloadCellularInterfacesLocked()
        }
        return cachedCellularInterfaces
    }

    static func isCellularInterface(_ interface: SCNetworkInterface) -> Bool {
        let displayName = (SCNetworkInterfaceGetLocalizedDisplayName(interface) as String?)?.lowercased() ?? ""
        return displayName.contains("eg25") ||
            displayName.contains("qdc507") ||
            displayName.contains("baiwang")
    }

    func start() {
        pathMonitor.pathUpdateHandler = { [weak self] _ in
            self?.refresh(reloadInterfaces: true)
        }
        pathMonitor.start(queue: queue)
        queue.async { [weak self] in self?.refresh(reloadInterfaces: true) }
    }

    func stop() {
        pathMonitor.cancel()
        onSnapshotChange = nil
        queue.async { [weak self] in self?.stopWiFiTimer() }
    }

    func setDisplayAsleep(_ asleep: Bool) {
        queue.async { [weak self] in
            guard let self, self.displayAsleep != asleep else { return }
            self.displayAsleep = asleep
            if asleep {
                self.stopWiFiTimer()
            } else {
                self.refresh(reloadInterfaces: false)
            }
        }
    }

    func refreshNow(reloadInterfaces: Bool = true) {
        queue.async { [weak self] in
            self?.refresh(reloadInterfaces: reloadInterfaces)
        }
    }

    func cellularRecoveryState(
        preferredInterface: String?,
        completion: @escaping (CellularRecoveryState) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            let primary = self.primaryInterfaceNameLocked()
            var candidates = self.currentCellularInterfacesLocked(forceReload: true)
            if let preferredInterface {
                candidates.insert(preferredInterface)
            }

            let states = self.interfaceLinkStates()
            let selected = candidates.first(where: { name in
                guard let state = states[name] else { return false }
                return state.isActive && self.isLinkActiveLocked(name) &&
                    state.hasIPv4Address && primary == name
            }) ?? candidates.first(where: { states[$0] != nil })
                ?? preferredInterface
                ?? candidates.sorted().first
            let link = selected.flatMap { states[$0] }
            let hasInterface = link != nil
            let isActive = selected.map { self.isLinkActiveLocked($0) } == true &&
                link?.isActive == true
            let result = CellularRecoveryState(
                interfaceName: selected,
                hasInterface: hasInterface,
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
                self?.refresh(reloadInterfaces: true)
            }
        }
    }

    private func refresh(reloadInterfaces: Bool) {
        let primary = primaryInterfaceNameLocked()
        let cellularSet = currentCellularInterfacesLocked(forceReload: reloadInterfaces)
        let state: ActiveNetwork

        if primary == nil {
            state = .offline
        } else if primary == wifiInterfaceName {
            state = .wifi(signal: quantizedWiFiSignal())
        } else if let primary, cellularSet.contains(primary) {
            state = .cellular
        } else {
            // 仅展示本项目关心的 Wi-Fi 与 DJI 4G；其他接口不冒充 4G。
            state = .offline
        }

        let hasCellularLink: Bool
        if state == .cellular {
            hasCellularLink = true
        } else if cellularSet.isEmpty {
            hasCellularLink = false
        } else {
            let states = interfaceLinkStates()
            hasCellularLink = cellularSet.contains { name in
                guard let link = states[name] else { return false }
                return link.isActive && isLinkActiveLocked(name) && link.hasIPv4Address
            }
        }

        updateWiFiTimer(for: state)
        publish(NetworkSnapshot(
            activeNetwork: state,
            primaryInterface: primary,
            cellularInterfaces: cellularSet,
            hasActiveCellularLink: hasCellularLink
        ))
    }

    private func primaryInterfaceNameLocked() -> String? {
        guard let store = dynamicStore,
              let value = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString)
                as? [String: Any] else {
            return nil
        }
        return value[kSCDynamicStorePropNetPrimaryInterface as String] as? String
    }

    private func isLinkActiveLocked(_ interfaceName: String) -> Bool {
        guard let store = dynamicStore,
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

    /// Quantized to 4 discrete visual levels (0, 1/3, 2/3, 1) to eliminate redundant
    /// status bar redraws when RSSI jitters by 1-2 dBm within the same bar count.
    private func quantizedWiFiSignal() -> Double? {
        guard let interface = CWWiFiClient.shared().interface(),
              interface.powerOn(),
              interface.rssiValue() < 0 else {
            return nil
        }

        let normalized = min(1, max(0, Double(interface.rssiValue() + 90) / 45))
        let levels = Int(ceil(normalized * 3))
        return Double(levels) / 3.0
    }

    private func updateWiFiTimer(for state: ActiveNetwork) {
        if case .wifi = state, !displayAsleep {
            guard wifiTimer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 15, repeating: 15, leeway: .seconds(5))
            timer.setEventHandler { [weak self] in self?.refresh(reloadInterfaces: false) }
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

    private func publish(_ snapshot: NetworkSnapshot) {
        guard snapshot != lastSnapshot else { return }
        lastSnapshot = snapshot
        DispatchQueue.main.async { [weak self] in
            self?.onSnapshotChange?(snapshot)
        }
    }

    deinit {
        stop()
    }
}

/// Switches macOS default route between Wi-Fi and DJI 4G by reordering
/// SystemConfiguration network service priority using native macOS authorization (Touch ID / password).
final class NetworkRouteSwitcher {
    private let queue = DispatchQueue(label: "dev.zeyaosiyu.NetXD.route-switch", qos: .userInitiated)
    private var authRef: AuthorizationRef?

    func switchPrimary(
        to target: NetworkRouteTarget,
        completion: @escaping (NetworkRouteSwitchOutcome) -> Void
    ) {
        queue.async { [weak self] in
            guard let self else { return }
            let outcome = self.performSwitch(to: target)
            DispatchQueue.main.async {
                completion(outcome)
            }
        }
    }

    private func performSwitch(to target: NetworkRouteTarget) -> NetworkRouteSwitchOutcome {
        let wifiBSD = CWWiFiClient.shared().interface()?.interfaceName

        // If switching to Wi-Fi and radio is powered off, turn it on first (no admin needed).
        if target == .wifi, let wifiInterface = CWWiFiClient.shared().interface(), !wifiInterface.powerOn() {
            try? wifiInterface.setPower(true)
        }

        // Pre-flight read without prompting authorization to check availability & current order.
        guard let readPrefs = SCPreferencesCreate(nil, "NetXD.SwitchProbe" as CFString, nil),
              let readSet = SCNetworkSetCopyCurrent(readPrefs),
              let currentOrder = SCNetworkSetGetServiceOrder(readSet) as? [String] else {
            return .failed("无法读取系统网络服务顺序")
        }

        let ids = locateServiceIDs(in: readPrefs, order: currentOrder, wifiBSD: wifiBSD)
        guard let wifiID = ids.wifi else {
            return .unavailable("未找到 Wi-Fi 网络服务")
        }
        guard let cellularID = ids.cellular else {
            return .unavailable("未找到 DJI 4G 网络服务")
        }

        let targetID = (target == .wifi) ? wifiID : cellularID
        let otherID = (target == .wifi) ? cellularID : wifiID

        guard let targetIdx = currentOrder.firstIndex(of: targetID),
              let otherIdx = currentOrder.firstIndex(of: otherID) else {
            return .failed("无法定位网络服务顺序")
        }

        if targetIdx < otherIdx {
            return .alreadyActive(target)
        }

        // Build minimal order update: move target directly ahead of the other service
        // without disturbing Ethernet, VPN, or other services.
        var newOrder = currentOrder
        newOrder.remove(at: targetIdx)
        let insertIndex = newOrder.firstIndex(of: otherID) ?? 0
        newOrder.insert(targetID, at: insertIndex)

        // Obtain native macOS SystemConfiguration authorization (supports Touch ID).
        let authStatus = ensureAuthorization()
        if authStatus == errAuthorizationCanceled {
            return .cancelled
        }
        guard authStatus == errAuthorizationSuccess, let auth = authRef else {
            return .failed("系统网络权限授权失败")
        }

        guard let writePrefs = SCPreferencesCreateWithAuthorization(
            nil,
            "NetXD" as CFString,
            nil,
            auth
        ) else {
            return .failed("无法创建受授权的网络配置会话")
        }

        guard SCPreferencesLock(writePrefs, true) else {
            return .failed("系统网络配置正被占用，请稍后重试")
        }
        defer { SCPreferencesUnlock(writePrefs) }

        guard let writeSet = SCNetworkSetCopyCurrent(writePrefs) else {
            return .failed("无法读取当前网络位置")
        }

        guard SCNetworkSetSetServiceOrder(writeSet, newOrder as CFArray) else {
            return .failed("更新网络服务顺序失败")
        }

        guard SCPreferencesCommitChanges(writePrefs) else {
            return .failed("提交网络配置失败")
        }

        guard SCPreferencesApplyChanges(writePrefs) else {
            return .failed("应用网络配置失败")
        }

        return .switched(target)
    }

    private func locateServiceIDs(
        in prefs: SCPreferences,
        order: [String],
        wifiBSD: String?
    ) -> (wifi: String?, cellular: String?) {
        var wifiID: String?
        var cellularID: String?

        for serviceID in order {
            guard let service = SCNetworkServiceCopy(prefs, serviceID as CFString),
                  let interface = SCNetworkServiceGetInterface(service) else {
                continue
            }
            let bsdName = SCNetworkInterfaceGetBSDName(interface) as String?
            if wifiID == nil, let wifiBSD, bsdName == wifiBSD {
                wifiID = serviceID
            } else if cellularID == nil, NetworkStateMonitor.isCellularInterface(interface) {
                cellularID = serviceID
            }
        }
        return (wifiID, cellularID)
    }

    private func ensureAuthorization() -> OSStatus {
        if authRef == nil {
            var newRef: AuthorizationRef?
            let createStatus = AuthorizationCreate(nil, nil, [], &newRef)
            guard createStatus == errAuthorizationSuccess, let newRef else {
                return createStatus
            }
            authRef = newRef
        }

        guard let auth = authRef else { return errAuthorizationDenied }

        let rightName = "system.services.systemconfiguration.network"
        return rightName.withCString { cString in
            var item = AuthorizationItem(
                name: cString,
                valueLength: 0,
                value: nil,
                flags: 0
            )
            return withUnsafeMutablePointer(to: &item) { itemPtr in
                var rights = AuthorizationRights(count: 1, items: itemPtr)
                let flags: AuthorizationFlags = [.interactionAllowed, .extendRights, .preAuthorize]
                return AuthorizationCopyRights(auth, &rights, nil, flags, nil)
            }
        }
    }

    deinit {
        if let authRef {
            AuthorizationFree(authRef, [])
        }
    }
}
