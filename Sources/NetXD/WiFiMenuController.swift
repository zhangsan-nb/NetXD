import AppKit
import CoreLocation
import CoreWLAN

struct WiFiNetworkItem: Identifiable, Equatable {
    var id: String { ssid }
    let ssid: String
    let rssi: Int
    let signalStrength: Double
    let isSecured: Bool
    let isKnown: Bool
    let bandLabel: String
    let isCurrent: Bool
}

enum WiFiAccessState: Equatable {
    case idle
    case scanning
    case ready(networks: [WiFiNetworkItem], currentSSID: String?, currentRSSI: Int?, currentBand: String?)
    case permissionRequired(message: String)
    case error(message: String)
}

enum WiFiConnectionOutcome {
    case connected(ssid: String)
    case needsPassword(ssid: String)
    case failed(ssid: String, message: String)
}

final class WiFiMenuController: NSObject, CLLocationManagerDelegate {
    var onStateChange: ((WiFiAccessState) -> Void)?
    var onConnectionOutcome: ((WiFiConnectionOutcome) -> Void)?

    private let scanQueue = DispatchQueue(
        label: "dev.zeyaosiyu.NetXD.wifi-scan",
        qos: .userInitiated
    )
    private var networksBySSID: [String: CWNetwork] = [:]
    private var lastScannedItems: [WiFiNetworkItem] = []
    private lazy var locationManager: CLLocationManager = {
        let manager = CLLocationManager()
        manager.delegate = self
        return manager
    }()
    private var authorizationRequestInFlight = false

