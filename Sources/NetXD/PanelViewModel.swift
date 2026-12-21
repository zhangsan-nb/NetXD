import AppKit
import Combine
import Foundation
import SwiftUI

enum PanelTab: String, CaseIterable {
    case network
    case sms
}

enum PanelAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "自动"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

struct PanelToast: Equatable {
    let id = UUID()
    let text: String
    let isWarning: Bool
}

enum CellLocationState: Equatable {
    case idle
    case locating
    case ready(CellLocationResult)
    case notFound
    case failed(String)
}

@MainActor
final class PanelViewModel: ObservableObject {
    // Navigation & transient UI
    @Published var activeTab: PanelTab = .network
    @Published var inSettings: Bool = false
    @Published var isWiFiPickerOpen: Bool = false
    @Published var isLTEDrawerExpanded: Bool = false
    @Published var isTrafficExpanded: Bool = false
    @Published var isAppTrafficExpanded: Bool = false

    // Preferences
    @Published var duoEnabled: Bool
    @Published var appearance: PanelAppearance
    @Published var smsNotificationsEnabled: Bool
    @Published var autoDeleteReadOTPs: Bool
    @Published var launchAtLogin: Bool
    @Published var privacyModeEnabled: Bool
    @Published var trafficScope: TrafficScope = .today

    // Network & Speed
    @Published var activeNetwork: ActiveNetwork = .offline
    @Published var activeInterface: String?
    @Published var isSwitchingRoute: Bool = false
    @Published var hasCellularLink: Bool = false
    @Published var downloadRateText: String = "--"
    @Published var uploadRateText: String = "--"
    @Published var isCalculatingSpeed: Bool = false
    @Published var topAppTraffic: [AppTrafficItem] = []

    // 4G + Wi-Fi SOCKS5 Proxy & Per-App Split Routing (Clash Merge YAML)
    @Published var socksProxyEnabled: Bool
    @Published var socksProxyPort: UInt16
    @Published var socksProxyPortDraft: String = "1080"
    @Published var isEditingProxyPort: Bool = false
    @Published var socksProxyState: SOCKSProxyState = .stopped
    @Published var splitRoutingSummary = SplitRoutingSummary(
        cellularCount: 0,
        wifiCount: 0,
        cellularProcesses: [],
        wifiProcesses: []
    )

    // Wi-Fi
    @Published var wifiState: WiFiAccessState = .idle
    @Published var wifiSearchText: String = ""
    @Published var connectingSSID: String?
    @Published var passwordTargetSSID: String?
    @Published var passwordInput: String = ""
    @Published var passwordError: String?
    @Published var isWiFiFlashing: Bool = false

    // DJI 4G (Native USB AT)
    @Published var moduleDetected: Bool = false
    @Published var modemErrorText: String?
    @Published var operatorDisplay: String = "--"
    @Published var networkMode: String = "--"
    @Published var registration: String = "--"
    @Published var signalDBM: Int?
    @Published var signalDots: Int = 0
    @Published var simInserted: Bool = false
    @Published var simPinStatus: SIMPinStatus = .notInserted
    @Published var currentIMEI: String?
    @Published var currentIMSI: String?
    @Published var currentICCID: String?
    @Published var simPinDraft: String = ""
    @Published var isUnlockingSIMPin: Bool = false
    @Published var simPinError: String?
    @Published var phoneNumber: String?
    @Published var isEditingPhoneNumber: Bool = false
    @Published var phoneNumberDraft: String = ""
    @Published var usbMode: Int?
    @Published var usbModeDescription: String = "--"
    @Published var trafficSnapshot = TrafficSnapshot(
        sessionRx: 0, sessionTx: 0,
        todayRx: 0, todayTx: 0,
        monthRx: 0, monthTx: 0
    )
    @Published var sessionRxText: String = "--"
    @Published var sessionTxText: String = "--"
    @Published var isRefreshing: Bool = false
    @Published var isRebootingModule: Bool = false
    @Published var isSwitchingECM: Bool = false
    @Published var isRecoveringCellularLink: Bool = false
    @Published var cellLocationState: CellLocationState = .idle

    // App Version & Updates
    @Published var appVersion: String = "1.1.1"
    @Published var updateState: UpdateCheckState = .idle

