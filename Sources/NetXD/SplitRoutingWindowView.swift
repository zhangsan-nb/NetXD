import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

enum SplitRoutingFilter: String, CaseIterable {
    case all
    case configured
    case cellular
    case wifi

    var label: String {
        switch self {
        case .all: return "全部"
        case .configured: return "已配置"
        case .cellular: return "4G"
        case .wifi: return "Wi-Fi"
        }
    }
}

enum SplitGuideClient: String, CaseIterable {
    case clash
    case qx

    var label: String {
        switch self {
        case .clash: return "Clash Verge"
        case .qx: return "Quantumult X"
        }
    }
}

@MainActor
final class SplitRoutingWindowViewModel: ObservableObject {
    @Published var apps: [SplitRoutingApp] = []
    @Published var isScanning: Bool = true
    @Published var searchText: String = ""
    @Published var filter: SplitRoutingFilter = .all

    // Step 1: Proxy master state
    @Published var proxyEnabled: Bool
    @Published var proxyState: SOCKSProxyState
    @Published var cellularPort: UInt16
    @Published var wifiPort: UInt16
    @Published var wifiInterfaceName: String
    @Published var isEditingPort: Bool = false
    @Published var portDraft: String
    @Published var isGuideExpanded: Bool = false
    @Published var guideClient: SplitGuideClient = .clash

    // Step 3: Live YAML preview
    @Published var isPreviewExpanded: Bool = false

    @Published var appearance: PanelAppearance
    @Published var statusToast: PanelToast?

    var onToggleProxy: ((Bool) -> Void)?
    var onSavePort: ((String) -> Void)?
    var onSetMode: ((SplitRoutingApp, AppRouteMode) -> Void)?
    var onResetAll: (() -> Void)?
    var onRescan: (() -> Void)?
    var onPickCustomApp: (() -> Void)?
    var onRemoveCustomApp: ((String) -> Void)?
    var onCopyQX: (() -> Void)?
    var onCopyYAML: (() -> Void)?
    var onExportYAML: (() -> Void)?

    private var toastTask: DispatchWorkItem?

    init(
        proxyEnabled: Bool,
        proxyState: SOCKSProxyState,
        cellularPort: UInt16,
        wifiPort: UInt16,
        wifiInterfaceName: String,
        appearance: PanelAppearance
    ) {
        self.proxyEnabled = proxyEnabled
        self.proxyState = proxyState
        self.cellularPort = cellularPort
        self.wifiPort = wifiPort
        self.wifiInterfaceName = wifiInterfaceName
        self.portDraft = String(cellularPort)
        self.appearance = appearance
    }

    var cellularCount: Int { apps.filter { $0.mode == .cellular }.count }
    var wifiCount: Int { apps.filter { $0.mode == .wifi }.count }
    var configuredCount: Int { cellularCount + wifiCount }

    var previewYAML: String {
        var cellProcs: [String] = []
        var wifiProcs: [String] = []
        var seenCell: Set<String> = []
        var seenWiFi: Set<String> = []
        for app in apps {
            switch app.mode {
            case .cellular:
                for p in app.processNames where !p.isEmpty && seenCell.insert(p).inserted {
                    cellProcs.append(p)
                }
            case .wifi:
                for p in app.processNames where !p.isEmpty && seenWiFi.insert(p).inserted {
                    wifiProcs.append(p)
                }
            case .systemDefault:
                break
            }
        }
        return CellularSOCKS5Proxy.clashMergeYAML(
            port: cellularPort,
            wifiPort: wifiPort,
            cellularProcessNames: cellProcs,
            wifiProcessNames: wifiProcs
        )
    }

    var filteredApps: [SplitRoutingApp] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return apps.filter { app in
            switch filter {
            case .all: break
            case .configured:
                guard app.mode != .systemDefault else { return false }
            case .cellular:
                guard app.mode == .cellular else { return false }
            case .wifi:
                guard app.mode == .wifi else { return false }
            }
            if query.isEmpty { return true }
            if app.displayName.lowercased().contains(query) { return true }
            return app.processNames.contains { $0.lowercased().contains(query) }
        }
    }

    func showToast(_ text: String, isWarning: Bool = false) {
        toastTask?.cancel()
        statusToast = PanelToast(text: text, isWarning: isWarning)
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.2)) {
                self?.statusToast = nil
            }
        }
        toastTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: work)
    }
}

