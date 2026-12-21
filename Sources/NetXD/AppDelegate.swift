import AppKit
import CoreWLAN
import OSLog
import ServiceManagement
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
    private let cellLocationService = CellLocationService()
    private let trafficStatsStore = TrafficStatsStore()
    private let smsNotificationManager = SMSNotificationManager()
    private let updateCheckService = UpdateCheckService()
    private let socksProxy = CellularSOCKS5Proxy()
    private let wifiSocksProxy = CellularSOCKS5Proxy()
    private let processTrafficMonitor = ProcessTrafficMonitor()
    private let splitRoutingStore = AppSplitRoutingStore()
    private var splitRoutingWindowController: SplitRoutingWindowController?
    private let usbResetter = USBDeviceResetter()
    private let wifiMenuController = WiFiMenuController()
    private let speedMonitor = NetworkSpeedMonitor()

    private let activeCellularInterfaceLock = NSLock()
    private var activeCellularInterfaceName: String?

    private static let duoKey = "duoIndicatorEnabled"
    private static let appearanceKey = "panelAppearance"
    private static let phoneByICCIDKey = "simPhoneNumberByICCID"
    private static let smsNotificationsKey = "smsNotificationsEnabled"
    private static let autoDeleteReadOTPsKey = "autoDeleteReadOTPs"
    private static let privacyModeKey = "privacyModeEnabled"
    private static let socksProxyEnabledKey = "socksProxyEnabled"
    private static let socksProxyPortKey = "socksProxyPort"
    private static let popoverIdleReleaseDelay: TimeInterval = 15

    private var duoEnabled = UserDefaults.standard.bool(forKey: duoKey)
    private var panelAppearance: PanelAppearance = {
        let raw = UserDefaults.standard.string(forKey: appearanceKey) ?? PanelAppearance.system.rawValue
        return PanelAppearance(rawValue: raw) ?? .system
    }()
    private var smsNotificationsEnabled: Bool = {
        if UserDefaults.standard.object(forKey: smsNotificationsKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: smsNotificationsKey)
    }()
    private var autoDeleteReadOTPs = UserDefaults.standard.bool(forKey: autoDeleteReadOTPsKey)
    private var privacyModeEnabled = UserDefaults.standard.bool(forKey: privacyModeKey)
    private var socksProxyEnabled = UserDefaults.standard.bool(forKey: socksProxyEnabledKey)
    private var socksProxyPort: UInt16 = {
        let saved = UserDefaults.standard.integer(forKey: socksProxyPortKey)
        if saved >= 1024 && saved <= 65535 {
            return UInt16(saved)
        }
        return 1080
    }()
    private var socksProxyState: SOCKSProxyState = .stopped

    private lazy var panelVM: PanelViewModel = {
        let vm = PanelViewModel(
            duoEnabled: duoEnabled,
            appearance: panelAppearance,
            smsNotificationsEnabled: smsNotificationsEnabled,
            autoDeleteReadOTPs: autoDeleteReadOTPs,
            launchAtLogin: SMAppService.mainApp.status == .enabled,
            privacyModeEnabled: privacyModeEnabled,
            socksProxyEnabled: socksProxyEnabled,
            socksProxyPort: socksProxyPort,
            appVersion: updateCheckService.currentVersion
        )
        vm.socksProxyState = socksProxyState
        wireViewModel(vm)
        return vm
    }()
    private var hasCreatedViewModel = false
    private var smsPollIntervalCurrent: Int = 0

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
    private var ecmHealthCheckWorkItem: DispatchWorkItem?
    private var lastAutoRecoveryAt: Date?
    private static let autoRecoveryCooldown: TimeInterval = 90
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
        configureSMSNotifications()
        configureSOCKSProxyAndAppTraffic()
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

        // Quietly check GitHub Releases at most once every 24h.
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            self?.runSilentUpdateCheckIfDue()
        }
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
        processTrafficMonitor.stop()
        socksProxy.stop()
        wifiSocksProxy.stop()
        splitRoutingWindowController?.close()
        _ = trafficStatsStore.sample(interfaces: networkSnapshot.cellularInterfaces)
        trafficStatsStore.flushNow()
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
        vm.onRecoverCellularLink = { [weak self] in
            self?.recoverCellularLinkFromUser()
        }
        vm.onLocateCell = { [weak self] forceRefresh in
            self?.locateCellFromUser(forceRefresh: forceRefresh)
        }
        vm.onOpenLocationInMaps = { [weak self] in
            self?.openCellLocationInMaps()
        }
        vm.onSetDuoEnabled = { [weak self] enabled in
            self?.setDuoEnabled(enabled)
        }
        vm.onSetAppearance = { [weak self] appearance in
            self?.setAppearance(appearance)
        }
        vm.onSetSMSNotificationsEnabled = { [weak self] enabled in
            self?.setSMSNotificationsEnabled(enabled)
        }
        vm.onSetAutoDeleteReadOTPs = { [weak self] enabled in
            self?.setAutoDeleteReadOTPs(enabled)
        }
        vm.onSetLaunchAtLogin = { [weak self] enabled in
            self?.setLaunchAtLogin(enabled)
        }
        vm.onSetPrivacyMode = { [weak self] enabled in
            self?.setPrivacyMode(enabled)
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
        vm.onDeleteSMS = { [weak self] id in
            self?.deleteSMSFromUser(id: id)
        }
        vm.onClearAllSMS = { [weak self] in
            self?.clearAllSMSFromUser()
        }
        vm.onMarkOTPRead = { [weak self] id in
            self?.modemService.markOTPRead(id: id)
        }
        vm.onUnlockSIMPin = { [weak self] pin in
            self?.unlockSIMPinFromUser(pin)
        }
        vm.onResetTraffic = { [weak self] scope in
            self?.resetTrafficFromUser(scope: scope)
        }
        vm.onToggleAppTraffic = { [weak self] expanded in
            self?.setAppTrafficExpanded(expanded)
        }
        vm.onToggleSOCKSProxy = { [weak self] enabled in
            self?.setSOCKSProxyEnabled(enabled)
        }
        vm.onSaveSOCKSProxyPort = { [weak self] rawPort in
            self?.saveSOCKSProxyPort(rawPort)
        }
        vm.onOpenSplitRoutingWindow = { [weak self] in
            self?.openSplitRoutingWindow()
        }
        vm.onCheckForUpdates = { [weak self] in
            self?.checkForUpdatesFromUser()
        }
        vm.onOpenUpdateURL = { [weak self] url in
            self?.closePopover()
            NSWorkspace.shared.open(url)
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

        // 1. Sync cached network snapshot & traffic immediately (<0.1ms, zero main-thread I/O)
        panelVM.activeNetwork = networkSnapshot.activeNetwork
        panelVM.activeInterface = networkSnapshot.primaryInterface
        panelVM.hasCellularLink = networkSnapshot.hasActiveCellularLink
        panelVM.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        panelVM.splitRoutingSummary = splitRoutingStore.currentSummary()
        let traffic = trafficStatsStore.sample(interfaces: networkSnapshot.cellularInterfaces)
        panelVM.applyTrafficSnapshot(traffic)

        // 2. Read current Wi-Fi SSID/RSSI/band with ZERO radio channel scan (<1ms)
        wifiMenuController.refreshCurrentConnectionOnly()

        // 3. Populate cached SMS count immediately (<0.1ms, zero AT commands on Network tab)
        modemService.purgeExpiredReadOTPs(autoDeleteEnabled: autoDeleteReadOTPs) { [weak self] cached in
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
        processTrafficMonitor.stop()
        updateSMSPollingTimer()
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
                if self.panelVM.isEditingProxyPort {
                    self.panelVM.isEditingProxyPort = false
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
        if tab != .network {
            panelVM.isAppTrafficExpanded = false
            processTrafficMonitor.stop()
        }
        updateLiveSpeed()
        updateSMSPollingTimer()
    }

    // MARK: - USB Hot-Plug & Power / Display Sleep Events

    private func handleUSBModemPresenceChange(_ present: Bool) {
        guard usbModemPresent != present else { return }
        usbModemPresent = present

        if !present {
            ecmHealthCheckWorkItem?.cancel()
            ecmHealthCheckWorkItem = nil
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
            if smsNotificationsEnabled {
                smsNotificationManager.requestAuthorizationIfNeeded()
            }
            updateSMSPollingTimer()
            scheduleECMHealthCheck(after: 5, reason: "usb_attach")
            if panelIsOpen {
                refreshModemStatus(userTriggered: false)
                if panelVM.activeTab == .sms {
                    fetchSMS(showLoading: false, userTriggered: false)
                }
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
        processTrafficMonitor.stop()
    }

    private func handleDisplayWake() {
        displayAsleep = false
        networkMonitor.setDisplayAsleep(false)
        refreshBattery()
        updateSignalMonitoring()
        updateSMSPollingTimer()
        if usbModemPresent {
            scheduleECMHealthCheck(after: 4, reason: "display_wake")
        }
        if panelIsOpen {
            updateLiveSpeed()
        }
    }

    private func prepareForSleep() {
        wakeRecoveryID = nil
        if hasCreatedViewModel { panelVM.isRecoveringCellularLink = false }
        ecmHealthCheckWorkItem?.cancel()
        ecmHealthCheckWorkItem = nil
        if case .cellular = state {
            cellularWasActiveBeforeSleep = true
            cellularInterfaceBeforeSleep = networkSnapshot.primaryInterface
        } else {
            cellularWasActiveBeforeSleep = false
            cellularInterfaceBeforeSleep = nil
        }
        speedMonitor.stop()
        processTrafficMonitor.stop()
        stopCellularSignalTimer()
        stopSMSPollTimer()
        _ = trafficStatsStore.sample(interfaces: networkSnapshot.cellularInterfaces)
        trafficStatsStore.flushNow()
        if duoEnabled { render() }
        modemService.prepareForSleep()
    }

    private func recoverAfterWake() {
        displayAsleep = false
        networkMonitor.setDisplayAsleep(false)
        recoveryLogger.notice("wake_detected")
        networkMonitor.refreshAfterWake()

        let shouldRecoverCellular = cellularWasActiveBeforeSleep
        cellularWasActiveBeforeSleep = false
        if shouldRecoverCellular {
            startCellularRecovery(
                requireDefaultRoute: true,
                force: true,
                reason: "sleep_wake_lte"
            )
        } else if usbModemPresent {
            // Even when Wi-Fi was primary before sleep, AppleUserECM often stalls
            // after wake with no BSD enX interface. Probe & self-heal in background.
            scheduleECMHealthCheck(after: 4, reason: "sleep_wake_bg")
        }

        refreshBattery()
        updateSignalMonitoring()
        updateSMSPollingTimer()
    }

    private func scheduleECMHealthCheck(after delay: TimeInterval, reason: String) {
        ecmHealthCheckWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.ecmHealthCheckWorkItem = nil
                guard self.usbModemPresent, !self.displayAsleep, self.wakeRecoveryID == nil else {
                    return
                }
                self.checkAndHealZombieECM(
                    reason: reason,
                    requireDefaultRoute: false,
                    force: false
                )
            }
        }
        ecmHealthCheckWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func checkAndHealZombieECM(
        reason: String,
        requireDefaultRoute: Bool,
        force: Bool
    ) {
        guard usbModemPresent else { return }
        if !force, wakeRecoveryID != nil { return }
        if !force,
           let last = lastAutoRecoveryAt,
           Date().timeIntervalSince(last) < Self.autoRecoveryCooldown {
            recoveryLogger.info("ecm_health_skip_cooldown reason=\(reason, privacy: .public)")
            return
        }

        networkMonitor.cellularRecoveryState(
            preferredInterface: cellularInterfaceBeforeSleep
        ) { [weak self] recoveryState in
            Task { @MainActor [weak self] in
                guard let self, self.usbModemPresent else { return }
                if recoveryState.isSatisfied(requireDefaultRoute: requireDefaultRoute) {
                    if self.panelIsOpen && reason == "sleep_wake_bg" {
                        self.refreshModemStatus(userTriggered: false)
                    }
                    return
                }

                // Only auto-heal if the dongle is actually in ECM mode (1) or unknown.
                self.modemService.fetchUSBModeForRecovery { [weak self] usbMode in
                    Task { @MainActor [weak self] in
                        guard let self, self.usbModemPresent else { return }
                        if let usbMode, usbMode != 1 {
                            self.recoveryLogger.info(
                                "ecm_health_skip_non_ecm mode=\(usbMode) reason=\(reason, privacy: .public)"
                            )
                            return
                        }
                        self.recoveryLogger.notice(
                            "ecm_zombie_detected reason=\(reason, privacy: .public) has_iface=\(recoveryState.hasInterface) active=\(recoveryState.isActive) ipv4=\(recoveryState.hasIPv4Address)"
                        )
                        if self.panelIsOpen {
                            self.panelVM.showToast("检测到 4G 网卡未就绪，正在自动恢复…", isWarning: true)
                        }
                        self.startCellularRecovery(
                            requireDefaultRoute: requireDefaultRoute,
                            force: force,
                            reason: reason
                        )
                    }
                }
            }
        }
    }

    private func recoverCellularLinkFromUser() {
        guard usbModemPresent else {
            panelVM.showToast("未检测到 4G 模块", isWarning: true)
            return
        }
        panelVM.showToast("正在重置 USB 恢复 4G 网卡…", isWarning: true)
        startCellularRecovery(
            requireDefaultRoute: false,
            force: true,
            reason: "manual_recover"
        )
    }

    private func setRecoveringCellularLink(_ recovering: Bool) {
        if hasCreatedViewModel {
            panelVM.isRecoveringCellularLink = recovering
        }
    }

    private func startCellularRecovery(
        requireDefaultRoute: Bool,
        force: Bool,
        reason: String
    ) {
        if !force && wakeRecoveryID != nil { return }
        let recoveryID = UUID()
        wakeRecoveryID = recoveryID
        setRecoveringCellularLink(true)
        recoveryLogger.notice(
            "cellular_recovery_start reason=\(reason, privacy: .public) require_default=\(requireDefaultRoute)"
        )
        beginCellularRecovery(
            recoveryID: recoveryID,
            requireDefaultRoute: requireDefaultRoute
        )
    }

    private func beginCellularRecovery(
        recoveryID: UUID,
        requireDefaultRoute: Bool
    ) {
        networkMonitor.cellularRecoveryState(
            preferredInterface: cellularInterfaceBeforeSleep
        ) { [weak self] recoveryState in
            Task { @MainActor [weak self] in
                guard let self, self.wakeRecoveryID == recoveryID else { return }

                if recoveryState.isSatisfied(requireDefaultRoute: requireDefaultRoute) {
                    self.wakeRecoveryID = nil
                    self.setRecoveringCellularLink(false)
                    self.networkMonitor.refreshNow(reloadInterfaces: true)
                    return
                }

                if recoveryState.hasInterface && recoveryState.isActive {
                    self.waitForCellularRecovery(
                        recoveryID: recoveryID,
                        requireDefaultRoute: requireDefaultRoute,
                        linkDeadline: .now() + 5,
                        deadline: .now() + 14,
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

                        let recoveryWindow = succeeded ? 12.0 : 8.0
                        let fastFailureWindow = succeeded ? recoveryWindow : 4.0
                        self.waitForCellularRecovery(
                            recoveryID: recoveryID,
                            requireDefaultRoute: requireDefaultRoute,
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
        requireDefaultRoute: Bool,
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
                    "network_check interface=\(interfaceName, privacy: .public) has_iface=\(recoveryState.hasInterface) active=\(recoveryState.isActive) ipv4=\(recoveryState.hasIPv4Address) default_route=\(recoveryState.isDefaultRoute)"
                )

                if recoveryState.isSatisfied(requireDefaultRoute: requireDefaultRoute) {
                    self.recoveryLogger.notice(
                        "recovery_completed interface=\(interfaceName, privacy: .public) rebooted=\(didReboot)"
                    )
                    self.wakeRecoveryID = nil
                    self.setRecoveringCellularLink(false)
                    self.networkMonitor.refreshNow(reloadInterfaces: true)
                    self.updateSignalMonitoring()
                    if self.panelIsOpen {
                        self.refreshModemStatus(userTriggered: false)
                        self.panelVM.showToast("4G 网卡已恢复（\(interfaceName)）")
                    }
                    return
                }

                let shouldKeepWaiting = .now() < deadline &&
                    (didReboot || (recoveryState.hasInterface && recoveryState.isActive) || .now() < linkDeadline)
                if shouldKeepWaiting {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                        self?.waitForCellularRecovery(
                            recoveryID: recoveryID,
                            requireDefaultRoute: requireDefaultRoute,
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
                    self.setRecoveringCellularLink(false)
                    self.networkMonitor.refreshNow(reloadInterfaces: true)
                    return
                }

                self.lastAutoRecoveryAt = Date()
                self.recoveryLogger.notice("module_reboot_requested")
                self.modemService.waitUntilAvailable(deadline: .now() + 10) { [weak self] available in
                    Task { @MainActor [weak self] in
                        guard let self, self.wakeRecoveryID == recoveryID else { return }
                        guard available else {
                            self.recoveryLogger.error("recovery_timeout modem_unavailable")
                            self.wakeRecoveryID = nil
                            self.setRecoveringCellularLink(false)
                            return
                        }
                        self.modemService.rebootModule { [weak self] succeeded in
                            Task { @MainActor [weak self] in
                                guard let self, self.wakeRecoveryID == recoveryID else { return }
                                self.recoveryLogger.notice("module_reboot_result succeeded=\(succeeded)")
                                self.waitForCellularRecovery(
                                    recoveryID: recoveryID,
                                    requireDefaultRoute: requireDefaultRoute,
                                    linkDeadline: .now(),
                                    deadline: .now() + 35,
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
        splitRoutingWindowController?.syncState()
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
        updateActiveCellularInterfaceForProxy(snapshot: snapshot)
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

    // MARK: - 4G + Wi-Fi SOCKS5 Proxy & On-Demand Process Traffic Monitor

    private var wifiSocksProxyPort: UInt16 {
        socksProxyPort < 65535 ? (socksProxyPort + 1) : (socksProxyPort - 1)
    }

    private func configureSOCKSProxyAndAppTraffic() {
        socksProxy.interfaceProvider = { [weak self] in
            guard let self else { return nil }
            self.activeCellularInterfaceLock.lock()
            defer { self.activeCellularInterfaceLock.unlock() }
            return self.activeCellularInterfaceName
        }
        wifiSocksProxy.interfaceProvider = {
            CWWiFiClient.shared().interface()?.interfaceName ?? "en0"
        }
        socksProxy.onStateChange = { [weak self] newState in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.socksProxyState = newState
                if self.hasCreatedViewModel {
                    self.panelVM.socksProxyState = newState
                }
                if case .failed(let msg) = newState {
                    self.socksProxyEnabled = false
                    UserDefaults.standard.set(false, forKey: Self.socksProxyEnabledKey)
                    if self.hasCreatedViewModel {
                        self.panelVM.socksProxyEnabled = false
                        self.panelVM.showToast(msg, isWarning: true)
                    }
                    self.wifiSocksProxy.stop()
                    self.splitRoutingWindowController?.showWindowToast(msg, isWarning: true)
                }
                self.splitRoutingWindowController?.syncState()
            }
        }
        processTrafficMonitor.onUpdate = { [weak self] items in
            Task { @MainActor [weak self] in
                guard let self, self.panelIsOpen, self.hasCreatedViewModel, self.panelVM.isAppTrafficExpanded else {
                    return
                }
                self.panelVM.topAppTraffic = items
            }
        }
        if socksProxyEnabled {
            socksProxy.start(port: socksProxyPort)
            wifiSocksProxy.start(port: wifiSocksProxyPort)
        }
    }

    private func updateActiveCellularInterfaceForProxy(snapshot: NetworkSnapshot) {
        let candidate: String?
        if snapshot.hasActiveCellularLink {
            if let primary = snapshot.primaryInterface, snapshot.cellularInterfaces.contains(primary) {
                candidate = primary
            } else {
                candidate = snapshot.cellularInterfaces.sorted().first
            }
        } else {
            candidate = nil
        }

        activeCellularInterfaceLock.lock()
        let changed = (activeCellularInterfaceName != candidate)
        activeCellularInterfaceName = candidate
        activeCellularInterfaceLock.unlock()

        if changed {
            socksProxy.refreshInterfaceStatus()
        }
    }

    private func setSOCKSProxyEnabled(_ enabled: Bool) {
        socksProxyEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.socksProxyEnabledKey)
        if hasCreatedViewModel {
            panelVM.socksProxyEnabled = enabled
        }
        if enabled {
            socksProxy.start(port: socksProxyPort)
            wifiSocksProxy.start(port: wifiSocksProxyPort)
            let msg = "已开启代理（4G :\(socksProxyPort) · Wi-Fi :\(wifiSocksProxyPort)）"
            if hasCreatedViewModel && panelIsOpen { panelVM.showToast(msg) }
            splitRoutingWindowController?.showWindowToast(msg)
        } else {
            socksProxy.stop()
            wifiSocksProxy.stop()
            let msg = "已关闭本地双网代理"
            if hasCreatedViewModel && panelIsOpen { panelVM.showToast(msg) }
            splitRoutingWindowController?.showWindowToast(msg)
        }
        splitRoutingWindowController?.syncState()
    }

    private func saveSOCKSProxyPort(_ rawPort: String) {
        let trimmed = rawPort.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = Int(trimmed), parsed >= 1024, parsed <= 65534 else {
            let msg = "请输入 1024–65534 之间的端口号"
            if hasCreatedViewModel && panelIsOpen { panelVM.showToast(msg, isWarning: true) }
            splitRoutingWindowController?.showWindowToast(msg, isWarning: true)
            return
        }
        let port = UInt16(parsed)
        socksProxyPort = port
        UserDefaults.standard.set(Int(port), forKey: Self.socksProxyPortKey)
        if hasCreatedViewModel {
            panelVM.socksProxyPort = port
            panelVM.socksProxyPortDraft = String(port)
            panelVM.isEditingProxyPort = false
        }
        if socksProxyEnabled {
            socksProxy.start(port: port)
            wifiSocksProxy.start(port: wifiSocksProxyPort)
            let msg = "代理端口已更新（4G :\(port) · Wi-Fi :\(wifiSocksProxyPort)）"
            if hasCreatedViewModel && panelIsOpen { panelVM.showToast(msg) }
            splitRoutingWindowController?.showWindowToast(msg)
        } else {
            let msg = "代理端口已保存为 :\(port)"
            if hasCreatedViewModel && panelIsOpen { panelVM.showToast(msg) }
            splitRoutingWindowController?.showWindowToast(msg)
        }
        splitRoutingWindowController?.syncState()
    }

    private func setAppTrafficExpanded(_ expanded: Bool) {
        if hasCreatedViewModel {
            panelVM.isAppTrafficExpanded = expanded
        }
        if expanded && panelIsOpen && !displayAsleep {
            processTrafficMonitor.start()
        } else {
            processTrafficMonitor.stop()
        }
    }

    private func openSplitRoutingWindow() {
        closePopover()
        if splitRoutingWindowController == nil {
            splitRoutingWindowController = SplitRoutingWindowController(
                store: splitRoutingStore,
                getProxySnapshot: { [weak self] in
                    guard let self else {
                        return SplitRoutingWindowController.ProxySnapshot(
                            enabled: false,
                            state: .stopped,
                            cellularPort: 1080,
                            wifiPort: 1081,
                            wifiInterfaceName: "en0"
                        )
                    }
                    let wifiIface = CWWiFiClient.shared().interface()?.interfaceName ?? "en0"
                    return SplitRoutingWindowController.ProxySnapshot(
                        enabled: self.socksProxyEnabled,
                        state: self.socksProxyState,
                        cellularPort: self.socksProxyPort,
                        wifiPort: self.wifiSocksProxyPort,
                        wifiInterfaceName: wifiIface
                    )
                },
                getAppearance: { [weak self] in
                    self?.panelAppearance ?? .system
                },
                onToggleProxy: { [weak self] enabled in
                    self?.setSOCKSProxyEnabled(enabled)
                },
                onSavePort: { [weak self] rawPort in
                    self?.saveSOCKSProxyPort(rawPort)
                },
                onSummaryChanged: { [weak self] summary in
                    guard let self, self.hasCreatedViewModel else { return }
                    self.panelVM.splitRoutingSummary = summary
                }
            )
        }
        splitRoutingWindowController?.show()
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
                    if switchedTarget == .cellular && self.usbModemPresent && !self.networkSnapshot.hasActiveCellularLink {
                        self.panelVM.showToast("4G 网卡未就绪，正在自动恢复…", isWarning: true)
                        self.checkAndHealZombieECM(
                            reason: "route_switch",
                            requireDefaultRoute: true,
                            force: true
                        )
                    } else {
                        self.panelVM.showToast("已切换到 \(label)")
                    }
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
                    } else if self.usbModemPresent && !self.networkSnapshot.hasActiveCellularLink {
                        self.panelVM.showToast("检测到 4G 网卡僵死，正在自动恢复…", isWarning: true)
                        self.checkAndHealZombieECM(
                            reason: "route_switch_already_active",
                            requireDefaultRoute: true,
                            force: true
                        )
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
                if !self.networkSnapshot.cellularInterfaces.isEmpty {
                    let traffic = self.trafficStatsStore.sample(interfaces: self.networkSnapshot.cellularInterfaces)
                    self.panelVM.applyTrafficSnapshot(traffic)
                }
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
        if !networkSnapshot.cellularInterfaces.isEmpty {
            let traffic = trafficStatsStore.sample(interfaces: networkSnapshot.cellularInterfaces)
            if panelIsOpen && hasCreatedViewModel {
                panelVM.applyTrafficSnapshot(traffic)
            }
        }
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

    private func refreshModemStatus(userTriggered: Bool, forceFull: Bool = false) {
        if userTriggered && panelIsOpen {
            panelVM.isRefreshing = true
        }
        let cellularIfaces = networkSnapshot.cellularInterfaces
        modemService.fetchSnapshot(
            cellularInterfaces: cellularIfaces,
            forceFullRefresh: userTriggered || forceFull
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
        panelVM.simPinStatus = snapshot.simPinStatus
        panelVM.currentIMEI = snapshot.imei
        panelVM.currentIMSI = snapshot.imsi
        panelVM.currentICCID = snapshot.iccid
        panelVM.phoneNumber = snapshot.phoneNumber ?? savedPhoneNumber(for: snapshot.iccid)
        panelVM.usbMode = snapshot.usbMode
        panelVM.usbModeDescription = modeDescription(snapshot.usbMode, simInserted: snapshot.simInserted)

        let traffic = trafficStatsStore.sample(interfaces: networkSnapshot.cellularInterfaces)
        panelVM.applyTrafficSnapshot(traffic)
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
        panelVM.simPinStatus = .notInserted
        panelVM.currentIMEI = nil
        panelVM.currentIMSI = nil
        panelVM.currentICCID = nil
        panelVM.simPinDraft = ""
        panelVM.simPinError = nil
        panelVM.phoneNumber = nil
        panelVM.usbMode = nil
        panelVM.usbModeDescription = "--"
        panelVM.applyTrafficSnapshot(trafficStatsStore.currentSnapshot())
        panelVM.isRecoveringCellularLink = false
        panelVM.cellLocationState = .idle
    }

    private func locateCellFromUser(forceRefresh: Bool) {
        guard hasCreatedViewModel else { return }
        if case .locating = panelVM.cellLocationState {
            return
        }
        panelVM.cellLocationState = .locating

        modemService.fetchServingCell { [weak self] cellInfo, errorMessage in
            Task { @MainActor [weak self] in
                guard let self, self.hasCreatedViewModel else { return }
                guard let cellInfo else {
                    let msg = errorMessage ?? "读取基站信息失败"
                    self.panelVM.cellLocationState = .failed(msg)
                    self.panelVM.showToast(msg, isWarning: true)
                    return
                }

                self.cellLocationService.lookup(cell: cellInfo, forceRefresh: forceRefresh) { [weak self] outcome in
                    Task { @MainActor [weak self] in
                        guard let self, self.hasCreatedViewModel else { return }
                        switch outcome {
                        case .found(let result):
                            self.panelVM.cellLocationState = .ready(result)
                            if self.panelIsOpen {
                                self.panelVM.showToast("基站定位成功 · \(result.source.badgeText)")
                            }
                        case .notFound:
                            self.panelVM.cellLocationState = .notFound
                            if self.panelIsOpen {
                                self.panelVM.showToast("免费基站库暂未收录当前基站", isWarning: true)
                            }
                        case .failed(let msg):
                            self.panelVM.cellLocationState = .failed(msg)
                            if self.panelIsOpen {
                                self.panelVM.showToast("基站定位失败：\(msg)", isWarning: true)
                            }
                        }
                    }
                }
            }
        }
    }

    private func openCellLocationInMaps() {
        guard hasCreatedViewModel,
              case .ready(let result) = panelVM.cellLocationState else {
            return
        }
        let encodedQuery = result.address.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "4G"
        let urlString = String(
            format: "maps://?ll=%.6f,%.6f&q=%@",
            result.latitude,
            result.longitude,
            encodedQuery
        )
        if let url = URL(string: urlString) {
            closePopover()
            NSWorkspace.shared.open(url)
        }
    }

    private func configureSMSNotifications() {
        smsNotificationManager.configureIfAvailable()
        smsNotificationManager.onCopiedOTPFromNotification = { [weak self] code, msgID in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !msgID.isEmpty {
                    self.modemService.markOTPRead(id: msgID)
                }
                if self.hasCreatedViewModel && self.panelIsOpen {
                    self.panelVM.showToast(self.privacyModeEnabled ? "验证码已复制" : "验证码 \(code) 已复制")
                }
            }
        }
        smsNotificationManager.onOpenSMSFromNotification = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !self.popover.isShown {
                    self.openPopover()
                }
                self.panelVM.inSettings = false
                self.panelVM.selectTab(.sms)
            }
        }
    }

    private func setSMSNotificationsEnabled(_ enabled: Bool) {
        smsNotificationsEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.smsNotificationsKey)
        if hasCreatedViewModel {
            panelVM.smsNotificationsEnabled = enabled
        }
        if enabled {
            smsNotificationManager.requestAuthorizationIfNeeded { [weak self] granted in
                Task { @MainActor [weak self] in
                    guard let self, self.hasCreatedViewModel else { return }
                    if !granted {
                        self.panelVM.showToast("请在系统设置中允许 NetXD 发送通知", isWarning: true)
                    } else {
                        self.panelVM.showToast("已开启后台新短信系统通知")
                    }
                }
            }
        } else if hasCreatedViewModel {
            panelVM.showToast("已关闭后台新短信系统通知")
        }
        updateSMSPollingTimer()
    }

    private func setAutoDeleteReadOTPs(_ enabled: Bool) {
        autoDeleteReadOTPs = enabled
        UserDefaults.standard.set(enabled, forKey: Self.autoDeleteReadOTPsKey)
        if hasCreatedViewModel {
            panelVM.autoDeleteReadOTPs = enabled
            panelVM.showToast(enabled ? "已开启验证码已读 30 分钟自动清理" : "已关闭验证码自动清理")
        }
        if enabled {
            modemService.purgeExpiredReadOTPs(autoDeleteEnabled: true) { [weak self] snapshot in
                Task { @MainActor [weak self] in
                    guard let self, self.hasCreatedViewModel else { return }
                    self.panelVM.applySMSSnapshot(snapshot)
                }
            }
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            let actual = (SMAppService.mainApp.status == .enabled)
            if hasCreatedViewModel {
                panelVM.launchAtLogin = actual
                if enabled && !actual {
                    panelVM.showToast("请在「系统设置 → 登录项」中确认允许 NetXD", isWarning: true)
                } else {
                    panelVM.showToast(actual ? "已开启登录时自动启动" : "已关闭登录时自动启动")
                }
            }
        } catch {
            if hasCreatedViewModel {
                panelVM.launchAtLogin = (SMAppService.mainApp.status == .enabled)
                panelVM.showToast("设置开机自启失败，请先将 App 移入“应用程序”", isWarning: true)
            }
        }
    }

    private func setPrivacyMode(_ enabled: Bool) {
        privacyModeEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.privacyModeKey)
        if hasCreatedViewModel {
            panelVM.privacyModeEnabled = enabled
            panelVM.showToast(enabled ? "已开启演示隐私模式（敏感信息已打码）" : "已关闭演示隐私模式")
        }
    }

    private func deleteSMSFromUser(id: String) {
        modemService.deleteSMS(id: id) { [weak self] snapshot in
            Task { @MainActor [weak self] in
                guard let self, self.hasCreatedViewModel else { return }
                if self.panelVM.expandedSMSID == id {
                    self.panelVM.expandedSMSID = nil
                }
                self.panelVM.applySMSSnapshot(snapshot)
                self.panelVM.showToast("已删除该短信")
            }
        }
    }

    private func clearAllSMSFromUser() {
        modemService.clearAllSMS { [weak self] snapshot in
            Task { @MainActor [weak self] in
                guard let self, self.hasCreatedViewModel else { return }
                self.panelVM.expandedSMSID = nil
                self.panelVM.applySMSSnapshot(snapshot)
                self.panelVM.showToast("已清空本地短信缓存")
            }
        }
    }

    private func unlockSIMPinFromUser(_ pin: String) {
        guard hasCreatedViewModel, !panelVM.isUnlockingSIMPin else { return }
        panelVM.simPinError = nil
        panelVM.isUnlockingSIMPin = true
        modemService.unlockSIMPIN(pin) { [weak self] succeeded, message in
            Task { @MainActor [weak self] in
                guard let self, self.hasCreatedViewModel else { return }
                self.panelVM.isUnlockingSIMPin = false
                if succeeded {
                    self.panelVM.simPinDraft = ""
                    self.panelVM.simPinError = nil
                    self.panelVM.showToast(message)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                        self?.refreshModemStatus(userTriggered: false, forceFull: true)
                    }
                } else {
                    self.panelVM.simPinError = message
                    self.panelVM.showToast(message, isWarning: true)
                }
            }
        }
    }

    private func resetTrafficFromUser(scope: TrafficScope) {
        let updated = trafficStatsStore.resetCounters(scope: scope)
        if hasCreatedViewModel {
            panelVM.applyTrafficSnapshot(updated)
            panelVM.showToast("已清零\(scope.title)统计")
        }
    }

    private func checkForUpdatesFromUser() {
        guard hasCreatedViewModel else { return }
        if case .checking = panelVM.updateState { return }
        panelVM.updateState = .checking
        updateCheckService.checkForUpdates { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.hasCreatedViewModel else { return }
                self.panelVM.updateState = state
                switch state {
                case .upToDate(let v):
                    self.panelVM.showToast("当前已是最新版本 v\(v)")
                case .updateAvailable(let v, _, _):
                    self.panelVM.showToast("发现新版本 v\(v)")
                case .failed(let msg):
                    self.panelVM.showToast("检查更新失败：\(msg)", isWarning: true)
                case .idle, .checking:
                    break
                }
            }
        }
    }

    private func runSilentUpdateCheckIfDue() {
        updateCheckService.checkSilentlyIfDue { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if case .updateAvailable = state, self.hasCreatedViewModel {
                    self.panelVM.updateState = state
                }
            }
        }
    }

    private func fetchSMS(showLoading: Bool, userTriggered: Bool) {
        if showLoading && panelIsOpen {
            panelVM.isLoadingSMS = true
        }
        modemService.fetchSMS(
            userTriggered: userTriggered,
            autoDeleteReadOTPs: autoDeleteReadOTPs
        ) { [weak self] snapshot in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.smsNotificationsEnabled && !snapshot.newIncomingMessages.isEmpty {
                    for msg in snapshot.newIncomingMessages {
                        self.smsNotificationManager.postIncomingSMS(
                            msg,
                            privacyMode: self.privacyModeEnabled
                        )
                    }
                }
                if self.panelIsOpen && self.hasCreatedViewModel {
                    self.panelVM.isLoadingSMS = false
                    self.panelVM.applySMSSnapshot(snapshot)
                } else if !snapshot.newIncomingMessages.isEmpty && self.hasCreatedViewModel {
                    self.panelVM.hasUnreadSMS = true
                    self.panelVM.smsMessages = snapshot.messages
                    self.panelVM.smsStatus = snapshot.status
                }
            }
        }
    }

    private func pullSMSFromModule() {
        guard !panelVM.isPullingSMS else { return }
        panelVM.isPullingSMS = true
        modemService.fetchSMS(
            userTriggered: true,
            autoDeleteReadOTPs: autoDeleteReadOTPs
        ) { [weak self] snapshot in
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
        guard usbModemPresent, !displayAsleep else {
            stopSMSPollTimer()
            return
        }
        let targetInterval: Int
        if panelIsOpen && hasCreatedViewModel && panelVM.activeTab == .sms {
            targetInterval = 8
        } else if smsNotificationsEnabled {
            targetInterval = 25
        } else {
            stopSMSPollTimer()
            return
        }

        if smsPollTimer != nil && smsPollIntervalCurrent == targetInterval {
            return
        }
        stopSMSPollTimer()
        smsPollIntervalCurrent = targetInterval

        let timer = DispatchSource.makeTimerSource(queue: .main)
        let leeway: DispatchTimeInterval = targetInterval <= 8 ? .seconds(2) : .seconds(5)
        timer.schedule(
            deadline: .now() + .seconds(targetInterval),
            repeating: .seconds(targetInterval),
            leeway: leeway
        )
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
        smsPollIntervalCurrent = 0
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