    // SMS
    @Published var smsMessages: [SMSMessage] = []
    @Published var smsStatus: SMSStatus?
    @Published var isSMSSearchOpen: Bool = false
    @Published var smsSearchText: String = ""
    @Published var isLoadingSMS: Bool = false
    @Published var isPullingSMS: Bool = false
    @Published var expandedSMSID: String?
    @Published var hasUnreadSMS: Bool = false
    @Published var smsErrorText: String?
    @Published var flashingCodeID: String?
    @Published var isComposerOpen: Bool = false
    @Published var composeRecipient: String = ""
    @Published var composeBody: String = ""
    @Published var isSendingSMS: Bool = false
    @Published var composeError: String?

    // Toast
    @Published var toast: PanelToast?

    // Action hooks wired by AppDelegate
    var onRefreshAll: (() -> Void)?
    var onSwitchRoute: ((NetworkRouteTarget) -> Void)?
    var onSelectWiFi: ((String, String?) -> Void)?
    var onRescanWiFi: (() -> Void)?
    var onOpenWiFiSettings: (() -> Void)?
    var onOpenLocationSettings: (() -> Void)?
    var onRebootModule: (() -> Void)?
    var onSwitchToECM: (() -> Void)?
    var onRecoverCellularLink: (() -> Void)?
    var onLocateCell: ((Bool) -> Void)?
    var onOpenLocationInMaps: (() -> Void)?
    var onSetDuoEnabled: ((Bool) -> Void)?
    var onSetAppearance: ((PanelAppearance) -> Void)?
    var onSetSMSNotificationsEnabled: ((Bool) -> Void)?
    var onSetAutoDeleteReadOTPs: ((Bool) -> Void)?
    var onSetLaunchAtLogin: ((Bool) -> Void)?
    var onSetPrivacyMode: ((Bool) -> Void)?
    var onFetchSMS: (() -> Void)?
    var onPullSMS: (() -> Void)?
    var onSendSMS: ((String, String) -> Void)?
    var onDeleteSMS: ((String) -> Void)?
    var onClearAllSMS: (() -> Void)?
    var onMarkOTPRead: ((String) -> Void)?
    var onUnlockSIMPin: ((String) -> Void)?
    var onResetTraffic: ((TrafficScope) -> Void)?
    var onToggleAppTraffic: ((Bool) -> Void)?
    var onToggleSOCKSProxy: ((Bool) -> Void)?
    var onSaveSOCKSProxyPort: ((String) -> Void)?
    var onOpenSplitRoutingWindow: (() -> Void)?
    var onCheckForUpdates: (() -> Void)?
    var onOpenUpdateURL: ((URL) -> Void)?
    var onSaveCustomPhoneNumber: ((String) -> Void)?
    var onTabChanged: ((PanelTab) -> Void)?
    var onQuit: (() -> Void)?

    private var toastTask: DispatchWorkItem?
    private var lastKnownSMSCount: Int?

    init(
        duoEnabled: Bool,
        appearance: PanelAppearance,
        smsNotificationsEnabled: Bool,
        autoDeleteReadOTPs: Bool,
        launchAtLogin: Bool,
        privacyModeEnabled: Bool,
        socksProxyEnabled: Bool,
        socksProxyPort: UInt16,
        appVersion: String
    ) {
        self.duoEnabled = duoEnabled
        self.appearance = appearance
        self.smsNotificationsEnabled = smsNotificationsEnabled
        self.autoDeleteReadOTPs = autoDeleteReadOTPs
        self.launchAtLogin = launchAtLogin
        self.privacyModeEnabled = privacyModeEnabled
        self.socksProxyEnabled = socksProxyEnabled
        self.socksProxyPort = socksProxyPort
        self.socksProxyPortDraft = String(socksProxyPort)
        self.appVersion = appVersion
    }

    // MARK: - Privacy Masking & Traffic Helpers

    func applyTrafficSnapshot(_ snapshot: TrafficSnapshot) {
        trafficSnapshot = snapshot
        let active = snapshot.bytes(for: trafficScope)
        sessionRxText = Self.formatBytes(active.rx)
        sessionTxText = Self.formatBytes(active.tx)
    }

    func selectTrafficScope(_ scope: TrafficScope) {
        trafficScope = scope
        let active = trafficSnapshot.bytes(for: scope)
        sessionRxText = Self.formatBytes(active.rx)
        sessionTxText = Self.formatBytes(active.tx)
    }