@MainActor
final class SplitRoutingWindowController: NSObject, NSWindowDelegate {
    struct ProxySnapshot {
        let enabled: Bool
        let state: SOCKSProxyState
        let cellularPort: UInt16
        let wifiPort: UInt16
        let wifiInterfaceName: String
    }

    private var window: NSWindow?
    private var viewModel: SplitRoutingWindowViewModel?
    private let store: AppSplitRoutingStore
    private let getProxySnapshot: () -> ProxySnapshot
    private let getAppearance: () -> PanelAppearance
    private let onToggleProxy: (Bool) -> Void
    private let onSavePort: (String) -> Void
    private let onSummaryChanged: (SplitRoutingSummary) -> Void

    init(
        store: AppSplitRoutingStore,
        getProxySnapshot: @escaping () -> ProxySnapshot,
        getAppearance: @escaping () -> PanelAppearance,
        onToggleProxy: @escaping (Bool) -> Void,
        onSavePort: @escaping (String) -> Void,
        onSummaryChanged: @escaping (SplitRoutingSummary) -> Void
    ) {
        self.store = store
        self.getProxySnapshot = getProxySnapshot
        self.getAppearance = getAppearance
        self.onToggleProxy = onToggleProxy
        self.onSavePort = onSavePort
        self.onSummaryChanged = onSummaryChanged
        super.init()
    }

    func show() {
        let snap = getProxySnapshot()
        let appearance = getAppearance()

        if let existing = window, let vm = viewModel {
            syncSnapshot(snap, appearance: appearance, into: vm)
            applyWindowAppearance(existing, appearance: appearance)
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let vm = SplitRoutingWindowViewModel(
            proxyEnabled: snap.enabled,
            proxyState: snap.state,
            cellularPort: snap.cellularPort,
            wifiPort: snap.wifiPort,
            wifiInterfaceName: snap.wifiInterfaceName,
            appearance: appearance
        )
        wireViewModel(vm)
        self.viewModel = vm

        let rootView = SplitRoutingWindowView(vm: vm)
        let hosting = NSHostingController(rootView: rootView)
        if #available(macOS 13.0, *) {
            // Never let SwiftUI expand/resize the NSWindow when guide or preview toggles.
            hosting.sizingOptions = []
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 610),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "双网代理与 App 分流 · NetXD"
        win.minSize = NSSize(width: 560, height: 480)
        win.contentViewController = hosting
        win.setContentSize(NSSize(width: 640, height: 610))
        win.delegate = self
        win.isReleasedWhenClosed = false
        win.center()
        applyWindowAppearance(win, appearance: appearance)

        self.window = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        vm.isScanning = true
        store.scanAllInstalledApps(forceRescan: false) { [weak vm] scanned in
            guard let vm else { return }
            vm.apps = scanned
            vm.isScanning = false
        }
    }

    func syncState() {
        guard let win = window, let vm = viewModel else { return }
        let snap = getProxySnapshot()
        let appearance = getAppearance()
        syncSnapshot(snap, appearance: appearance, into: vm)
        applyWindowAppearance(win, appearance: appearance)
    }

    func showWindowToast(_ text: String, isWarning: Bool = false) {
        viewModel?.showToast(text, isWarning: isWarning)
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        window = nil
        viewModel = nil
        AppIconCache.shared.clear()
    }

    private func syncSnapshot(
        _ snap: ProxySnapshot,
        appearance: PanelAppearance,
        into vm: SplitRoutingWindowViewModel
    ) {
        vm.proxyEnabled = snap.enabled
        vm.proxyState = snap.state
        vm.cellularPort = snap.cellularPort
        vm.wifiPort = snap.wifiPort
        vm.wifiInterfaceName = snap.wifiInterfaceName
        if !vm.isEditingPort {
            vm.portDraft = String(snap.cellularPort)
        }
        vm.appearance = appearance
    }

    private func applyWindowAppearance(_ window: NSWindow, appearance: PanelAppearance) {
        switch appearance {
        case .system: window.appearance = nil
        case .light: window.appearance = NSAppearance(named: .aqua)
        case .dark: window.appearance = NSAppearance(named: .darkAqua)
        }
    }

