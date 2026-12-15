import AppKit
import OSLog
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    // 与 macOS 系统菜单栏 Wi-Fi glyph 的视觉边界一致（约 17 pt 宽）。
    private let menuBarSymbolPointSize: CGFloat = 15

    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?

    private let networkMonitor = NetworkStateMonitor()
    private let routeSwitcher = NetworkRouteSwitcher()
    private let hubManager = DJOneHubManager()
    private let client = DJOneHubClient()
    private let usbResetter = USBDeviceResetter()
    private let wifiMenuController = WiFiMenuController()
    private let speedMonitor = NetworkSpeedMonitor()

    private static let duoKey = "duoIndicatorEnabled"
    private static let appearanceKey = "panelAppearance"

    private var duoEnabled = UserDefaults.standard.bool(forKey: duoKey)
    private var panelAppearance: PanelAppearance = {
        let raw = UserDefaults.standard.string(forKey: appearanceKey) ?? PanelAppearance.system.rawValue
        return PanelAppearance(rawValue: raw) ?? .system
    }()

    private lazy var panelVM: PanelViewModel = PanelViewModel(
        duoEnabled: duoEnabled,
        appearance: panelAppearance
    )

    private let chargingArc = ChargingArcView()
    private var batteryObserver: MacBatteryObserver?
    private var battery: MacBattery?

    // DJI reception and the default route can change independently.
    private var cellularStrength: Double?
    private var cellularSignalTimer: DispatchSourceTimer?
    private var smsPollTimer: DispatchSourceTimer?
    private var panelIsOpen = false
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

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "NetXDStatusItem"
        if let button = item.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item

        configurePopover()
        configureViewModel()
        configureWiFiCallbacks()
        applyStyle()

        networkMonitor.onChange = { [weak self] state in
            self?.setState(state)
        }
        networkMonitor.start()
        hubManager.startIfNeeded()
        observePowerEvents()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        if duoEnabled { render() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        removeEventMonitors()
        networkMonitor.stop()
        batteryObserver = nil
        stopCellularSignalTimer()
        stopSMSPollTimer()
        speedMonitor.stop()
        removePowerEventObservers()
        hubManager.stopIfManaged()
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        statusItem = nil
    }

    // MARK: - Popover Setup & Lifecycle

    private func configurePopover() {
        let hostingController = NSHostingController(rootView: MagpiePanelView(vm: panelVM))
        if #available(macOS 13.0, *) {
            hostingController.sizingOptions = [.preferredContentSize]
        }
        popover.contentViewController = hostingController
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        applyPopoverAppearance(panelAppearance)
    }

    private func applyPopoverAppearance(_ appearance: PanelAppearance) {
        switch appearance {
        case .system:
            popover.appearance = nil
        case .light:
            popover.appearance = NSAppearance(named: .aqua)
        case .dark:
            popover.appearance = NSAppearance(named: .darkAqua)
        }
    }

    private func configureViewModel() {
        panelVM.onRefreshAll = { [weak self] in
            self?.refreshAllFromUser()
        }
        panelVM.onSwitchRoute = { [weak self] target in
            self?.switchNetworkRoute(to: target)
        }
        panelVM.onSelectWiFi = { [weak self] ssid, password in
            self?.wifiMenuController.connect(to: ssid, password: password)
        }
        panelVM.onRescanWiFi = { [weak self] in
            self?.wifiMenuController.refresh()
        }
        panelVM.onOpenWiFiSettings = { [weak self] in
            self?.closePopover()
            self?.wifiMenuController.openWiFiSettings()
        }
        panelVM.onOpenLocationSettings = { [weak self] in
            self?.closePopover()
            self?.wifiMenuController.openLocationSettings()
        }
        panelVM.onOpenDJOneHub = { [weak self] in
            self?.closePopover()
            self?.openDJOneHub()
        }
        panelVM.onOpenLog = { [weak self] in
            self?.closePopover()
            self?.openDJOneHubLog()
        }
        panelVM.onRebootModule = { [weak self] in
            self?.rebootModuleFromUser()
        }
        panelVM.onSetDuoEnabled = { [weak self] enabled in
            self?.setDuoEnabled(enabled)
        }
        panelVM.onSetAppearance = { [weak self] appearance in
            self?.setAppearance(appearance)
        }
        panelVM.onFetchSMS = { [weak self] in
            self?.fetchSMS(showLoading: false)
        }
        panelVM.onPullSMS = { [weak self] in
            self?.pullSMSFromModule()
        }
        panelVM.onTabChanged = { [weak self] tab in
            self?.handleTabChanged(tab)
        }
        panelVM.onQuit = { [weak self] in
            self?.quit()
        }
    }

    private func configureWiFiCallbacks() {
        wifiMenuController.onStateChange = { [weak self] wifiState in
            guard let self else { return }
            self.panelVM.wifiState = wifiState
        }
        wifiMenuController.onConnectionOutcome = { [weak self] outcome in
            guard let self else { return }
            self.panelVM.connectingSSID = nil
            switch outcome {
            case .connected(let ssid):
                self.panelVM.passwordTargetSSID = nil
                self.panelVM.passwordInput = ""
                self.panelVM.passwordError = nil
                self.panelVM.isWiFiPickerOpen = false
                self.panelVM.triggerWiFiFlash()
                self.panelVM.showToast("已切换到 \(ssid)")
            case .needsPassword(let ssid):
                self.panelVM.isWiFiPickerOpen = true
                self.panelVM.passwordTargetSSID = ssid
                self.panelVM.passwordInput = ""
                self.panelVM.passwordError = nil
            case .failed(let ssid, let message):
                if self.panelVM.passwordTargetSSID == ssid {
                    self.panelVM.passwordError = message
                } else {
                    self.panelVM.showToast(message, isWarning: true)
                }
            }
        }
    }

    @objc private func togglePopover(_ sender: Any?) {
        if popover.isShown {
            closePopover()
        } else {
            openPopover()
        }
    }

    private func openPopover() {
        guard let button = statusItem?.button else { return }
        // Sync lightweight current Wi-Fi info immediately before scan returns.
        syncCurrentWiFiSummaryIfIdle()
        applyPopoverAppearance(panelAppearance)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        NSApp.activate(ignoringOtherApps: true)
        installEventMonitors()
    }

    private func closePopover() {
        popover.performClose(nil)
    }

    func popoverWillShow(_ notification: Notification) {
        panelIsOpen = true
        panelVM.activeNetwork = state
        panelVM.activeInterface = networkMonitor.activeInterfaceName()
        panelVM.hasCellularLink = networkMonitor.hasActiveCellularLink()
        updateLiveSpeed()
        refreshDJOneHub(userTriggered: false)
        wifiMenuController.refresh()
        fetchSMS(showLoading: panelVM.smsMessages.isEmpty)
        updateSMSPollingTimer()
    }

    func popoverDidClose(_ notification: Notification) {
        panelIsOpen = false
        removeEventMonitors()
        speedMonitor.stop()
        speedMonitor.onUpdate = nil
        stopSMSPollTimer()
        panelVM.resetTransientUIOnClose()
    }

    private func installEventMonitors() {
        removeEventMonitors()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.popover.isShown else { return }
                self.closePopover()
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.popover.isShown else { return event }
            if event.keyCode == 53 { // Escape
                if self.panelVM.passwordTargetSSID != nil {
                    self.panelVM.passwordTargetSSID = nil
                    self.panelVM.passwordInput = ""
                    self.panelVM.passwordError = nil
                    return nil
                }
                if self.panelVM.isWiFiPickerOpen {
                    self.panelVM.isWiFiPickerOpen = false
                    return nil
                }
                if self.panelVM.inSettings {
                    self.panelVM.inSettings = false
                    return nil
                }
                self.closePopover()
                return nil
            }
            return event
        }
    }

    private func removeEventMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
            self.globalClickMonitor = nil
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }

    private func syncCurrentWiFiSummaryIfIdle() {
        if case .idle = panelVM.wifiState {
            let summary = wifiMenuController.currentConnectionSummary()
            if summary.ssid != nil {
                panelVM.wifiState = .ready(
                    networks: [],
                    currentSSID: summary.ssid,
                    currentRSSI: summary.rssi,
                    currentBand: summary.band
                )
            }
        }
    }

    private func handleTabChanged(_ tab: PanelTab) {
        if tab == .sms {
            fetchSMS(showLoading: panelVM.smsMessages.isEmpty)
        }
        updateLiveSpeed()
        updateSMSPollingTimer()
    }

    // MARK: - Power / Sleep / Wake Recovery (Unchanged)

    private func observePowerEvents() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers = [
            center.addObserver(
                forName: NSWorkspace.willSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.prepareForSleep()
                }
            },
            center.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.recoverAfterWake()
                }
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
        stopSMSPollTimer()
        if duoEnabled { render() }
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

        refreshBattery()
        updateSignalMonitoring()
    }

    private func beginCellularRecovery(recoveryID: UUID) {
        networkMonitor.cellularRecoveryState(
            preferredInterface: cellularInterfaceBeforeSleep
        ) { [weak self] recoveryState in
            Task { @MainActor [weak self] in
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
                    Task { @MainActor [weak self] in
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
        }
    }

    private func recoverHubAfterWake(recoveryID: UUID, clearsRecovery: Bool) {
        hubManager.recoverAfterWake { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.recoveryLogger.notice("hub_started")
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    self?.refreshDJOneHub(userTriggered: false)
                }

                if clearsRecovery, self.wakeRecoveryID == recoveryID {
                    self.wakeRecoveryID = nil
                }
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
            Task { @MainActor [weak self] in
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
                    self.updateSignalMonitoring()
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
                    Task { @MainActor [weak self] in
                        guard let self, self.wakeRecoveryID == recoveryID else { return }
                        guard available else {
                            self.recoveryLogger.error("recovery_timeout hub_unavailable")
                            self.wakeRecoveryID = nil
                            return
                        }
                        self.client.rebootModule { [weak self] succeeded in
                            Task { @MainActor [weak self] in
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
        }
    }

    // MARK: - Style & Status Bar Icon Rendering (Unchanged!)

    private func setDuoEnabled(_ enabled: Bool) {
        guard duoEnabled != enabled else { return }
        duoEnabled = enabled
        panelVM.duoEnabled = enabled
        UserDefaults.standard.set(duoEnabled, forKey: Self.duoKey)
        applyStyle()
    }

    private func setAppearance(_ appearance: PanelAppearance) {
        panelAppearance = appearance
        panelVM.appearance = appearance
        UserDefaults.standard.set(appearance.rawValue, forKey: Self.appearanceKey)
        applyPopoverAppearance(appearance)
    }

    private func applyStyle() {
        batteryObserver = duoEnabled ? MacBatteryObserver { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshBattery()
            }
        } : nil
        battery = duoEnabled ? MacBattery.read() : nil
        updateSignalMonitoring()
        render()
    }

    private func refreshBattery() {
        guard duoEnabled else { return }
        let reading = MacBattery.read()
        guard reading != battery else { return }
        battery = reading
        render()
    }

    private func setState(_ newState: ActiveNetwork) {
        state = newState
        if state != .cellular { cellularOperatorName = nil }
        panelVM.activeNetwork = newState
        panelVM.activeInterface = networkMonitor.activeInterfaceName()
        panelVM.hasCellularLink = networkMonitor.hasActiveCellularLink()
        updateSignalMonitoring()
        render()
        if panelIsOpen {
            updateLiveSpeed()
        }
    }

    private func switchNetworkRoute(to target: NetworkRouteTarget) {
        if case .wifi = state, target == .wifi { return }
        if case .cellular = state, target == .cellular { return }
        guard !panelVM.isSwitchingRoute else { return }

        panelVM.isSwitchingRoute = true
        routeSwitcher.switchPrimary(to: target) { [weak self] outcome in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.panelVM.isSwitchingRoute = false
                switch outcome {
                case .switched(let switchedTarget):
                    let label = (switchedTarget == .wifi) ? "Wi-Fi" : "DJI 4G (LTE)"
                    self.panelVM.showToast("已切换到 \(label)")
                    self.networkMonitor.refreshNow()
                    for delay in [0.5, 1.5] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                            self?.networkMonitor.refreshNow()
                        }
                    }
                case .alreadyActive(let activeTarget):
                    self.networkMonitor.refreshNow()
                    if activeTarget == .wifi {
                        self.panelVM.isWiFiPickerOpen = true
                        self.wifiMenuController.refresh()
                        self.panelVM.showToast("Wi-Fi 已是最高优先级，请先连接 Wi-Fi", isWarning: true)
                    } else {
                        self.panelVM.showToast("4G 已是最高优先级，请确认模块处于上网模式", isWarning: true)
                    }
                case .cancelled:
                    self.panelVM.showToast("已取消切换")
                case .unavailable(let message), .failed(let message):
                    self.panelVM.showToast(message, isWarning: true)
                }
            }
        }
    }

    private func render() {
        guard let button = statusItem?.button else { return }

        let description: String
        if duoEnabled {
            let indicator = DuoIndicator(network: state, cellularStrength: cellularStrength, battery: battery)
            description = indicator.description(networkName: networkDescription)
            button.title = ""
            button.imagePosition = .imageOnly
            // The status window can still have zero height during launch.
            let height = button.window?.frame.height ?? 0
            let initialHeight = max(NSStatusBar.system.thickness, button.window?.screen?.safeAreaInsets.top ?? 0)
            button.image = indicator.image(menuBarHeight: height > 0 ? height : initialHeight)
        } else {
            description = networkDescription
            renderClassic(on: button)
        }
        chargingArc.update(on: button, battery: duoEnabled ? battery : nil)
        button.toolTip = description
        button.setAccessibilityLabel(description)
    }

    private func renderClassic(on button: NSStatusBarButton) {
        let symbolName: String
        let variableValue: Double
        switch state {
        case .wifi(let signal):
            symbolName = "wifi"
            variableValue = signal ?? 1
            button.title = ""
        case .cellular:
            symbolName = "cellularbars"
            variableValue = cellularStrength ?? 1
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

    // MARK: - Live Speed & Signal Monitoring

    private func updateLiveSpeed() {
        let shouldSample = panelIsOpen && panelVM.activeTab == .network && panelVM.isOnline
        guard shouldSample,
              let interfaceName = networkMonitor.activeInterfaceName() else {
            speedMonitor.stop()
            speedMonitor.onUpdate = nil
            return
        }

        panelVM.activeInterface = interfaceName
        if panelVM.downloadRateText == "--" {
            panelVM.resetSpeedForOpening()
        }

        speedMonitor.onUpdate = { [weak self] received, transmitted in
            Task { @MainActor [weak self] in
                self?.panelVM.updateSpeed(
                    receivedBytesPerSec: received,
                    transmittedBytesPerSec: transmitted
                )
            }
        }
        speedMonitor.start(interfaceName: interfaceName)
    }

    private func updateSignalMonitoring() {
        guard duoEnabled || state == .cellular else {
            stopCellularSignalTimer()
            return
        }
        guard cellularSignalTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: 10, leeway: .seconds(2))
        timer.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.refreshCellularSignal()
            }
        }
        cellularSignalTimer = timer
        timer.resume()
    }

    private func stopCellularSignalTimer() {
        cellularSignalTimer?.setEventHandler {}
        cellularSignalTimer?.cancel()
        cellularSignalTimer = nil
        cellularStrength = nil
    }

    private func refreshCellularSignal() {
        if duoEnabled && batteryObserver == nil { refreshBattery() }
        client.fetchCellularSignal { [weak self] dbm in
            Task { @MainActor [weak self] in
                guard let self, self.cellularSignalTimer != nil else { return }
                let strength = Self.strength(from: dbm)
                guard self.duoEnabled || strength != nil else { return }
                guard strength != self.cellularStrength else { return }
                self.cellularStrength = strength
                self.render()
            }
        }
    }

    private static func strength(from dbm: Int?) -> Double? {
        guard let dbm, dbm < 0 else { return nil }
        return min(1, max(0, Double(dbm + 110) / 50))
    }

    private static func signalDotCount(from dbm: Int?) -> Int {
        guard let strength = strength(from: dbm) else { return 0 }
        return Int((min(1, max(0, strength)) * 4).rounded(.up))
    }

    // MARK: - DJOneHub & SMS Fetching

    private func refreshAllFromUser() {
        refreshDJOneHub(userTriggered: true)
        wifiMenuController.refresh()
        fetchSMS(showLoading: false)
    }

    private func refreshDJOneHub(userTriggered: Bool) {
        if userTriggered {
            panelVM.isRefreshing = true
        }

        client.fetchSnapshot { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.panelVM.isRefreshing = false
                switch result {
                case .failure:
                    self.showDJOneHubOffline()
                    if userTriggered {
                        self.panelVM.showToast("DJOneHub 未连接", isWarning: true)
                    }
                case .success(let snapshot):
                    self.show(snapshot)
                    if userTriggered {
                        self.panelVM.showToast("已刷新网络与模块状态")
                    }
                }
            }
        }
    }

    private func show(_ snapshot: DJOneHubSnapshot) {
        panelVM.hubOnline = true
        guard snapshot.moduleDetected else {
            show4GNotDetected(hubOnline: true)
            return
        }

        let opName = operatorDisplayName(
            snapshot.operatorName,
            networkMode: snapshot.networkMode
        )
        cellularOperatorName = opName
        if duoEnabled {
            cellularStrength = Self.strength(from: snapshot.signalDBM)
        }
        render()

        panelVM.moduleDetected = true
        panelVM.operatorDisplay = opName
        panelVM.networkMode = snapshot.networkMode
        panelVM.registration = snapshot.registration
        panelVM.signalDBM = snapshot.signalDBM
        panelVM.signalDots = Self.signalDotCount(from: snapshot.signalDBM)
        panelVM.simInserted = snapshot.simInserted
        panelVM.usbModeDescription = modeDescription(snapshot.usbMode, simInserted: snapshot.simInserted)

        if let received = snapshot.receivedBytes, let transmitted = snapshot.transmittedBytes {
            panelVM.sessionRxText = PanelViewModel.formatBytes(received)
            panelVM.sessionTxText = PanelViewModel.formatBytes(transmitted)
        } else {
            panelVM.sessionRxText = "--"
            panelVM.sessionTxText = "--"
        }
    }

    private func showDJOneHubOffline() {
        show4GNotDetected(hubOnline: false)
    }

    private func show4GNotDetected(hubOnline: Bool) {
        cellularOperatorName = nil
        if duoEnabled { cellularStrength = nil }
        render()

        panelVM.hubOnline = hubOnline
        panelVM.moduleDetected = false
        panelVM.isLTEDrawerExpanded = false
        panelVM.operatorDisplay = "--"
        panelVM.networkMode = "--"
        panelVM.registration = "--"
        panelVM.signalDBM = nil
        panelVM.signalDots = 0
        panelVM.simInserted = false
        panelVM.usbModeDescription = "--"
        panelVM.sessionRxText = "--"
        panelVM.sessionTxText = "--"
    }

    private func fetchSMS(showLoading: Bool) {
        if showLoading {
            panelVM.isLoadingSMS = true
        }
        client.fetchSMS { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.panelVM.isLoadingSMS = false
                switch result {
                case .success(let snapshot):
                    self.panelVM.hubOnline = true
                    self.panelVM.applySMSSnapshot(snapshot)
                case .failure(let error):
                    self.panelVM.smsErrorText = error.localizedDescription
                }
            }
        }
    }

    private func pullSMSFromModule() {
        guard !panelVM.isPullingSMS else { return }
        panelVM.isPullingSMS = true
        client.refreshSMS { [weak self] succeeded in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.panelVM.isPullingSMS = false
                self.fetchSMS(showLoading: false)
                if succeeded {
                    self.panelVM.showToast("已拉取最新短信")
                } else {
                    self.panelVM.showToast("当前无法从模块拉取短信", isWarning: true)
                }
            }
        }
    }

    private func updateSMSPollingTimer() {
        guard panelIsOpen, panelVM.activeTab == .sms else {
            stopSMSPollTimer()
            return
        }
        guard smsPollTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 8, repeating: 8, leeway: .seconds(1))
        timer.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.fetchSMS(showLoading: false)
            }
        }
        smsPollTimer = timer
        timer.resume()
    }

    private func stopSMSPollTimer() {
        smsPollTimer?.setEventHandler {}
        smsPollTimer?.cancel()
        smsPollTimer = nil
    }

    private func rebootModuleFromUser() {
        guard !panelVM.isRebootingModule else { return }
        panelVM.isRebootingModule = true
        client.rebootModule { [weak self] succeeded in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.panelVM.isRebootingModule = false
                if succeeded {
                    self.panelVM.showToast("已发送重启 4G 模块指令", isWarning: true)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                        self?.refreshDJOneHub(userTriggered: false)
                    }
                } else {
                    self.panelVM.showToast("重启模块失败，请检查 DJOneHub", isWarning: true)
                }
            }
        }
    }

    // MARK: - Formatting Helpers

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

    private func openDJOneHub() {
        NSWorkspace.shared.open(URL(string: "http://127.0.0.1:7575")!)
    }

    private func openDJOneHubLog() {
        let logURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/NetXD/djonehub.log")
        if FileManager.default.fileExists(atPath: logURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([logURL])
        } else {
            panelVM.showToast("暂无日志文件", isWarning: true)
        }
    }

    private func quit() {
        NSApplication.shared.terminate(self)
    }
}