    func displayPhone(_ raw: String) -> String {
        guard privacyModeEnabled else { return raw }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 6 else { return "••••" }
        let prefixCount = trimmed.hasPrefix("+") ? 4 : 3
        let suffixCount = min(4, max(2, trimmed.count - prefixCount - 2))
        let start = trimmed.prefix(prefixCount)
        let end = trimmed.suffix(suffixCount)
        return "\(start)****\(end)"
    }

    func displayIdentifier(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "--" }
        guard privacyModeEnabled else { return raw }
        guard raw.count >= 8 else { return "••••••••" }
        return "\(raw.prefix(4))••••\(raw.suffix(4))"
    }

    // MARK: - Derived Properties

    var isOnline: Bool {
        if case .offline = activeNetwork { return false }
        return true
    }

    var isCellularLinkStalled: Bool {
        moduleDetected && (usbMode == nil || usbMode == 1) && !hasCellularLink
    }

    var wifiSOCKSProxyPort: UInt16 {
        socksProxyPort < 65535 ? (socksProxyPort + 1) : (socksProxyPort - 1)
    }

    var currentWiFiSSID: String? {
        if case .ready(_, let ssid, _, _) = wifiState {
            return ssid
        }
        return nil
    }

    var currentWiFiRSSI: Int? {
        if case .ready(_, _, let rssi, _) = wifiState {
            return rssi
        }
        return nil
    }

    var currentWiFiBand: String? {
        if case .ready(_, _, _, let band) = wifiState {
            return band
        }
        return nil
    }

    var wifiNetworks: [WiFiNetworkItem] {
        if case .ready(let networks, _, _, _) = wifiState {
            return networks
        }
        return []
    }

    var filteredWiFiNetworks: [WiFiNetworkItem] {
        let q = wifiSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return wifiNetworks }
        return wifiNetworks.filter { $0.ssid.lowercased().contains(q) }
    }

    var filteredSMSMessages: [SMSMessage] {
        let q = smsSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return smsMessages }
        return smsMessages.filter { msg in
            msg.sender.lowercased().contains(q) ||
            msg.content.lowercased().contains(q) ||
            (msg.code?.lowercased().contains(q) ?? false)
        }
    }

    var routeBadgeTitle: String {
        switch activeNetwork {
        case .wifi: return "Wi-Fi"
        case .cellular: return "LTE"
        case .offline: return "离线"
        }
    }

    var routePillText: String {
        switch activeNetwork {
        case .wifi:
            if let ssid = currentWiFiSSID, !ssid.isEmpty {
                return "Wi-Fi · \(ssid)"
            }
            return "Wi-Fi"
        case .cellular:
            if operatorDisplay != "--" && !operatorDisplay.isEmpty {
                return "DJI 4G · \(operatorDisplay)"
            }
            return "DJI 4G"
        case .offline:
            return "未连接网络"
        }
    }

    var routeSubtitle: String {
        switch activeNetwork {
        case .wifi:
            var parts: [String] = []
            if let iface = activeInterface { parts.append(iface) }
            if let ssid = currentWiFiSSID, !ssid.isEmpty {
                parts.append(ssid)
            } else {
                parts.append("Wi-Fi")
            }
            return parts.joined(separator: " · ")
        case .cellular:
            var parts: [String] = []
            if let iface = activeInterface { parts.append(iface) }
            if operatorDisplay != "--" && !operatorDisplay.isEmpty {
                parts.append(operatorDisplay)
            } else {
                parts.append("DJI 4G")
            }
            return parts.joined(separator: " · ")
        case .offline:
            return "无默认路由"
        }
    }

    var wifiSubtitle: String {
        switch wifiState {
        case .permissionRequired:
            return "需要定位权限以读取列表"
        case .scanning:
            if let rssi = currentWiFiRSSI {
                if let band = currentWiFiBand {
                    return "\(rssi) dBm · \(band)"
                }
                return "\(rssi) dBm"
            }
            return "正在扫描附近网络…"
        case .error(let msg):
            return msg
        case .idle, .ready:
            if let ssid = currentWiFiSSID, !ssid.isEmpty {
                var parts: [String] = []
                if let rssi = currentWiFiRSSI {
                    parts.append("\(rssi) dBm")
                }
                if let band = currentWiFiBand {
                    parts.append(band)
                }
                return parts.isEmpty ? "已连接" : parts.joined(separator: " · ")
            }
            return "未连接 · 点击选择"
        }
    }

    var wifiButtonLabel: String {
        if let connecting = connectingSSID {
            return "正在连接 \(connecting)…"
        }
        if case .permissionRequired = wifiState {
            return "未授权"
        }
        if let ssid = currentWiFiSSID, !ssid.isEmpty {
            return ssid
        }
        return "选择 Wi-Fi"
    }

    var locationPermissionSummary: String {
        if case .permissionRequired(let msg) = wifiState {
            return msg
        }
        return "已授权 · CoreWLAN 扫描正常"
    }

    var smsTelemetryLine: String {
        if !moduleDetected {
            return "模块未连接 · 显示本地缓存"
        }
        var parts = [smsNotificationsEnabled ? "后台通知已开启" : "仅前台同步"]
        if autoDeleteReadOTPs {
            parts.append("验证码 30 分钟自动清理")
        } else {
            parts.append("ME 自动清理")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - State Updates

    func selectTab(_ tab: PanelTab) {
        guard activeTab != tab else { return }
        activeTab = tab
        if tab == .sms {
            hasUnreadSMS = false
            isWiFiPickerOpen = false
        }
        onTabChanged?(tab)
    }

    func updateSpeed(receivedBytesPerSec: UInt64, transmittedBytesPerSec: UInt64) {
        isCalculatingSpeed = false
        downloadRateText = Self.formatRate(receivedBytesPerSec)
        uploadRateText = Self.formatRate(transmittedBytesPerSec)
    }

    func resetSpeedForOpening() {
        isCalculatingSpeed = true
        downloadRateText = "--"
        uploadRateText = "--"
    }

    func applySMSSnapshot(_ snapshot: SMSSnapshot) {
        isLoadingSMS = false
        smsErrorText = nil
        let sorted = snapshot.messages.sorted { lhs, rhs in
            if let l = lhs.parsedDate, let r = rhs.parsedDate, l != r {
                return l > r
            }
            return lhs.timestamp > rhs.timestamp
        }

        if !snapshot.newIncomingMessages.isEmpty {
            if activeTab != .sms {
                hasUnreadSMS = true
            }
            showToast("收到 \(snapshot.newIncomingMessages.count) 条新短信")
        }
        lastKnownSMSCount = sorted.count
        smsMessages = sorted
        smsStatus = snapshot.status
    }

    func copyToClipboard(_ text: String, toastMessage: String, flashID: String? = nil) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        if let flashID {
            flashingCodeID = flashID
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                if self?.flashingCodeID == flashID {
                    self?.flashingCodeID = nil
                }
            }
        }
        showToast(toastMessage)
    }

    func triggerWiFiFlash() {
        isWiFiFlashing = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.95) { [weak self] in
            self?.isWiFiFlashing = false
        }
    }

    func showToast(_ text: String, isWarning: Bool = false) {
        toastTask?.cancel()
        toast = PanelToast(text: text, isWarning: isWarning)
        let task = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.2)) {
                self?.toast = nil
            }
        }
        toastTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: task)
    }

    func openReplyComposer(to recipient: String) {
        composeRecipient = recipient
        composeError = nil
        isComposerOpen = true
    }

    func resetTransientUIOnClose() {
        isWiFiPickerOpen = false
        passwordTargetSSID = nil
        passwordInput = ""
        passwordError = nil
        wifiSearchText = ""
        isEditingPhoneNumber = false
        isEditingProxyPort = false
        isAppTrafficExpanded = false
        isSMSSearchOpen = false
        smsSearchText = ""
        isComposerOpen = false
        composeError = nil
        inSettings = false
    }

    // MARK: - Formatters

    private func signalQualityLabel(rssi: Int) -> String {
        if rssi >= -58 { return "信号极佳" }
        if rssi >= -70 { return "信号良好" }
        if rssi >= -80 { return "信号一般" }
        return "信号较弱"
    }

    static func formatBytes(_ bytes: Int64) -> String {
        if bytes == 0 { return "0 KB" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func formatRate(_ bytesPerSecond: UInt64) -> String {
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
}