    private func wireViewModel(_ vm: SplitRoutingWindowViewModel) {
        vm.onToggleProxy = { [weak self] enabled in
            self?.onToggleProxy(enabled)
        }

        vm.onSavePort = { [weak self, weak vm] rawPort in
            guard let self, let vm else { return }
            let trimmed = rawPort.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parsed = Int(trimmed), parsed >= 1024, parsed <= 65534 else {
                vm.showToast("请输入 1024–65534 之间的端口号", isWarning: true)
                return
            }
            vm.isEditingPort = false
            self.onSavePort(trimmed)
        }

        vm.onSetMode = { [weak self, weak vm] app, mode in
            guard let self, let vm else { return }
            let (updated, summary) = self.store.setMode(mode, for: app)
            vm.apps = updated
            self.onSummaryChanged(summary)
        }

        vm.onResetAll = { [weak self, weak vm] in
            guard let self, let vm else { return }
            let (updated, summary) = self.store.resetAllModes()
            vm.apps = updated
            self.onSummaryChanged(summary)
            vm.showToast("已全部重置为默认")
        }

        vm.onRescan = { [weak self, weak vm] in
            guard let self, let vm else { return }
            vm.isScanning = true
            self.store.scanAllInstalledApps(forceRescan: true) { [weak vm] scanned in
                guard let vm else { return }
                vm.apps = scanned
                vm.isScanning = false
                vm.showToast("已扫描 \(scanned.count) 个应用")
            }
        }

        vm.onPickCustomApp = { [weak self] in
            self?.presentAddAppSheet()
        }

        vm.onRemoveCustomApp = { [weak self, weak vm] id in
            guard let self, let vm else { return }
            let (updated, summary) = self.store.removeCustomApp(id: id)
            vm.apps = updated
            self.onSummaryChanged(summary)
            vm.showToast("已移除自定义应用")
        }

        vm.onCopyQX = { [weak self, weak vm] in
            guard let self, let vm else { return }
            let snap = self.getProxySnapshot()
            let text = CellularSOCKS5Proxy.quantumultXNode(
                port: snap.cellularPort,
                wifiPort: snap.wifiPort
            )
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            vm.showToast("已复制 QX 双网节点（4G :\(snap.cellularPort) · Wi-Fi :\(snap.wifiPort)）")
        }

        vm.onCopyYAML = { [weak self, weak vm] in
            guard let self, let vm else { return }
            let yaml = self.buildCurrentYAML()
            let summary = self.store.currentSummary()
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(yaml, forType: .string)
            vm.showToast("已复制 Clash 覆写（4G \(summary.cellularCount) · Wi-Fi \(summary.wifiCount)）")
        }

        vm.onExportYAML = { [weak self] in
            self?.presentExportYAMLSheet()
        }
    }

    private func buildCurrentYAML() -> String {
        let snap = getProxySnapshot()
        let summary = store.currentSummary()
        return CellularSOCKS5Proxy.clashMergeYAML(
            port: snap.cellularPort,
            wifiPort: snap.wifiPort,
            cellularProcessNames: summary.cellularProcesses,
            wifiProcessNames: summary.wifiProcesses
        )
    }

    private func presentAddAppSheet() {
        guard let win = window else { return }
        let panel = NSOpenPanel()
        panel.title = "选择要添加的应用"
        panel.prompt = "添加"
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        panel.beginSheetModal(for: win) { [weak self] response in
            Task { @MainActor [weak self] in
                guard let self, let vm = self.viewModel, response == .OK, let url = panel.url else { return }
                if let added = self.store.addCustomApp(from: url, initialMode: .cellular) {
                    vm.apps = added.allApps
                    self.onSummaryChanged(added.summary)
                    vm.showToast("已添加 \(added.app.displayName)")
                } else {
                    vm.showToast("无法识别该应用进程名", isWarning: true)
                }
            }
        }
    }

