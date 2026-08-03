import AppKit
import OSLog

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    // 与 macOS 系统菜单栏 Wi-Fi glyph 的视觉边界一致（约 17 pt 宽）。
    private let menuBarSymbolPointSize: CGFloat = 15

    private var statusItem: NSStatusItem?
    private let networkMonitor = NetworkStateMonitor()
    private let hubManager = DJOneHubManager()
    private let client = DJOneHubClient()
    private let usbResetter = USBDeviceResetter()
    private let wifiMenuController = WiFiMenuController()
    private let speedMonitor = NetworkSpeedMonitor()
    private let cellularSignalQueue = DispatchQueue(
        label: "dev.zeyaosiyu.NetXD.cellular-signal",
        qos: .utility
    )
    private var cellularSignalTimer: DispatchSourceTimer?
    private var menuIsOpen = false
    private var cellularOperatorName: String?
    private var state: ActiveNetwork = .offline
    private var workspaceObservers: [NSObjectProtocol] = []
    private var cellularWasActiveBeforeSleep = false
    private var cellularInterfaceBeforeSleep: String?
    private var wakeRecoveryID: UUID?
    private let recoveryLogger = Logger(
        subsystem: "dev.zeyaosiyu.NetXD",
        category: "WakeRecovery"
    )

    private let networkItem = NSMenuItem(title: "当前网络：检测中…", action: nil, keyEquivalent: "")
    private let speedItem = NSMenuItem(title: "实时网速：--", action: nil, keyEquivalent: "")
    private let signalItem = NSMenuItem(title: "蜂窝信号：--", action: nil, keyEquivalent: "")
    private let registrationItem = NSMenuItem(title: "网络状态：--", action: nil, keyEquivalent: "")
    private let modeItem = NSMenuItem(title: "模块模式：--", action: nil, keyEquivalent: "")
    private let trafficItem = NSMenuItem(title: "本次流量：--", action: nil, keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "NetXDStatusItem"
        statusItem = item
        configureMenu()
        render(.offline)

        networkMonitor.onChange = { [weak self] state in
            self?.setState(state)
        }
        networkMonitor.start()
        hubManager.startIfNeeded()
        observePowerEvents()
    }

    func applicationWillTerminate(_ notification: Notification) {
        networkMonitor.stop()
        stopCellularSignalTimer()
        speedMonitor.stop()
        removePowerEventObservers()
        hubManager.stopIfManaged()
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        statusItem = nil
    }

    private func observePowerEvents() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            center.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.prepareForSleep()
            },
            center.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.recoverAfterWake()
            }
        ]
    }

    private func removePowerEventObservers() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach(center.removeObserver)
        workspaceObservers.removeAll()
    }

    private func prepareForSleep() {
        wakeRecoveryID = nil
        if case .cellular = state {
            cellularWasActiveBeforeSleep = true
            cellularInterfaceBeforeSleep = networkMonitor.activeInterfaceName()
        } else {
            cellularWasActiveBeforeSleep = false
            cellularInterfaceBeforeSleep = nil
        }
        speedMonitor.stop()
        stopCellularSignalTimer()
        hubManager.prepareForSleep()
    }

    private func recoverAfterWake() {
        let recoveryID = UUID()
        wakeRecoveryID = recoveryID
        recoveryLogger.notice("wake_detected")
        networkMonitor.refreshAfterWake()

        // Internet recovery is independent of DJOneHub. Inspect the real link
        // first so a USB re-enumeration can run before DJOneHub claims the device.
        let shouldRecoverCellular = cellularWasActiveBeforeSleep
        cellularWasActiveBeforeSleep = false
        if shouldRecoverCellular {
            beginCellularRecovery(recoveryID: recoveryID)
        } else {
            recoverHubAfterWake(recoveryID: recoveryID, clearsRecovery: true)
        }

        if case .cellular = state {
            startCellularSignalTimer()
        }
    }

    private func beginCellularRecovery(recoveryID: UUID) {
        networkMonitor.cellularRecoveryState(
            preferredInterface: cellularInterfaceBeforeSleep
        ) { [weak self] recoveryState in
            guard let self, self.wakeRecoveryID == recoveryID else { return }

            if recoveryState.isRecovered || recoveryState.isActive {
                self.recoverHubAfterWake(recoveryID: recoveryID, clearsRecovery: false)
                self.waitForCellularRecovery(
                    recoveryID: recoveryID,
                    linkDeadline: .now() + 5,
                    deadline: .now() + 20,
                    didReboot: false
                )
                return
            }

            self.recoveryLogger.notice("usb_reenumeration_requested")
            self.usbResetter.reenumerateDJIModule { [weak self] status in
                guard let self, self.wakeRecoveryID == recoveryID else { return }
                let succeeded = status == 0
                self.recoveryLogger.notice(
                    "usb_reenumeration_result succeeded=\(succeeded) status=\(status)"
                )
                self.recoverHubAfterWake(recoveryID: recoveryID, clearsRecovery: false)

                // A successful re-enumeration follows the clean physical-plug
                // path, which currently takes about 21 seconds end-to-end.
                let recoveryWindow = succeeded ? 25.0 : 20.0
                let fastFailureWindow = succeeded ? recoveryWindow : 5.0
                self.waitForCellularRecovery(
                    recoveryID: recoveryID,
                    linkDeadline: .now() + fastFailureWindow,
                    deadline: .now() + recoveryWindow,
                    didReboot: false
                )
            }
        }
    }

    private func recoverHubAfterWake(recoveryID: UUID, clearsRecovery: Bool) {
        hubManager.recoverAfterWake { [weak self] in
            guard let self else { return }
            self.recoveryLogger.notice("hub_started")
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                self?.refreshDJOneHub()
            }

            if clearsRecovery, self.wakeRecoveryID == recoveryID {
                self.wakeRecoveryID = nil
            }
        }
    }

    private func waitForCellularRecovery(
        recoveryID: UUID,
        linkDeadline: DispatchTime,
        deadline: DispatchTime,
        didReboot: Bool
    ) {
        guard wakeRecoveryID == recoveryID else { return }
        networkMonitor.cellularRecoveryState(
            preferredInterface: cellularInterfaceBeforeSleep
        ) { [weak self] recoveryState in
            guard let self, self.wakeRecoveryID == recoveryID else { return }
            let interfaceName = recoveryState.interfaceName ?? "none"
            self.recoveryLogger.info(
                "network_check interface=\(interfaceName, privacy: .public) active=\(recoveryState.isActive) ipv4=\(recoveryState.hasIPv4Address) default_route=\(recoveryState.isDefaultRoute)"
            )

            if recoveryState.isRecovered {
                self.recoveryLogger.notice(
                    "recovery_completed interface=\(interfaceName, privacy: .public) rebooted=\(didReboot)"
                )
                self.wakeRecoveryID = nil
                self.networkMonitor.refreshAfterWake()
                self.startCellularSignalTimer()
                return
            }

            let shouldKeepWaiting = .now() < deadline &&
                (didReboot || recoveryState.isActive || .now() < linkDeadline)
            if shouldKeepWaiting {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                    self?.waitForCellularRecovery(
                        recoveryID: recoveryID,
                        linkDeadline: linkDeadline,
                        deadline: deadline,
                        didReboot: didReboot
                    )
                }
                return
            }

            if didReboot {
                self.recoveryLogger.error("recovery_timeout after_module_reboot")
                self.wakeRecoveryID = nil
                self.networkMonitor.refreshAfterWake()
                return
            }

            self.recoveryLogger.notice("module_reboot_requested")
            self.client.waitUntilAvailable(deadline: .now() + 10) { [weak self] available in
                guard let self else { return }
                guard available else {
                    DispatchQueue.main.async {
                        guard self.wakeRecoveryID == recoveryID else { return }
                        self.recoveryLogger.error("recovery_timeout hub_unavailable")
                        self.wakeRecoveryID = nil
                    }
                    return
                }
                self.client.rebootModule { [weak self] succeeded in
                    DispatchQueue.main.async {
                        guard let self, self.wakeRecoveryID == recoveryID else { return }
                        self.recoveryLogger.notice("module_reboot_result succeeded=\(succeeded)")
                        self.waitForCellularRecovery(
                            recoveryID: recoveryID,
                            linkDeadline: .now(),
                            deadline: .now() + 40,
                            didReboot: true
                        )
                    }
                }
            }
        }
    }

    private func configureMenu() {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false

        [
            networkItem, speedItem, signalItem, registrationItem, modeItem, trafficItem
        ].forEach {
            $0.isEnabled = true
            menu.addItem($0)
        }

        menu.addItem(.separator())
        menu.addItem(wifiMenuController.makeMenuItem())
        menu.addItem(.separator())

        let openItem = NSMenuItem(
            title: "打开 DJOneHub…",
            action: #selector(openDJOneHub),
            keyEquivalent: ""
        )
        openItem.target = self
        menu.addItem(openItem)

        let refreshItem = NSMenuItem(
            title: "刷新状态",
            action: #selector(refreshDJOneHub),
            keyEquivalent: "r"
        )
        refreshItem.target = self
        menu.addItem(refreshItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        menuIsOpen = true
        updateNetworkMenuItem()
        updateLiveSpeed()
        refreshDJOneHub()
        wifiMenuController.refresh()
    }

    func menuDidClose(_ menu: NSMenu) {
        menuIsOpen = false
        speedMonitor.stop()
        speedMonitor.onUpdate = nil
    }

    private func setState(_ newState: ActiveNetwork) {
        state = newState
        if case .cellular = newState {
            startCellularSignalTimer()
            refreshCellularSignal()
        } else {
            stopCellularSignalTimer()
            cellularOperatorName = nil
        }
        render(newState)
        if menuIsOpen {
            updateLiveSpeed()
        }
    }

    private func render(_ state: ActiveNetwork) {
        guard let button = statusItem?.button else { return }

        let symbolName: String
        let variableValue: Double
        switch state {
        case .wifi(let signal):
            symbolName = "wifi"
            variableValue = signal ?? 1
            button.title = ""
        case .cellular(let signal):
            symbolName = "cellularbars"
            variableValue = signal ?? 1
            button.title = " LTE"
        case .offline:
            symbolName = "airplane"
            variableValue = 1
            button.title = ""
        }

        let image = NSImage(
            systemSymbolName: symbolName,
            variableValue: variableValue,
            accessibilityDescription: networkDescription
        )
        let configuration = NSImage.SymbolConfiguration(
            pointSize: menuBarSymbolPointSize,
            weight: .regular
        )
        button.image = image?.withSymbolConfiguration(configuration)
        button.image?.isTemplate = true
        button.imagePosition = .imageLeft
        button.toolTip = networkDescription
        updateNetworkMenuItem()
    }

    private var networkDescription: String {
        switch state {
        case .wifi: return "Wi-Fi"
        case .cellular:
            if let cellularOperatorName {
                return "DJI 4G · \(cellularOperatorName)"
            }
            return "DJI 4G"
        case .offline: return "离线"
        }
    }

    private func updateNetworkMenuItem() {
        networkItem.title = "当前网络：\(networkDescription)"
    }

    private func updateLiveSpeed() {
        let hasActiveNetwork: Bool
        switch state {
        case .wifi, .cellular:
            hasActiveNetwork = true
        case .offline:
            hasActiveNetwork = false
        }

        guard hasActiveNetwork,
              let interfaceName = networkMonitor.activeInterfaceName() else {
            speedItem.isHidden = true
            speedMonitor.stop()
            return
        }

        speedItem.isHidden = false
        speedItem.title = "实时网速：正在计算…"

        speedMonitor.onUpdate = { [weak self] received, transmitted in
            guard let self else { return }
            self.speedItem.title =
                "实时网速：↓\(self.formatRate(received))  ↑\(self.formatRate(transmitted))"
        }
        speedMonitor.start(interfaceName: interfaceName)
    }

    private func startCellularSignalTimer() {
        guard cellularSignalTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: cellularSignalQueue)
        timer.schedule(deadline: .now() + 10, repeating: 10, leeway: .seconds(2))
        timer.setEventHandler { [weak self] in self?.refreshCellularSignal() }
        cellularSignalTimer = timer
        timer.resume()
    }

    private func stopCellularSignalTimer() {
        cellularSignalTimer?.setEventHandler {}
        cellularSignalTimer?.cancel()
        cellularSignalTimer = nil
    }

    private func refreshCellularSignal() {
        client.fetchCellularSignal { [weak self] dbm in
            guard let self, let dbm else { return }
            let normalized = min(1, max(0, Double(dbm + 110) / 50))
            DispatchQueue.main.async { [weak self] in
                guard let self, case .cellular = self.state else { return }
                let newState = ActiveNetwork.cellular(signal: normalized)
                self.state = newState
                self.render(newState)
            }
        }
    }

    @objc private func refreshDJOneHub() {
        cellularOperatorName = nil
        updateNetworkMenuItem()
        signalItem.title = "蜂窝信号：正在读取…"
        registrationItem.title = "网络状态：正在读取…"
        modeItem.title = "模块模式：正在读取…"
        trafficItem.title = "本次流量：正在读取…"

        client.fetchSnapshot { [weak self] result in
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case .failure:
                    self.showDJOneHubOffline()
                case .success(let snapshot):
                    self.show(snapshot)
                }
            }
        }
    }

    private func show(_ snapshot: DJOneHubSnapshot) {
        guard snapshot.moduleDetected else {
            show4GNotDetected()
            return
        }

        set4GDetailsHidden(false)
        cellularOperatorName = operatorDisplayName(
            snapshot.operatorName,
            networkMode: snapshot.networkMode
        )
        updateNetworkMenuItem()
        if let signal = snapshot.signalDBM {
            signalItem.title = "蜂窝信号：\(signal) dBm"
        } else {
            signalItem.title = "蜂窝信号：--"
        }
        registrationItem.title = "网络状态：\(snapshot.networkMode) · \(snapshot.registration)"
        modeItem.title = "模块模式：\(modeDescription(snapshot.usbMode, simInserted: snapshot.simInserted))"

        if let received = snapshot.receivedBytes, let transmitted = snapshot.transmittedBytes {
            updateTrafficItem(received: received, transmitted: transmitted)
        } else {
            trafficItem.isHidden = false
            trafficItem.title = "本次流量：--"
        }
    }

    private func showDJOneHubOffline() {
        show4GNotDetected()
    }

    private func show4GNotDetected() {
        cellularOperatorName = nil
        updateNetworkMenuItem()
        set4GDetailsHidden(true)
    }

    private func set4GDetailsHidden(_ hidden: Bool) {
        [signalItem, registrationItem, modeItem, trafficItem].forEach {
            $0.isHidden = hidden
            $0.isEnabled = true
        }
    }

    private func updateTrafficItem(received: Int64, transmitted: Int64) {
        trafficItem.isHidden = false
        trafficItem.title =
            "本次流量：↓\(formatBytes(received))  ↑\(formatBytes(transmitted))"
    }

    private func operatorDisplayName(_ name: String, networkMode: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              networkMode.uppercased().contains("LTE") else {
            return trimmed.isEmpty ? "--" : trimmed
        }

        let key = trimmed
            .uppercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "_", with: "-")
        switch key {
        case "CHN-UNICOM", "CHINAUNICOM", "UNICOM", "CUCC", "46001", "46006", "46009":
            return "中国联通"
        case "CHN-CT", "CHINATELECOM", "TELECOM", "CTCC", "46003", "46005", "46011":
            return "中国电信"
        case "CHN-CMCC", "CHN-MOBILE", "CHINAMOBILE", "MOBILE", "CMCC",
             "46000", "46002", "46004", "46007", "46008":
            return "中国移动"
        default:
            return trimmed
        }
    }

    private func modeDescription(_ mode: Int?, simInserted: Bool) -> String {
        guard simInserted else { return "未检测到 SIM" }
        switch mode {
        case 0: return "短信模式"
        case 1: return "上网模式"
        case 2: return "实验模式 2"
        case 3: return "实验模式 3"
        default: return "--"
        }
    }

    private func formatBytes(_ bytes: Int64) -> String {
        if bytes == 0 {
            return "0 KB"
        }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func formatRate(_ bytesPerSecond: UInt64) -> String {
        if bytesPerSecond == 0 {
            return "0 KB/s"
        }
        let kilobytes = Double(bytesPerSecond) / 1024
        if kilobytes < 1024 {
            return kilobytes < 10
                ? String(format: "%.1f KB/s", kilobytes)
                : String(format: "%.0f KB/s", kilobytes)
        }
        let megabytes = kilobytes / 1024
        if megabytes < 1024 {
            return megabytes < 10
                ? String(format: "%.1f MB/s", megabytes)
                : String(format: "%.0f MB/s", megabytes)
        }
        let gigabytes = megabytes / 1024
        return String(format: "%.1f GB/s", gigabytes)
    }

    @objc private func openDJOneHub() {
        NSWorkspace.shared.open(URL(string: "http://127.0.0.1:7575")!)
    }

    @objc private func quit() {
        NSApplication.shared.terminate(self)
    }
}