    /// Ultra-fast (<1 ms) read of current Wi-Fi SSID/RSSI/band with ZERO radio channel scan
    /// and ZERO CoreWLAN CWConfiguration allocation. Preserves any previously scanned list.
    func refreshCurrentConnectionOnly() {
        scanQueue.async { [weak self] in
            guard let self else { return }
            let summary = self.currentConnectionSummary()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let updatedItems = self.lastScannedItems.map { item in
                    WiFiNetworkItem(
                        ssid: item.ssid,
                        rssi: item.rssi,
                        signalStrength: item.signalStrength,
                        isSecured: item.isSecured,
                        isKnown: item.isKnown,
                        bandLabel: item.bandLabel,
                        isCurrent: item.ssid == summary.ssid
                    )
                }
                self.lastScannedItems = updatedItems
                self.onStateChange?(.ready(
                    networks: updatedItems,
                    currentSSID: summary.ssid,
                    currentRSSI: summary.rssi,
                    currentBand: summary.band
                ))
            }
        }
    }

    func currentConnectionSummary() -> (ssid: String?, rssi: Int?, band: String?) {
        guard let interface = CWWiFiClient.shared().interface(),
              interface.powerOn() else {
            return (nil, nil, nil)
        }
        let ssid = interface.ssid()
        let rssiValue = interface.rssiValue()
        let rssi: Int? = rssiValue < 0 ? rssiValue : nil
        let band = Self.bandDescription(interface.wlanChannel()?.channelBand)
        return (ssid, rssi, band)
    }

    func refresh() {
        guard CLLocationManager.locationServicesEnabled() else {
            publishState(.permissionRequired(message: "定位服务已关闭，无法列出附近 Wi-Fi"))
            return
        }

        switch locationManager.authorizationStatus {
        case .notDetermined:
            publishState(.permissionRequired(message: "需要定位权限以列出 Wi-Fi 网络"))
            guard !authorizationRequestInFlight else { return }
            authorizationRequestInFlight = true
            locationManager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            authorizationRequestInFlight = false
            scan()
        case .denied, .restricted:
            authorizationRequestInFlight = false
            publishState(.permissionRequired(message: "需要定位权限以列出附近 Wi-Fi"))
        @unknown default:
            authorizationRequestInFlight = false
            publishState(.permissionRequired(message: "无法确认定位权限状态"))
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorizationRequestInFlight = false
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            scan()
        case .denied, .restricted:
            publishState(.permissionRequired(message: "需要定位权限以列出附近 Wi-Fi"))
        default:
            break
        }
    }

    func connect(to ssid: String, password: String?) {
        guard let network = networksBySSID[ssid],
              let interface = CWWiFiClient.shared().interface() else {
            publishConnection(.failed(ssid: ssid, message: "未找到该 Wi-Fi 网络，请重新扫描"))
            return
        }

        if interface.ssid() == ssid {
            publishConnection(.connected(ssid: ssid))
            return
        }

        let secured = isSecured(network)
        // Calling associate with a nil password can disconnect the current
        // network before CoreWLAN reports that credentials are missing. Keep the
        // existing route alive while the user enters credentials for an unknown SSID.
        if password == nil, secured, !isKnownNetwork(ssid, interface: interface) {
            publishConnection(.needsPassword(ssid: ssid))
            return
        }

        associate(
            interface: interface,
            network: network,
            ssid: ssid,
            password: password,
            promptOnFailure: secured
        )
    }

    func openWiFiSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.WiFi-Settings.extension")!
        NSWorkspace.shared.open(url)
    }

    func openLocationSettings() {
        let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices"
        )!
        NSWorkspace.shared.open(url)
    }

    private func scan() {
        publishState(.scanning)
        scanQueue.async { [weak self] in
            guard let self,
                  let interface = CWWiFiClient.shared().interface() else {
                self?.publishState(.error(message: "未找到 Wi-Fi 接口"))
                return
            }

            do {
                let scanned = try interface.scanForNetworks(withSSID: nil)
                let currentSSID = interface.ssid()
                let currentRSSIRaw = interface.rssiValue()
                let currentRSSI: Int? = currentRSSIRaw < 0 ? currentRSSIRaw : nil
                let currentBand = Self.bandDescription(interface.wlanChannel()?.channelBand)

                let knownSSIDs = self.knownNetworkSSIDs(interface: interface)
                let strongest = Dictionary(grouping: scanned, by: { $0.ssid ?? "" })
                    .compactMapValues { $0.max(by: { $0.rssiValue < $1.rssiValue }) }
                    .filter { !$0.key.isEmpty }

                let sorted = strongest.sorted {
                    if $0.key == currentSSID { return true }
                    if $1.key == currentSSID { return false }
                    return $0.value.rssiValue > $1.value.rssiValue
                }

                let items = sorted.map { ssid, network in
                    WiFiNetworkItem(
                        ssid: ssid,
                        rssi: network.rssiValue,
                        signalStrength: self.normalizedSignal(network.rssiValue),
                        isSecured: self.isSecured(network),
                        isKnown: knownSSIDs.contains(ssid),
                        bandLabel: Self.bandDescription(network.wlanChannel?.channelBand) ?? "Wi-Fi",
                        isCurrent: ssid == currentSSID
                    )
                }

                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.networksBySSID = strongest
                    self.lastScannedItems = items
                    self.onStateChange?(.ready(
                        networks: items,
                        currentSSID: currentSSID,
                        currentRSSI: currentRSSI,
                        currentBand: currentBand
                    ))
                }
            } catch {
                self.publishState(.error(message: "无法扫描 Wi-Fi 网络"))
            }
        }
    }

    private func associate(
        interface: CWInterface,
        network: CWNetwork,
        ssid: String,
        password: String?,
        promptOnFailure: Bool
    ) {
        scanQueue.async { [weak self] in
            do {
                try interface.associate(to: network, password: password)
                self?.publishConnection(.connected(ssid: ssid))
                // Refresh scanned state after switching so currentSSID & signal stay accurate.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    self?.scan()
                }
            } catch {
                if promptOnFailure, password == nil {
                    self?.publishConnection(.needsPassword(ssid: ssid))
                } else {
                    self?.publishConnection(.failed(ssid: ssid, message: "密码错误或无法加入“\(ssid)”"))
                }
            }
        }
    }

    private func knownNetworkSSIDs(interface: CWInterface) -> Set<String> {
        guard let profiles = interface.configuration()?.networkProfiles else { return [] }
        var result = Set<String>()
        for case let profile as CWNetworkProfile in profiles {
            if let ssid = profile.ssid, !ssid.isEmpty {
                result.insert(ssid)
            }
        }
        return result
    }

    private func isKnownNetwork(_ ssid: String, interface: CWInterface) -> Bool {
        knownNetworkSSIDs(interface: interface).contains(ssid)
    }

    private func isSecured(_ network: CWNetwork) -> Bool {
        !network.supportsSecurity(.none)
    }

    private func normalizedSignal(_ rssi: Int) -> Double {
        min(1, max(0, Double(rssi + 90) / 45))
    }

    private static func bandDescription(_ band: CWChannelBand?) -> String? {
        guard let band else { return nil }
        switch band {
        case .band2GHz: return "2.4 GHz"
        case .band5GHz: return "5 GHz"
        case .band6GHz: return "6 GHz"
        case .bandUnknown: return nil
        @unknown default: return nil
        }
    }

    private func publishState(_ state: WiFiAccessState) {
        DispatchQueue.main.async { [weak self] in
            self?.onStateChange?(state)
        }
    }

    private func publishConnection(_ outcome: WiFiConnectionOutcome) {
        DispatchQueue.main.async { [weak self] in
            self?.onConnectionOutcome?(outcome)
        }
    }
}