    private func presentExportYAMLSheet() {
        guard let win = window else { return }
        let yaml = buildCurrentYAML()
        let summary = store.currentSummary()

        let panel = NSSavePanel()
        panel.title = "导出 Clash Verge 覆写配置"
        panel.prompt = "导出"
        panel.nameFieldStringValue = "netxd-dji4g-merge.yaml"
        if let yamlType = UTType(filenameExtension: "yaml") {
            panel.allowedContentTypes = [yamlType]
        }
        panel.canCreateDirectories = true

        panel.beginSheetModal(for: win) { [weak self] response in
            Task { @MainActor [weak self] in
                guard let self, let vm = self.viewModel, response == .OK, let targetURL = panel.url else { return }
                do {
                    try yaml.write(to: targetURL, atomically: true, encoding: .utf8)
                    vm.showToast("已导出 \(targetURL.lastPathComponent)（4G \(summary.cellularCount) · Wi-Fi \(summary.wifiCount)）")
                } catch {
                    vm.showToast("导出失败：\(error.localizedDescription)", isWarning: true)
                }
            }
        }
    }
}

// MARK: - Lightweight Bounded App Icon Cache

@MainActor
private final class AppIconCache {
    static let shared = AppIconCache()
    private var cache: [String: NSImage] = [:]

    func icon(forPath path: String?) -> NSImage? {
        guard let path, !path.isEmpty else { return nil }
        if let cached = cache[path] { return cached }
        let img = NSWorkspace.shared.icon(forFile: path)
        img.size = NSSize(width: 24, height: 24)
        cache[path] = img
        return img
    }

    func clear() {
        cache.removeAll()
    }
}

// MARK: - Standalone Window SwiftUI View

private struct SplitRoutingWindowView: View {
    @ObservedObject var vm: SplitRoutingWindowViewModel
    @Environment(\.colorScheme) private var colorScheme

    private var palette: MagpiePalette {
        MagpiePalette(colorScheme: vm.appearance.preferredColorScheme ?? colorScheme)
    }

    private var windowBg: Color {
        palette.isDark ? Color(hex: 0x1B1C20) : Color(hex: 0xF2F2F5)
    }

