import AppKit
import CoreWLAN

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    // 与 macOS 系统菜单栏 Wi-Fi glyph 的视觉边界一致（约 17 pt 宽）。
    private let menuBarSymbolPointSize: CGFloat = 15

    private var statusItem: NSStatusItem?
    private let networkMonitor = NetworkStateMonitor()
    private let hubManager = DJOneHubManager()
    private let client = DJOneHubClient()
    private let wifiMenuController = WiFiMenuController()
    private let speedMonitor = NetworkSpeedMonitor()
    private let cellularSignalQueue = DispatchQueue(
        label: "dev.zeyaosiyu.NetXD.cellular-signal",
        qos: .utility
    )
    private var cellularSignalTimer: DispatchSourceTimer?
    private var state: ActiveNetwork = .offline

    private let networkItem = NSMenuItem(title: "当前网络：检测中…", action: nil, keyEquivalent: "")
    private let wifiNameItem = NSMenuItem(title: "Wi-Fi：--", action: nil, keyEquivalent: "")
    private let speedItem = NSMenuItem(title: "实时网速：--", action: nil, keyEquivalent: "")
    private let fourgStatusItem = NSMenuItem(title: "4G 状态：检测中…", action: nil, keyEquivalent: "")
    private let operatorItem = NSMenuItem(title: "运营商：--", action: nil, keyEquivalent: "")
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
    }

    func applicationWillTerminate(_ notification: Notification) {
        networkMonitor.stop()
        stopCellularSignalTimer()
        speedMonitor.stop()
        hubManager.stopIfManaged()
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        statusItem = nil
    }

    private func configureMenu() {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false

        [
            networkItem, wifiNameItem, speedItem, fourgStatusItem,
            operatorItem, signalItem, registrationItem, modeItem, trafficItem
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
        updateNetworkMenuItem()
        updateWiFiItems()
        refreshDJOneHub()
        wifiMenuController.refresh()
    }

    func menuDidClose(_ menu: NSMenu) {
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
        }
        render(newState)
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
        case .cellular: return "DJI 4G"
        case .offline: return "离线"
        }
    }

    private func updateNetworkMenuItem() {
        networkItem.title = "当前网络：\(networkDescription)"
    }

    private func updateWiFiItems() {
        guard case .wifi = state,
              let interface = CWWiFiClient.shared().interface(),
              let interfaceName = interface.interfaceName else {
            wifiNameItem.isHidden = true
            speedItem.isHidden = true
            speedMonitor.stop()
            return
        }

        wifiNameItem.isHidden = false
        speedItem.isHidden = false
        wifiNameItem.title = "Wi-Fi：\(interface.ssid() ?? "名称不可用")"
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
        fourgStatusItem.isHidden = false
        fourgStatusItem.isEnabled = false
        fourgStatusItem.title = "4G 状态：正在检测…"
        operatorItem.title = "运营商：正在读取…"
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
            show4GNotDetected("未检测到模块")
            return
        }

        set4GDetailsHidden(false)
        fourgStatusItem.isEnabled = true
        fourgStatusItem.title = "4G 状态：已检测到模块"
        operatorItem.title = "运营商：\(snapshot.operatorName)"
        if let signal = snapshot.signalDBM {
            signalItem.title = "蜂窝信号：\(signal) dBm"
        } else {
            signalItem.title = "蜂窝信号：--"
        }
        registrationItem.title = "网络状态：\(snapshot.networkMode) · \(snapshot.registration)"
        modeItem.title = "模块模式：\(modeDescription(snapshot.usbMode, simInserted: snapshot.simInserted))"

        if let received = snapshot.receivedBytes, let transmitted = snapshot.transmittedBytes {
            trafficItem.title = "本次流量：↓\(formatBytes(received))  ↑\(formatBytes(transmitted))"
        } else {
            trafficItem.title = "本次流量：--"
        }
    }

    private func showDJOneHubOffline() {
        show4GNotDetected("DJOneHub 未运行")
    }

    private func show4GNotDetected(_ status: String) {
        fourgStatusItem.isHidden = false
        fourgStatusItem.isEnabled = false
        fourgStatusItem.title = "4G 状态：\(status)"
        set4GDetailsHidden(true)
    }

    private func set4GDetailsHidden(_ hidden: Bool) {
        [operatorItem, signalItem, registrationItem, modeItem, trafficItem].forEach {
            $0.isHidden = hidden
            $0.isEnabled = true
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
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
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
