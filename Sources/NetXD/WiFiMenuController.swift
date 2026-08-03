import AppKit
import CoreLocation
import CoreWLAN

final class WiFiMenuController: NSObject, CLLocationManagerDelegate {
    private let submenu = NSMenu(title: "Wi-Fi")
    private let scanQueue = DispatchQueue(
        label: "dev.zeyaosiyu.NetXD.wifi-scan",
        qos: .userInitiated
    )
    private var networksBySSID: [String: CWNetwork] = [:]
    private lazy var locationManager: CLLocationManager = {
        let manager = CLLocationManager()
        manager.delegate = self
        return manager
    }()
    private var authorizationRequestInFlight = false

    func makeMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Wi-Fi", action: nil, keyEquivalent: "")
        item.image = symbol("wifi", signal: 1)
        item.submenu = submenu
        showMessage("打开菜单时扫描网络…")
        return item
    }

    func refresh() {
        guard CLLocationManager.locationServicesEnabled() else {
            showPermissionRequired(message: "定位服务已关闭，无法列出网络")
            return
        }

        switch locationManager.authorizationStatus {
        case .notDetermined:
            showMessage("需要定位权限以列出 Wi-Fi 网络")
            guard !authorizationRequestInFlight else { return }
            authorizationRequestInFlight = true
            locationManager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            authorizationRequestInFlight = false
            scan()
        case .denied, .restricted:
            authorizationRequestInFlight = false
            showPermissionRequired(message: "需要定位权限以列出网络")
        @unknown default:
            authorizationRequestInFlight = false
            showPermissionRequired(message: "无法确认定位权限状态")
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorizationRequestInFlight = false
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            scan()
        case .denied, .restricted:
            showPermissionRequired(message: "需要定位权限以列出网络")
        default:
            break
        }
    }

    private func scan() {
        showMessage("正在扫描网络…")
        scanQueue.async { [weak self] in
            guard let self,
                  let interface = CWWiFiClient.shared().interface() else {
                DispatchQueue.main.async { [weak self] in self?.showMessage("未找到 Wi-Fi 接口") }
                return
            }

            do {
                let scanned = try interface.scanForNetworks(withSSID: nil)
                let currentSSID = interface.ssid()
                let strongest = Dictionary(grouping: scanned, by: { $0.ssid ?? "" })
                    .compactMapValues { $0.max(by: { $0.rssiValue < $1.rssiValue }) }
                    .filter { !$0.key.isEmpty }

                DispatchQueue.main.async { [weak self] in
                    self?.showNetworks(strongest, currentSSID: currentSSID)
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    self?.showScanError(error)
                }
            }
        }
    }

    private func showNetworks(_ networks: [String: CWNetwork], currentSSID: String?) {
        networksBySSID = networks
        submenu.removeAllItems()

        let sorted = networks.sorted {
            if $0.key == currentSSID { return true }
            if $1.key == currentSSID { return false }
            return $0.value.rssiValue > $1.value.rssiValue
        }

        if sorted.isEmpty {
            showMessage("未发现 Wi-Fi 网络")
        } else {
            for (ssid, network) in sorted {
                let item = NSMenuItem(
                    title: ssid,
                    action: #selector(selectNetwork(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = ssid
                item.state = ssid == currentSSID ? .on : .off
                item.image = symbol("wifi", signal: normalizedSignal(network.rssiValue))

                if isSecured(network) {
                    let title = NSMutableAttributedString(string: "\(ssid)  ")
                    let lock = NSImage(
                        systemSymbolName: "lock.fill",
                        accessibilityDescription: "受密码保护"
                    )?.withSymbolConfiguration(.init(pointSize: 9, weight: .regular))
                    if let lock {
                        lock.isTemplate = true
                        let attachment = NSTextAttachment()
                        attachment.image = lock
                        title.append(NSAttributedString(attachment: attachment))
                        item.attributedTitle = title
                    }
                    item.toolTip = "受密码保护"
                }
                submenu.addItem(item)
            }
        }

        submenu.addItem(.separator())
        let settings = NSMenuItem(
            title: "Wi-Fi 设置…",
            action: #selector(openWiFiSettings),
            keyEquivalent: ""
        )
        settings.target = self
        submenu.addItem(settings)
    }

    private func showMessage(_ text: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.submenu.removeAllItems()
            let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
            item.isEnabled = false
            self.submenu.addItem(item)
        }
    }

    private func showPermissionRequired(message text: String) {
        submenu.removeAllItems()
        let message = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        message.isEnabled = false
        submenu.addItem(message)
        submenu.addItem(.separator())

        let settings = NSMenuItem(
            title: "打开隐私与安全性设置…",
            action: #selector(openLocationSettings),
            keyEquivalent: ""
        )
        settings.target = self
        submenu.addItem(settings)
    }

    private func showScanError(_ error: Error) {
        submenu.removeAllItems()
        let message = NSMenuItem(title: "无法扫描 Wi-Fi 网络", action: nil, keyEquivalent: "")
        message.isEnabled = false
        message.toolTip = error.localizedDescription
        submenu.addItem(message)
        submenu.addItem(.separator())

        let retry = NSMenuItem(title: "重新扫描", action: #selector(retryScan), keyEquivalent: "")
        retry.target = self
        submenu.addItem(retry)
    }

    @objc private func retryScan() {
        refresh()
    }

    @objc private func selectNetwork(_ sender: NSMenuItem) {
        guard let ssid = sender.representedObject as? String,
              let network = networksBySSID[ssid],
              let interface = CWWiFiClient.shared().interface() else {
            return
        }
        if interface.ssid() == ssid { return }

        // Calling associate with a nil password can disconnect the current
        // network before CoreWLAN reports that credentials are missing. Keep the
        // existing route alive while the user types credentials for a new SSID.
        if isSecured(network), !isKnownNetwork(ssid, interface: interface) {
            requestPassword(for: network, interface: interface)
            return
        }

        connect(interface: interface, network: network, password: nil, promptOnFailure: isSecured(network))
    }

    private func isKnownNetwork(_ ssid: String, interface: CWInterface) -> Bool {
        guard let profiles = interface.configuration()?.networkProfiles else { return false }
        for case let profile as CWNetworkProfile in profiles {
            if profile.ssid == ssid {
                return true
            }
        }
        return false
    }

    private func connect(
        interface: CWInterface,
        network: CWNetwork,
        password: String?,
        promptOnFailure: Bool
    ) {
        scanQueue.async { [weak self] in
            do {
                try interface.associate(to: network, password: password)
            } catch {
                guard promptOnFailure, password == nil else {
                    DispatchQueue.main.async { [weak self] in
                        self?.showConnectionError(network.ssid ?? "--")
                    }
                    return
                }
                DispatchQueue.main.async { [weak self] in
                    self?.requestPassword(for: network, interface: interface)
                }
            }
        }
    }

    private func requestPassword(for network: CWNetwork, interface: CWInterface) {
        let alert = NSAlert()
        alert.messageText = "输入“\(network.ssid ?? "Wi-Fi")”的密码"
        alert.informativeText = "此网络需要密码才能加入。"
        alert.alertStyle = .informational
        alert.addButton(withTitle: "加入")
        alert.addButton(withTitle: "取消")

        let passwordField = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        passwordField.placeholderString = "密码"
        alert.accessoryView = passwordField

        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        connect(
            interface: interface,
            network: network,
            password: passwordField.stringValue,
            promptOnFailure: false
        )
    }

    private func showConnectionError(_ ssid: String) {
        let alert = NSAlert()
        alert.messageText = "无法加入“\(ssid)”"
        alert.informativeText = "请检查密码或网络状态后重试。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func isSecured(_ network: CWNetwork) -> Bool {
        !network.supportsSecurity(.none)
    }

    private func normalizedSignal(_ rssi: Int) -> Double {
        min(1, max(0, Double(rssi + 90) / 45))
    }

    private func symbol(_ name: String, signal: Double) -> NSImage? {
        let image = NSImage(
            systemSymbolName: name,
            variableValue: signal,
            accessibilityDescription: "Wi-Fi 信号"
        )
        image?.isTemplate = true
        return image?.withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
    }

    @objc private func openWiFiSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.WiFi-Settings.extension")!
        NSWorkspace.shared.open(url)
    }

    @objc private func openLocationSettings() {
        let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices"
        )!
        NSWorkspace.shared.open(url)
    }
}