    var body: some View {
        VStack(spacing: 0) {
            step1ProxyCard
                .padding(.horizontal, 16)
                .padding(.top, 12)

            step2Toolbar
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 8)

            appListSection
                .layoutPriority(1)
                .clipped()

            if vm.isPreviewExpanded {
                yamlPreviewSection
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
            }

            MagpieDivider(palette: palette)
            step3Footer
        }
        .background(windowBg)
        .preferredColorScheme(vm.appearance.preferredColorScheme)
    }

    // MARK: - Step 1: Proxy Master Card + Collapsible 3-Step Guide

    private var step1ProxyCard: some View {
        MagpieCard(palette: palette) {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3.5) {
                        HStack(spacing: 7) {
                            stepBadge("第 1 步")
                            Text("开启本地双网出口代理")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundColor(palette.fg)
                        }

                        HStack(spacing: 6) {
                            Circle()
                                .fill(proxyStatusDotColor)
                                .frame(width: 6, height: 6)
                            Text(proxyStatusSummary)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundColor(proxyStatusTextColor)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 6) {
                        if !vm.isEditingPort {
                            MagpiePill(
                                palette: palette,
                                interactive: true,
                                height: 24,
                                horizontalPadding: 8
                            ) {
                                vm.portDraft = String(vm.cellularPort)
                                withAnimation(.easeOut(duration: 0.14)) {
                                    vm.isEditingPort = true
                                }
                            } content: {
                                Text(":\(String(vm.cellularPort))")
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundColor(palette.muted)
                            }
                            .help("点击修改端口")
                        }

                        proxyOnOffSwitch

                        MagpiePill(
                            palette: palette,
                            interactive: true,
                            height: 24,
                            horizontalPadding: 9
                        ) {
                            withAnimation(.easeOut(duration: 0.15)) {
                                vm.isGuideExpanded.toggle()
                            }
                        } content: {
                            Text(vm.isGuideExpanded ? "收起指引" : "怎么生效")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(palette.accent)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundColor(palette.accent)
                                .rotationEffect(.degrees(vm.isGuideExpanded ? 180 : 0))
                        }
                    }
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 11)

                if vm.isEditingPort {
                    MagpieDivider(palette: palette)
                    HStack(spacing: 8) {
                        Text("4G 端口")
                            .font(.system(size: 11.5))
                            .foregroundColor(palette.muted)

                        TextField("1080", text: $vm.portDraft)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(palette.fg)
                            .padding(.horizontal, 8)
                            .frame(width: 78, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(palette.card)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(palette.accent, lineWidth: 1)
                            )
                            .onSubmit {
                                vm.onSavePort?(vm.portDraft)
                            }

                        Text("Wi-Fi 端口自动为 +1")
                            .font(.system(size: 11))
                            .foregroundColor(palette.faint)

                        Spacer()

                        MagpieTextButton(title: "取消", palette: palette, fontSize: 11.5) {
                            vm.isEditingPort = false
                        }
                        MagpiePill(
                            palette: palette,
                            interactive: true,
                            height: 24,
                            horizontalPadding: 9
                        ) {
                            vm.onSavePort?(vm.portDraft)
                        } content: {
                            Text("保存")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundColor(palette.accent)
                        }
                    }
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .background(palette.card2)
                }

                if vm.isGuideExpanded {
                    MagpieDivider(palette: palette)
                    guideDrawerSection
                }
            }
        }
    }

    private var proxyOnOffSwitch: some View {
        HStack(spacing: 2) {
            ForEach([false, true], id: \.self) { isOnOption in
                let selected = vm.proxyEnabled == isOnOption
                Button {
                    withAnimation(.easeOut(duration: 0.12)) {
                        vm.onToggleProxy?(isOnOption)
                    }
                } label: {
                    Text(isOnOption ? "开" : "关")
                        .font(.system(size: 11, weight: selected ? .semibold : .medium))
                        .foregroundColor(
                            selected ? (isOnOption ? palette.green : palette.fg) : palette.ctlFg
                        )
                        .padding(.horizontal, 9)
                        .frame(height: 20)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(
                                    selected
                                        ? (isOnOption ? palette.greenSoft : palette.segThumb)
                                        : Color.clear
                                )
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(palette.segTrack)
        )
    }

    private var guideDrawerSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("生效步骤")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(palette.fg)

                Spacer()

                HStack(spacing: 2) {
                    ForEach(SplitGuideClient.allCases, id: \.self) { client in
                        let selected = vm.guideClient == client
                        Button {
                            withAnimation(.easeOut(duration: 0.12)) {
                                vm.guideClient = client
                            }
                        } label: {
                            Text(client.label)
                                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                .foregroundColor(selected ? palette.fg : palette.ctlFg)
                                .padding(.horizontal, 9)
                                .frame(height: 20)
                                .background(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .fill(selected ? palette.segThumb : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(palette.segTrack)
                )
            }

            if vm.guideClient == .clash {
                VStack(alignment: .leading, spacing: 5) {
                    guideStepRow(1, "打开上方「本地双网出口代理」，在下方给目标 App 选好 4G 或 Wi-Fi。")
                    guideStepRow(2, "点底部「复制 Clash 覆写」→ 打开 Clash Verge「订阅」→ 右键当前订阅选「编辑扩展覆写配置」→ 粘贴保存。")
                    guideStepRow(3, "在 Clash Verge「设置」中开启「TUN 模式」即可按 App 生效。")
                }
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    guideStepRow(1, "打开上方「本地双网出口代理」，点击底部「复制 QX 节点」。")
                    guideStepRow(2, "打开 Quantumult X → 编辑配置文件 → 追加粘贴到 [server_local] 末尾保存。")
                    guideStepRow(3, "在 QX 首页切换策略组到 DJI-4G，或在 [filter_local] 按域名分流（QX 不支持按 App 进程名分流）。")
                }
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background(palette.card2)
    }

    private func guideStepRow(_ num: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Text("\(num)")
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundColor(palette.fg)
                .frame(width: 16, height: 16)
                .background(Circle().fill(palette.segTrack))
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundColor(palette.fg2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var proxyStatusDotColor: Color {
        guard vm.proxyEnabled else { return palette.faint }
        switch vm.proxyState {
        case .running(_, let iface, _):
            return (iface?.isEmpty == false) ? palette.green : palette.amber
        case .failed:
            return palette.amber
        case .stopped:
            return palette.faint
        }
    }

    private var proxyStatusTextColor: Color {
        guard vm.proxyEnabled else { return palette.muted }
        switch vm.proxyState {
        case .running(_, let iface, _):
            return (iface?.isEmpty == false) ? palette.fg2 : palette.amber
        case .failed:
            return palette.amber
        case .stopped:
            return palette.muted
        }
    }

    private var proxyStatusSummary: String {
        guard vm.proxyEnabled else {
            return "已关闭 · 4G :\(vm.cellularPort) / Wi-Fi :\(vm.wifiPort)"
        }
        switch vm.proxyState {
        case .running(let port, let iface, let conns):
            if let iface, !iface.isEmpty {
                return "4G :\(port) (\(iface)) · Wi-Fi :\(vm.wifiPort) (\(vm.wifiInterfaceName)) · \(conns) 连接"
            }
            return "Wi-Fi :\(vm.wifiPort) (\(vm.wifiInterfaceName)) · 等待 4G 网卡"
        case .failed(let msg):
            return msg
        case .stopped:
            return "正在启动代理…"
        }
    }

    // MARK: - Step 2: App List Toolbar & List

    private var step2Toolbar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    stepBadge("第 2 步")
                    Text("选择各 App 的出口网络")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(palette.fg)
                    Text("4G \(vm.cellularCount) · Wi-Fi \(vm.wifiCount)")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundColor(vm.configuredCount > 0 ? palette.accent : palette.muted)
                }

                Spacer(minLength: 6)

                MagpieIconButton(
                    systemName: "arrow.clockwise",
                    tooltip: "重新扫描应用",
                    palette: palette,
                    isSpinning: vm.isScanning
                ) {
                    vm.onRescan?()
                }

                MagpiePill(
                    palette: palette,
                    interactive: true,
                    height: 24,
                    horizontalPadding: 9
                ) {
                    vm.onPickCustomApp?()
                } content: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(palette.fg2)
                    Text("添加 App")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(palette.fg)
                }
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundColor(palette.muted)

                TextField("搜索全部已安装应用或进程名…", text: $vm.searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundColor(palette.fg)

                if !vm.searchText.isEmpty {
                    Button {
                        vm.searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundColor(palette.faint)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(palette.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(palette.line, lineWidth: 1)
            )

            HStack(spacing: 6) {
                ForEach(SplitRoutingFilter.allCases, id: \.self) { item in
                    let selected = vm.filter == item
                    Button {
                        withAnimation(.easeOut(duration: 0.12)) {
                            vm.filter = item
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(item.label)
                            Text("\(filterCount(for: item))")
                                .font(.system(size: 10.5).monospacedDigit())
                                .foregroundColor(selected ? palette.accent : palette.faint)
                        }
                        .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                        .foregroundColor(selected ? palette.fg : palette.muted)
                        .padding(.horizontal, 9)
                        .frame(height: 23)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(selected ? palette.card : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(selected ? palette.cardEdge : Color.clear, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                if vm.configuredCount > 0 {
                    MagpieTextButton(title: "全部重置", palette: palette, fontSize: 11.5) {
                        vm.onResetAll?()
                    }
                }
            }
        }
    }

    private func filterCount(for filter: SplitRoutingFilter) -> Int {
        switch filter {
        case .all: return vm.apps.count
        case .configured: return vm.configuredCount
        case .cellular: return vm.cellularCount
        case .wifi: return vm.wifiCount
        }
    }

    private var appListSection: some View {
        Group {
            if vm.isScanning && vm.apps.isEmpty {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在扫描已安装应用…")
                        .font(.system(size: 12.5))
                        .foregroundColor(palette.muted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if vm.filteredApps.isEmpty {
                VStack(spacing: 4) {
                    Text(vm.searchText.isEmpty ? "当前筛选下暂无应用" : "未找到匹配的应用")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(palette.fg)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(vm.filteredApps.enumerated()), id: \.element.id) { index, app in
                            if index > 0 {
                                MagpieDivider(palette: palette)
                            }
                            SplitRoutingAppRow(
                                app: app,
                                palette: palette,
                                onSelectMode: { mode in
                                    vm.onSetMode?(app, mode)
                                },
                                onRemove: app.isCustom ? {
                                    vm.onRemoveCustomApp?(app.id)
                                } : nil
                            )
                        }
                    }
                    .background(palette.card)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(palette.cardEdge, lineWidth: 1)
                    )
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 150, maxHeight: .infinity)
    }

    // MARK: - Live YAML Preview

    private var yamlPreviewSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Clash Verge 增量 YAML 预览")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(palette.muted)
                Spacer()
                MagpieTextButton(title: "收起", palette: palette, fontSize: 11) {
                    withAnimation(.easeOut(duration: 0.14)) {
                        vm.isPreviewExpanded = false
                    }
                }
            }
            ScrollView {
                Text(vm.previewYAML)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(palette.fg2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 135)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(palette.card2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(palette.cardEdge, lineWidth: 1)
        )
    }

    // MARK: - Step 3: Footer Export Bar

    private var step3Footer: some View {
        HStack(spacing: 8) {
            if let toast = vm.statusToast {
                HStack(spacing: 4) {
                    Text(toast.isWarning ? "!" : "✓")
                        .font(.system(size: 11, weight: .bold))
                    Text(toast.text)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundColor(toast.isWarning ? palette.amber : palette.green)
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(toast.isWarning ? palette.amberSoft : palette.greenSoft))
            } else {
                stepBadge("第 3 步")
                MagpiePill(
                    palette: palette,
                    interactive: true,
                    height: 26,
                    horizontalPadding: 9
                ) {
                    withAnimation(.easeOut(duration: 0.14)) {
                        vm.isPreviewExpanded.toggle()
                    }
                } content: {
                    Text(vm.isPreviewExpanded ? "隐藏预览" : "预览 YAML")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(palette.muted)
                }
            }

            Spacer(minLength: 6)

            MagpiePill(
                palette: palette,
                interactive: true,
                height: 28,
                horizontalPadding: 10
            ) {
                vm.onCopyQX?()
            } content: {
                Text("复制 QX 节点")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(palette.fg)
            }

            MagpiePill(
                palette: palette,
                interactive: true,
                height: 28,
                horizontalPadding: 10
            ) {
                vm.onCopyYAML?()
            } content: {
                Text("复制 Clash 覆写")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(palette.fg)
            }

            Button {
                vm.onExportYAML?()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("导出 YAML…")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(palette.accent)
                )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(palette.card)
        .animation(.easeOut(duration: 0.16), value: vm.statusToast)
    }

    private func stepBadge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .foregroundColor(palette.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().fill(palette.accentSoft))
    }
}

private struct SplitRoutingAppRow: View {
    let app: SplitRoutingApp
    let palette: MagpiePalette
    let onSelectMode: (AppRouteMode) -> Void
    let onRemove: (() -> Void)?

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            if let nsImage = AppIconCache.shared.icon(forPath: app.appPath) {
                Image(nsImage: nsImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 24, height: 24)
            } else {
                Image(systemName: "app.fill")
                    .font(.system(size: 18))
                    .foregroundColor(palette.faint)
                    .frame(width: 24, height: 24)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(app.displayName)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(palette.fg)
                    .lineLimit(1)

                Text(app.processNames.joined(separator: ", "))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(palette.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(palette.faint)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("移除此自定义应用")
            }

            threeWayModePicker
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7.5)
        .background(isHovered ? palette.card2 : Color.clear)
        .onHover { isHovered = $0 }
    }

    private var threeWayModePicker: some View {
        HStack(spacing: 2) {
            ForEach(AppRouteMode.allCases, id: \.self) { mode in
                let isSelected = app.mode == mode
                Button {
                    withAnimation(.easeOut(duration: 0.12)) {
                        onSelectMode(mode)
                    }
                } label: {
                    Text(mode.label)
                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                        .foregroundColor(labelColor(for: mode, selected: isSelected))
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(backgroundColor(for: mode, selected: isSelected))
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(palette.segTrack)
        )
    }

    private func labelColor(for mode: AppRouteMode, selected: Bool) -> Color {
        guard selected else { return palette.ctlFg }
        switch mode {
        case .systemDefault: return palette.fg
        case .cellular: return palette.accent
        case .wifi: return palette.green
        }
    }

    private func backgroundColor(for mode: AppRouteMode, selected: Bool) -> Color {
        guard selected else { return Color.clear }
        switch mode {
        case .systemDefault: return palette.segThumb
        case .cellular: return palette.accentSoft
        case .wifi: return palette.greenSoft
        }
    }
}
