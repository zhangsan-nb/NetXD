import AppKit
import OSLog
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    // 与 macOS 系统菜单栏 Wi-Fi glyph 的视觉边界一致（约 17 pt 宽）。
    private let menuBarSymbolPointSize: CGFloat = 15

    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var popoverTeardownWorkItem: DispatchWorkItem?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?

    private let networkMonitor = NetworkStateMonitor()
    private let routeSwitcher = NetworkRouteSwitcher()
    private let modemService = NativeModemService()
    private let usbResetter = USBDeviceResetter()
    private let wifiMenuController = WiFiMenuController()
    private let speedMonitor = NetworkSpeedMonitor()

    private static let duoKey = "duoIndicatorEnabled"
    private static let appearanceKey = "panelAppearance"
    private static let phoneByICCIDKey = "simPhoneNumberByICCID"
    private static let popoverIdleReleaseDelay: TimeInterval = 15

    private var duoEnabled = UserDefaults.standard.bool(forKey: duoKey)
    private var panelAppearance: PanelAppearance = {
        let raw = UserDefaults.standard.string(forKey: appearanceKey) ?? PanelAppearance.system.rawValue
        return PanelAppearance(rawValue: raw) ?? .system
    }()

    private lazy var panelVM: PanelViewModel = {
        let vm = PanelViewModel(duoEnabled: duoEnabled, appearance: panelAppearance)
        wireViewModel(vm)
        return vm
    }()
    private var hasCreatedViewModel = false

    private let chargingArc = ChargingArcView()
    private var batteryObserver: MacBatteryObserver?
    private var battery: MacBattery?

    // Event-driven hardware & power state
    private var usbModemPresent = false
    private var displayAsleep = false
    private var networkSnapshot: NetworkSnapshot = .offline
    private var state: ActiveNetwork { networkSnapshot.activeNetwork }

    // Quantized cellular strength for status bar (0...4 dots) to avoid jitter redraws.
    private var cellularStrength: Double?
    private var cellularLitDots: Int?
    private var cellularSignalTimer: DispatchSourceTimer?
    private var smsPollTimer: DispatchSourceTimer?
    private var panelIsOpen = false
    private var cellularOperatorName: String?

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

        // Popover stays lightweight at launch (NSHostingController is lazily created on first open).
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        applyPopoverAppearance(panelAppearance)

        configureWiFiCallbacks()
        applyStyle()

        modemService.onDevicePresenceChange = { [weak self] present in
            Task { @MainActor [weak self] in
                self?.handleUSBModemPresenceChange(present)
            }
        }
        modemService.startHotplugMonitoring()

        networkMonitor.onSnapshotChange = { [weak self] snapshot in
            Task { @MainActor [weak self] in
                self?.applyNetworkSnapshot(snapshot)
            }
        }
        networkMonitor.start()
        observePowerEvents()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        if duoEnabled { render() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        cancelPopoverTeardown()
        removeEventMonitors()
        modemService.stopHotplugMonitoring()
        networkMonitor.stop()
        batteryObserver = nil
        stopCellularSignalTimer()
        stopSMSPollTimer()
        speedMonitor.stop()
        removePowerEventObservers()
        modemService.prepareForSleep()
        popover.contentViewController = nil
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        statusItem = nil
    }

    // MARK: - Popover Lazy Lifecycle & Memory Release

    private func ensurePopoverContentLoaded() {
        cancelPopoverTeardown()
        if popover.contentViewController != nil { return }
        hasCreatedViewModel = true
        let hostingController = NSHostingController(rootView: MagpiePanelView(vm: panelVM))
        if #available(macOS 13.0, *) {
            hostingController.sizingOptions = [.preferredContentSize]
        }
        popover.contentViewController = hostingController
    }

    private func schedulePopoverTeardown() {
        cancelPopoverTeardown()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.panelIsOpen, !self.popover.isShown else { return }
                self.popover.contentViewController = nil
            }
        }
        popoverTeardownWorkItem = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + Self.popoverIdleReleaseDelay,
            execute: work
        )
    }

    private func cancelPopoverTeardown() {
        popoverTeardownWorkItem?.cancel()
        popoverTeardownWorkItem = nil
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

    private func wireViewModel(_ vm: PanelViewModel) {
        vm.onRefreshAll = { [weak self] in
            self?.refreshAllFromUser()
        }
        vm.onSwitchRoute = { [weak self] target in
            self?.switchNetworkRoute(to: target)
        }
        vm.onSelectWiFi = { [weak self] ssid, password in
            self?.wifiMenuController.connect(to: ssid, password: password)
        }
        vm.onRescanWiFi = { [weak self] in
            self?.wifiMenuController.refresh()
        }
        vm.onOpenWiFiSettings = { [weak self] in
            self?.closePopover()
            self?.wifiMenuController.openWiFiSettings()
        }
        vm.onOpenLocationSettings = { [weak self] in
            self?.closePopover()
            self?.wifiMenuController.openLocationSettings()
        }
        vm.onRebootModule = { [weak self] in
            self?.rebootModuleFromUser()
        }
        vm.onSwitchToECM = { [weak self] in
            self?.switchModuleToECMFromUser()
        }
        vm.onSetDuoEnabled = { [weak self] enabled in
            self?.setDuoEnabled(enabled)
        }
        vm.onSetAppearance = { [weak self] appearance in
            self?.setAppearance(appearance)
        }
        vm.onFetchSMS = { [weak self] in
            self?.fetchSMS(showLoading: false, userTriggered: false)
        }
        vm.onPullSMS = { [weak self] in
            self?.pullSMSFromModule()
        }
        vm.onSendSMS = { [weak self] recipient, body in
            self?.sendSMSFromUser(to: recipient, body: body)
        }
        vm.onSaveCustomPhoneNumber = { [weak self] number in
            self?.saveCustomPhoneNumber(number)
        }
        vm.onTabChanged = { [weak self] tab in
            self?.handleTabChanged(tab)
        }
        vm.onQuit = { [weak self] in
            self?.quit()
        }
    }

    private func configureWiFiCallbacks() {
        wifiMenuController.onStateChange = { [weak self] wifiState in
            guard let self, self.hasCreatedViewModel else { return }
            self.panelVM.wifiState = wifiState
        }
        wifiMenuController.onConnectionOutcome = { [weak self] outcome in
            guard let self, self.hasCreatedViewModel else { return }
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
        ensurePopoverContentLoaded()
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
        cancelPopoverTeardown()
        panelIsOpen = true

        // 1. Sync cached network snapshot immediately (<0.1ms, zero main-thread I/O)
        panelVM.activeNetwork = networkSnapshot.activeNetwork
        panelVM.activeInterface = networkSnapshot.primaryInterface
        panelVM.hasCellularLink = networkSnapshot.hasActiveCellularLink

        // 2. Read current Wi-Fi SSID/RSSI/band with ZERO radio channel scan (<1ms)
        wifiMenuController.refreshCurrentConnectionOnly()

        // 3. Populate cached SMS count immediately (<0.1ms, zero AT commands on Network tab)
        modemService.cachedSMSSnapshot { [weak self] cached in
            Task { @MainActor [weak self] in
                guard let self, self.panelIsOpen else { return }
                self.panelVM.applySMSSnapshot(cached)
            }
        }

        // 4. Start live speed monitor (only on Network tab)
        updateLiveSpeed()

        // 5. Query modem status only if USB module is physically present (uses static session cache)
        if usbModemPresent {
            refreshModemStatus(userTriggered: false)
        } else {
            clearModemViewState(errorMessage: nil)
        }

        // 6. Query live SMS over AT only when user is on the SMS tab
        if panelVM.activeTab == .sms && usbModemPresent {
            fetchSMS(showLoading: panelVM.smsMessages.isEmpty, userTriggered: false)
        }
        updateSMSPollingTimer()
    }

    func popoverDidClose(_ notification: Notification) {
        panelIsOpen = false
        removeEventMonitors()
        speedMonitor.stop()
        speedMonitor.onUpdate = nil
        stopSMSPollTimer()
        if hasCreatedViewModel {
            panelVM.resetTransientUIOnClose()
        }
        schedulePopoverTeardown()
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
                if self.panelVM.isEditingPhoneNumber {
                    self.panelVM.isEditingPhoneNumber = false
                    return nil
                }
                if self.panelVM.isSMSSearchOpen {
                    self.panelVM.isSMSSearchOpen = false
                    self.panelVM.smsSearchText = ""
                    return nil
                }
                if self.panelVM.isComposerOpen {
                    self.panelVM.isComposerOpen = false
                    self.panelVM.composeError = nil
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

    private func handleTabChanged(_ tab: PanelTab) {
        if tab == .sms && usbModemPresent {
            fetchSMS(showLoading: panelVM.smsMessages.isEmpty, userTriggered: false)
        }
        updateLiveSpeed()
        updateSMSPollingTimer()
    }

    // MARK: - USB Hot-Plug & Power / Display Sleep Events

    private func handleUSBModemPresenceChange(_ present: Bool) {
        guard usbModemPresent != present else { return }
        usbModemPresent = present

        if !present {
            stopCellularSignalTimer()
            cellularOperatorName = nil
            cellularStrength = nil
            cellularLitDots = nil
            render()
            if panelIsOpen {
                clearModemViewState(errorMessage: nil)
            }
            networkMonitor.refreshNow(reloadInterfaces: true)
            updateSMSPollingTimer()
        } else {
            networkMonitor.refreshNow(reloadInterfaces: true)
            updateSignalMonitoring()
            if panelIsOpen {
                refreshModemStatus(userTriggered: false)
                if panelVM.activeTab == .sms {
                    fetchSMS(showLoading: false, userTriggered: false)
                }
                updateSMSPollingTimer()
            }
        }
    }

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
            },
            center.addObserver(
                forName: NSWorkspace.screensDidSleepNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleDisplaySleep()
                }
            },
            center.addObserver(
                forName: NSWorkspace.screensDidWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleDisplayWake()
                }
            }
        ]
    }

    private func removePowerEventObservers() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach(center.removeObserver)
        workspaceObservers.removeAll()
    }

    private func handleDisplaySleep() {
        displayAsleep = true
        networkMonitor.setDisplayAsleep(true)
        stopCellularSignalTimer()
        stopSMSPollTimer()
        speedMonitor.stop()
    }

    private func handleDisplayWake() {
        displayAsleep = false
        networkMonitor.setDisplayAsleep(false)
        refreshBattery()
        updateSignalMonitoring()
        if panelIsOpen {
            updateLiveSpeed()
            updateSMSPollingTimer()
        }
    }

    private func prepareForSleep() {
        wakeRecoveryID = nil
        if case .cellular = state {
            cellularWasActiveBeforeSleep = true
            cellularInterfaceBeforeSleep = networkSnapshot.primaryInterface
        } else {
            cellularWasActiveBeforeSleep = false
            cellularInterfaceBeforeSleep = nil
        }
        speedMonitor.stop()
        stopCellularSignalTimer()
        stopSMSPollTimer()
        if duoEnabled { render() }
        modemService.prepareForSleep()
    }

    private func recoverAfterWake() {
        displayAsleep = false
        networkMonitor.setDisplayAsleep(false)
        let recoveryID = UUID()
        wakeRecoveryID = recoveryID
        recoveryLogger.notice("wake_detected")
        networkMonitor.refreshAfterWake()

        let shouldRecoverCellular = cellularWasActiveBeforeSleep
        cellularWasActiveBeforeSleep = false
        if shouldRecoverCellular {
            beginCellularRecovery(recoveryID: recoveryID)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self else { return }
                if self.usbModemPresent && self.panelIsOpen {
                    self.refreshModemStatus(userTriggered: false)
                }
                if self.wakeRecoveryID == recoveryID {
                    self.wakeRecoveryID = nil
                }
            }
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
                    if self.panelIsOpen {
                        self.refreshModemStatus(userTriggered: false)
                    }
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
                self.modemService.waitUntilAvailable(deadline: .now() + 10) { [weak self] available in
                    Task { @MainActor [weak self] in
                        guard let self, self.wakeRecoveryID == recoveryID else { return }
                        guard available else {
                            self.recoveryLogger.error("recovery_timeout modem_unavailable")
                            self.wakeRecoveryID = nil
                            return
                        }
                        self.modemService.rebootModule { [weak self] succeeded in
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
        if hasCreatedViewModel { panelVM.duoEnabled = enabled }
        UserDefaults.standard.set(duoEnabled, forKey: Self.duoKey)
        applyStyle()
    }

    private func setAppearance(_ appearance: PanelAppearance) {
        panelAppearance = appearance
        if hasCreatedViewModel { panelVM.appearance = appearance }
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

    private func applyNetworkSnapshot(_ snapshot: NetworkSnapshot) {
        let oldState = networkSnapshot.activeNetwork
        networkSnapshot = snapshot
        if snapshot.activeNetwork != .cellular {
            cellularOperatorName = nil
        }

        if panelIsOpen {
            panelVM.activeNetwork = snapshot.activeNetwork
            panelVM.activeInterface = snapshot.primaryInterface
            panelVM.hasCellularLink = snapshot.hasActiveCellularLink
            updateLiveSpeed()
        }

        if oldState != snapshot.activeNetwork {
            updateSignalMonitoring()
            render()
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
                    self.networkMonitor.refreshNow(reloadInterfaces: true)
                    for delay in [0.5, 1.5] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                            self?.networkMonitor.refreshNow(reloadInterfaces: false)
                        }
                    }
                case .alreadyActive(let activeTarget):
                    self.networkMonitor.refreshNow(reloadInterfaces: false)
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
        let shouldSample = panelIsOpen && !displayAsleep && panelVM.activeTab == .network && panelVM.isOnline
        guard shouldSample,
              let interfaceName = networkSnapshot.primaryInterface else {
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
                guard let self, self.panelIsOpen else { return }
                self.panelVM.updateSpeed(
                    receivedBytesPerSec: received,
                    transmittedBytesPerSec: transmitted
                )
            }
        }
        speedMonitor.start(interfaceName: interfaceName)
    }

    private func updateSignalMonitoring() {
        // Zero wakeups when USB modem is unplugged or display is asleep!
        guard usbModemPresent, !displayAsleep, (duoEnabled || state == .cellular) else {
            stopCellularSignalTimer()
            return
        }
        guard cellularSignalTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: 15, leeway: .seconds(5))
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
    }

    private func refreshCellularSignal() {
        guard usbModemPresent, !displayAsleep else {
            stopCellularSignalTimer()
            return
        }
        if duoEnabled && batteryObserver == nil { refreshBattery() }
        modemService.fetchCellularSignal { [weak self] dbm in
            Task { @MainActor [weak self] in
                guard let self, self.cellularSignalTimer != nil else { return }
                let strength = Self.strength(from: dbm)
                guard self.duoEnabled || strength != nil else { return }
                let quantizedDots = Self.quantizedDots(from: strength)
                // Only redraw status bar NSImage when discrete dot count actually changes!
                guard quantizedDots != self.cellularLitDots else { return }
                self.cellularLitDots = quantizedDots
                self.cellularStrength = quantizedDots.map { Double($0) / 4.0 }
                self.render()
            }
        }
    }

    private static func strength(from dbm: Int?) -> Double? {
        guard let dbm, dbm < 0 else { return nil }
        return min(1, max(0, Double(dbm + 110) / 50))
    }

    private static func quantizedDots(from strength: Double?) -> Int? {
        strength.map { Int((min(1, max(0, $0)) * 4).rounded(.up)) }
    }

    private static func signalDotCount(from dbm: Int?) -> Int {
        quantizedDots(from: strength(from: dbm)) ?? 0
    }

    // MARK: - Native Modem Status & SMS

    private func refreshAllFromUser() {
        networkMonitor.refreshNow(reloadInterfaces: true)
        refreshModemStatus(userTriggered: true)
        if panelVM.isWiFiPickerOpen {
            wifiMenuController.refresh()
        } else {
            wifiMenuController.refreshCurrentConnectionOnly()
        }
        if panelVM.activeTab == .sms {
            fetchSMS(showLoading: false, userTriggered: true)
        }
    }

    private func refreshModemStatus(userTriggered: Bool) {
        if userTriggered && panelIsOpen {
            panelVM.isRefreshing = true
        }
        let cellularIfaces = networkSnapshot.cellularInterfaces
        modemService.fetchSnapshot(
            cellularInterfaces: cellularIfaces,
            forceFullRefresh: userTriggered
        ) { [weak self] snapshot in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.hasCreatedViewModel {
                    self.panelVM.isRefreshing = false
                }
                self.applyModemSnapshot(snapshot)
                if userTriggered && self.panelIsOpen {
                    if snapshot.moduleDetected {
                        self.panelVM.showToast("已刷新网络与模块状态")
                    } else {
                        self.panelVM.showToast(snapshot.errorMessage ?? "未检测到 4G 模块", isWarning: true)
                    }
                }
            }
        }
    }

    private func applyModemSnapshot(_ snapshot: ModemSnapshot) {
        guard snapshot.moduleDetected else {
            cellularOperatorName = nil
            if duoEnabled {
                cellularStrength = nil
                cellularLitDots = nil
            }
            render()
            if panelIsOpen {
                clearModemViewState(errorMessage: snapshot.errorMessage)
            }
            return
        }

        let opName = operatorDisplayName(
            snapshot.operatorName,
            networkMode: snapshot.networkMode
        )
        let newDots = Self.quantizedDots(from: Self.strength(from: snapshot.signalDBM))
        let iconChanged = (cellularOperatorName != opName) || (duoEnabled && cellularLitDots != newDots)
        cellularOperatorName = opName
        if duoEnabled {
            cellularLitDots = newDots
            cellularStrength = newDots.map { Double($0) / 4.0 }
        }
        if iconChanged {
            render()
        }

        guard panelIsOpen else { return }

        panelVM.moduleDetected = true
        panelVM.modemErrorText = nil
        panelVM.operatorDisplay = opName
        panelVM.networkMode = snapshot.networkMode
        panelVM.registration = snapshot.registration
        panelVM.signalDBM = snapshot.signalDBM
        panelVM.signalDots = Self.signalDotCount(from: snapshot.signalDBM)
        panelVM.simInserted = snapshot.simInserted
        panelVM.currentICCID = snapshot.iccid
        panelVM.phoneNumber = snapshot.phoneNumber ?? savedPhoneNumber(for: snapshot.iccid)
        panelVM.usbMode = snapshot.usbMode
        panelVM.usbModeDescription = modeDescription(snapshot.usbMode, simInserted: snapshot.simInserted)

        if let received = snapshot.receivedBytes, let transmitted = snapshot.transmittedBytes {
            panelVM.sessionRxText = PanelViewModel.formatBytes(received)
            panelVM.sessionTxText = PanelViewModel.formatBytes(transmitted)
        } else {
            panelVM.sessionRxText = "--"
            panelVM.sessionTxText = "--"
        }
    }

    private func clearModemViewState(errorMessage: String?) {
        guard hasCreatedViewModel else { return }
        panelVM.moduleDetected = false
        panelVM.modemErrorText = errorMessage
        panelVM.isLTEDrawerExpanded = false
        panelVM.operatorDisplay = "--"
        panelVM.networkMode = "--"
        panelVM.registration = "--"
        panelVM.signalDBM = nil
        panelVM.signalDots = 0
        panelVM.simInserted = false
        panelVM.currentICCID = nil
        panelVM.phoneNumber = nil
        panelVM.usbMode = nil
        panelVM.usbModeDescription = "--"
        panelVM.sessionRxText = "--"
        panelVM.sessionTxText = "--"
    }

    private func fetchSMS(showLoading: Bool, userTriggered: Bool) {
        if showLoading && panelIsOpen {
            panelVM.isLoadingSMS = true
        }
        modemService.fetchSMS(userTriggered: userTriggered) { [weak self] snapshot in
            Task { @MainActor [weak self] in
                guard let self, self.panelIsOpen else { return }
                self.panelVM.isLoadingSMS = false
                self.panelVM.applySMSSnapshot(snapshot)
            }
        }
    }

    private func pullSMSFromModule() {
        guard !panelVM.isPullingSMS else { return }
        panelVM.isPullingSMS = true
        modemService.fetchSMS(userTriggered: true) { [weak self] snapshot in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.panelVM.isPullingSMS = false
                self.panelVM.applySMSSnapshot(snapshot)
                if let err = snapshot.status?.lastPollError, !err.isEmpty {
                    self.panelVM.showToast(err, isWarning: true)
                } else {
                    self.panelVM.showToast("已拉取最新短信")
                }
            }
        }
    }

    private func sendSMSFromUser(to recipient: String, body: String) {
        guard !panelVM.isSendingSMS else { return }
        let trimmedRecipient = recipient.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRecipient.isEmpty else {
            panelVM.composeError = "请输入收件人号码"
            return
        }
        guard !trimmedBody.isEmpty else {
            panelVM.composeError = "请输入短信内容"
            return
        }

        panelVM.composeError = nil
        panelVM.isSendingSMS = true
        modemService.sendSMS(to: trimmedRecipient, text: trimmedBody) { [weak self] succeeded, message in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.panelVM.isSendingSMS = false
                if succeeded {
                    self.panelVM.composeBody = ""
                    self.panelVM.isComposerOpen = false
                    self.panelVM.showToast(message)
                    self.fetchSMS(showLoading: false, userTriggered: false)
                } else {
                    self.panelVM.composeError = message
                    self.panelVM.showToast(message, isWarning: true)
                }
            }
        }
    }

    private func savedPhoneNumber(for iccid: String?) -> String? {
        let map = UserDefaults.standard.dictionary(forKey: Self.phoneByICCIDKey) as? [String: String] ?? [:]
        let key = (iccid?.isEmpty == false) ? iccid! : "default"
        let value = map[key]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (value?.isEmpty == false) ? value : nil
    }

    private func saveCustomPhoneNumber(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var map = UserDefaults.standard.dictionary(forKey: Self.phoneByICCIDKey) as? [String: String] ?? [:]
        let key = (panelVM.currentICCID?.isEmpty == false) ? panelVM.currentICCID! : "default"
        if trimmed.isEmpty {
            map.removeValue(forKey: key)
            panelVM.phoneNumber = nil
            panelVM.showToast("已清除自定义号码")
        } else {
            map[key] = trimmed
            panelVM.phoneNumber = trimmed
            panelVM.showToast("已保存本机号码")
        }
        UserDefaults.standard.set(map, forKey: Self.phoneByICCIDKey)
        panelVM.isEditingPhoneNumber = false
    }

    private func updateSMSPollingTimer() {
        guard panelIsOpen, !displayAsleep, usbModemPresent, panelVM.activeTab == .sms else {
            stopSMSPollTimer()
            return
        }
        guard smsPollTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 8, repeating: 8, leeway: .seconds(2))
        timer.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.fetchSMS(showLoading: false, userTriggered: false)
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
        modemService.rebootModule { [weak self] succeeded in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.panelVM.isRebootingModule = false
                if succeeded {
                    self.panelVM.showToast("已发送重启 4G 模块指令", isWarning: true)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                        if self?.panelIsOpen == true {
                            self?.refreshModemStatus(userTriggered: false)
                        }
                    }
                } else {
                    self.panelVM.showToast("重启模块失败，请检查 USB 连接", isWarning: true)
                }
            }
        }
    }

    private func switchModuleToECMFromUser() {
        guard !panelVM.isSwitchingECM else { return }
        panelVM.isSwitchingECM = true
        modemService.switchToECMMode { [weak self] succeeded, message in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.panelVM.isSwitchingECM = false
                self.panelVM.showToast(message, isWarning: !succeeded)
                if succeeded {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                        self?.networkMonitor.refreshNow(reloadInterfaces: true)
                        if self?.panelIsOpen == true {
                            self?.refreshModemStatus(userTriggered: false)
                        }
                    }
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
        case 2: return "MBIM 模式"
        case 3: return "RNDIS 模式"
        default: return "--"
        }
    }

    private func quit() {
        NSApplication.shared.terminate(self)
    }
}
