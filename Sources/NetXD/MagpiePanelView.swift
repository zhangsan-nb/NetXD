import SwiftUI

struct MagpiePanelView: View {
    @ObservedObject var vm: PanelViewModel
    @Environment(\.colorScheme) private var systemColorScheme

    private var effectiveColorScheme: ColorScheme {
        vm.appearance.preferredColorScheme ?? systemColorScheme
    }

    private var palette: MagpiePalette {
        MagpiePalette(colorScheme: effectiveColorScheme)
    }

    var body: some View {
        ZStack {
            MagpieBackdrop(appearance: vm.appearance)
            palette.panelTint

            VStack(spacing: 0) {
                headerBar

                if vm.inSettings {
                    settingsView
                        .padding(.horizontal, 10)
                        .padding(.bottom, 6)
                } else {
                    panelTabsBar

                    if vm.activeTab == .network {
                        networkOverviewView
                            .padding(.horizontal, 10)
                            .padding(.bottom, 6)
                    } else {
                        smsInboxView
                            .padding(.horizontal, 10)
                            .padding(.bottom, 4)
                    }
                }

                footerBar
            }
        }
        .frame(width: 404)
        .fixedSize(horizontal: true, vertical: true)
        .preferredColorScheme(vm.appearance.preferredColorScheme)
    }

    // MARK: - Header (.top)

    private var headerBar: some View {
        HStack(spacing: 8) {
            if vm.inSettings {
                MagpieIconButton(
                    systemName: "chevron.left",
                    tooltip: "返回",
                    palette: palette
                ) {
                    withAnimation(.easeOut(duration: 0.16)) {
                        vm.inSettings = false
                    }
                }

                Text("偏好设置")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(palette.fg)
            } else {
                // Brand Mark + Title
                HStack(spacing: 7) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(palette.fg)
                            .frame(width: 18, height: 18)
                        Image(systemName: "waveform.path")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(palette.card)
                    }

                    Text("NetXD")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(palette.fg)
                }

                routeStatusBadge
            }

            Spacer(minLength: 8)

            HStack(spacing: 2) {
                MagpieIconButton(
                    systemName: vm.privacyModeEnabled ? "eye.slash.fill" : "eye",
                    tooltip: vm.privacyModeEnabled ? "关闭演示隐私模式" : "开启演示隐私模式",
                    palette: palette,
                    isActive: vm.privacyModeEnabled
                ) {
                    withAnimation(.easeOut(duration: 0.14)) {
                        let next = !vm.privacyModeEnabled
                        vm.privacyModeEnabled = next
                        vm.onSetPrivacyMode?(next)
                    }
                }

                MagpieIconButton(
                    systemName: "arrow.clockwise",
                    tooltip: "刷新状态 (⌘R)",
                    palette: palette,
                    isSpinning: vm.isRefreshing || vm.isPullingSMS
                ) {
                    if vm.activeTab == .sms && !vm.inSettings {
                        vm.onPullSMS?()
                    } else {
                        vm.onRefreshAll?()
                    }
                }
                .keyboardShortcut("r", modifiers: .command)

                MagpieIconButton(
                    systemName: "gearshape",
                    tooltip: "偏好设置 (⌘,)",
                    palette: palette,
                    isActive: vm.inSettings
                ) {
                    withAnimation(.easeOut(duration: 0.16)) {
                        vm.inSettings.toggle()
                        if vm.inSettings {
                            vm.isWiFiPickerOpen = false
                        }
                    }
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
        .frame(height: 44)
        .padding(.leading, 14)
        .padding(.trailing, 10)
    }

    private var routeStatusBadge: some View {
        let colors: (bg: Color, fg: Color) = {
            switch vm.activeNetwork {
            case .wifi: return (palette.greenSoft, palette.green)
            case .cellular: return (palette.accentSoft, palette.accent)
            case .offline: return (palette.redSoft, palette.red)
            }
        }()

        return HStack(spacing: 5) {
            Circle()
                .fill(colors.fg)
                .frame(width: 5.5, height: 5.5)
            Text(vm.routeBadgeTitle)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(colors.fg)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(colors.bg))
    }

    // MARK: - Panel Tabs (.ptabs)

    private var panelTabsBar: some View {
        HStack(spacing: 2) {
            ptabButton(tab: .network, title: "网络", count: nil, showDot: false)
            ptabButton(
                tab: .sms,
                title: "短信",
                count: vm.smsMessages.count,
                showDot: vm.hasUnreadSMS
            )
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(palette.segTrack)
        )
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }

    private func ptabButton(tab: PanelTab, title: String, count: Int?, showDot: Bool) -> some View {
        let isSelected = vm.activeTab == tab
        return Button {
            withAnimation(.easeOut(duration: 0.15)) {
                vm.selectTab(tab)
            }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .foregroundColor(isSelected ? palette.fg : palette.muted)

                if let count {
                    Text("\(count)")
                        .font(.system(size: 11, weight: .regular).monospacedDigit())
                        .foregroundColor(palette.faint)
                }

                if showDot {
                    Circle()
                        .fill(palette.accent)
                        .frame(width: 5.5, height: 5.5)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 25)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? palette.ptabThumb : Color.clear)
                    .shadow(
                        color: isSelected ? palette.pillShadow : Color.clear,
                        radius: 1.5,
                        x: 0,
                        y: 1
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(isSelected ? palette.cardEdge : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - View 1: Network Overview

    private var networkOverviewView: some View {
        VStack(spacing: 8) {
            MagpieCard(palette: palette) {
                // Row 1: Active Default Route
                activeRouteRow

                // Row 2: Live Speed + On-Demand Top App Traffic (only when online)
                if vm.isOnline {
                    MagpieDivider(palette: palette)
                    liveSpeedRow
                    if vm.isAppTrafficExpanded {
                        MagpieDivider(palette: palette)
                        appTrafficDrawer
                    }
                }

                // Row 3: Wi-Fi Selector
                MagpieDivider(palette: palette)
                wifiRow

                // Inline Floating Searchable Wi-Fi Picker (.pop)
                if vm.isWiFiPickerOpen {
                    MagpieDivider(palette: palette)
                    wifiPickerPanel
                }

                // Row 4: DJI 4G Module
                MagpieDivider(palette: palette)
                cellularRow

                if vm.moduleDetected && vm.isLTEDrawerExpanded {
                    MagpieDivider(palette: palette)
                    cellularDetailDrawer
                }

                // Row 5: Persistent Cellular Traffic (session / today / month)
                if vm.moduleDetected {
                    MagpieDivider(palette: palette)
                    sessionTrafficRow
                    if vm.isTrafficExpanded {
                        MagpieDivider(palette: palette)
                        trafficDetailDrawer
                    }
                }
            }
        }
    }

    private var activeRouteRow: some View {
        let iconName: String
        let dotColor: Color
        let iconColor: Color
        let selectedTarget: NetworkRouteTarget?
        switch vm.activeNetwork {
        case .wifi:
            iconName = "wifi"
            dotColor = palette.green
            iconColor = palette.fg2
            selectedTarget = .wifi
        case .cellular:
            iconName = "cellularbars"
            dotColor = palette.green
            iconColor = palette.accent
            selectedTarget = .cellular
        case .offline:
            iconName = "wifi.slash"
            dotColor = palette.red
            iconColor = palette.red
            selectedTarget = nil
        }

        return HStack(spacing: 9) {
            Image(systemName: iconName)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundColor(iconColor)
                .frame(width: 18, height: 18)

            VStack(alignment: .leading, spacing: 1.5) {
                Text("当前网络")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(palette.fg)

                HStack(spacing: 5) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 5.5, height: 5.5)
                    Text(vm.routeSubtitle)
                        .font(.system(size: 11.5))
                        .foregroundColor(palette.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .layoutPriority(1)

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if vm.isSwitchingRoute {
                    ProgressView()
                        .controlSize(.mini)
                }
                routeSwitchControl(selected: selectedTarget)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 7)
        .padding(.leading, 11)
        .padding(.trailing, 9)
    }

    private func routeSwitchControl(selected: NetworkRouteTarget?) -> some View {
        let lteAvailable = vm.moduleDetected || vm.hasCellularLink || selected == .cellular
        return HStack(spacing: 2) {
            routeSwitchSegment(
                title: "Wi-Fi",
                isSelected: selected == .wifi,
                isEnabled: !vm.isSwitchingRoute
            ) {
                vm.onSwitchRoute?(.wifi)
            }

            routeSwitchSegment(
                title: "LTE",
                isSelected: selected == .cellular,
                isEnabled: !vm.isSwitchingRoute && lteAvailable
            ) {
                vm.onSwitchRoute?(.cellular)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(palette.segTrack)
        )
    }

    private func routeSwitchSegment(
        title: String,
        isSelected: Bool,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                .foregroundColor(
                    isSelected ? palette.fg : (isEnabled ? palette.ctlFg : palette.faint.opacity(0.55))
                )
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isSelected ? palette.segThumb : Color.clear)
                        .shadow(
                            color: isSelected ? palette.pillShadow : Color.clear,
                            radius: 1.2,
                            x: 0,
                            y: 0.8
                        )
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
    }

    private var liveSpeedRow: some View {
        Button {
            withAnimation(.easeOut(duration: 0.16)) {
                let next = !vm.isAppTrafficExpanded
                vm.onToggleAppTraffic?(next)
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(palette.fg2)
                    .frame(width: 18, height: 18)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text("实时网速")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(palette.fg)
                    HStack(spacing: 4) {
                        Text("应用流量排行")
                            .font(.system(size: 11))
                            .foregroundColor(palette.muted)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundColor(palette.faint)
                            .rotationEffect(.degrees(vm.isAppTrafficExpanded ? 180 : 0))
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 5) {
                    MagpiePill(palette: palette, horizontalPadding: 7) {
                        Text("↓")
                            .font(.system(size: 11))
                            .foregroundColor(palette.faint)
                        Text(vm.downloadRateText)
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundColor(palette.fg)
                    }

                    MagpiePill(palette: palette, horizontalPadding: 7) {
                        Text("↑")
                            .font(.system(size: 11))
                            .foregroundColor(palette.faint)
                        Text(vm.uploadRateText)
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundColor(palette.fg)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.vertical, 7)
            .padding(.leading, 11)
            .padding(.trailing, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var appTrafficDrawer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if vm.topAppTraffic.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("加载中…")
                        .font(.system(size: 11.5))
                        .foregroundColor(palette.muted)
                }
                .padding(.vertical, 4)
            } else {
                VStack(spacing: 5.5) {
                    ForEach(vm.topAppTraffic) { item in
                        HStack(spacing: 8) {
                            Text(item.name)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(palette.fg)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Spacer(minLength: 6)

                            Text("↓ \(PanelViewModel.formatRate(item.rxBytesPerSec)) · ↑ \(PanelViewModel.formatRate(item.txBytesPerSec))")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(item.totalRate > 0 ? palette.fg2 : palette.muted)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 9)
        .padding(.leading, 38)
        .padding(.trailing, 11)
        .background(palette.card2)
    }

    private var wifiRow: some View {
        HStack(spacing: 9) {
            Image(systemName: "wifi")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundColor(palette.fg2)
                .frame(width: 18, height: 18)

            VStack(alignment: .leading, spacing: 1.5) {
                Text("Wi-Fi")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(palette.fg)
                Text(vm.wifiSubtitle)
                    .font(.system(size: 11.5))
                    .foregroundColor(palette.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .layoutPriority(1)

            Spacer(minLength: 8)

            MagpiePill(
                palette: palette,
                interactive: true,
                isOpen: vm.isWiFiPickerOpen,
                isFlashing: vm.isWiFiFlashing,
                horizontalPadding: 8
            ) {
                withAnimation(.easeOut(duration: 0.16)) {
                    vm.isWiFiPickerOpen.toggle()
                    if vm.isWiFiPickerOpen {
                        vm.wifiSearchText = ""
                        vm.passwordTargetSSID = nil
                        vm.passwordError = nil
                        vm.onRescanWiFi?()
                    }
                }
            } content: {
                if vm.currentWiFiSSID != nil {
                    Image(systemName: "wifi")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(palette.fg2)
                }
                Text(vm.wifiButtonLabel)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(palette.fg)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(palette.faint)
                    .rotationEffect(.degrees(vm.isWiFiPickerOpen ? 180 : 0))
            }
        }
        .padding(.vertical, 7)
        .padding(.leading, 11)
        .padding(.trailing, 9)
    }

    // MARK: - Searchable Wi-Fi Picker (.pop)

    private var wifiPickerPanel: some View {
        VStack(spacing: 0) {
            // Search & Rescan Bar
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(palette.muted)

                TextField("筛选附近 Wi-Fi 网络…", text: $vm.wifiSearchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .foregroundColor(palette.fg)

                if !vm.wifiSearchText.isEmpty {
                    Button {
                        vm.wifiSearchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundColor(palette.faint)
                    }
                    .buttonStyle(.plain)
                }

                MagpieIconButton(
                    systemName: "arrow.clockwise",
                    tooltip: "重新扫描 Wi-Fi",
                    palette: palette,
                    isSpinning: vm.wifiState == .scanning
                ) {
                    vm.onRescanWiFi?()
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(palette.popBg)

            MagpieDivider(palette: palette)

            // Body: Permission / Scanning / Error / Network List
            switch vm.wifiState {
            case .permissionRequired(let message):
                VStack(spacing: 8) {
                    Text(message)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(palette.fg)
                    Text("macOS 要求授权定位服务后，CoreWLAN 才能返回附近 Wi-Fi 列表。")
                        .font(.system(size: 11.5))
                        .foregroundColor(palette.muted)
                        .multilineTextAlignment(.center)
                    MagpiePill(palette: palette, interactive: true) {
                        vm.onOpenLocationSettings?()
                    } content: {
                        Text("打开隐私与安全性设置…")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(palette.fg)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity)

            case .error(let message):
                VStack(spacing: 8) {
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundColor(palette.muted)
                    MagpiePill(palette: palette, interactive: true) {
                        vm.onRescanWiFi?()
                    } content: {
                        Text("重新扫描")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(palette.fg)
                    }
                }
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity)

            case .idle:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在扫描附近 Wi-Fi 网络…")
                        .font(.system(size: 12))
                        .foregroundColor(palette.muted)
                }
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)

            case .scanning where vm.wifiNetworks.isEmpty:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在扫描附近 Wi-Fi 网络…")
                        .font(.system(size: 12))
                        .foregroundColor(palette.muted)
                }
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)

            case .ready, .scanning:
                let list = vm.filteredWiFiNetworks
                if list.isEmpty {
                    Text(vm.wifiSearchText.isEmpty ? "未发现 Wi-Fi 网络" : "未找到匹配的 Wi-Fi 网络")
                        .font(.system(size: 12))
                        .foregroundColor(palette.muted)
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(list.enumerated()), id: \.element.id) { index, net in
                                if index == 1 && list.first?.isCurrent == true {
                                    HStack {
                                        Text("附近网络")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundColor(palette.muted)
                                        Spacer()
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.top, 5)
                                    .padding(.bottom, 2)
                                }

                                WiFiPickerRow(
                                    network: net,
                                    isConnecting: vm.connectingSSID == net.ssid,
                                    palette: palette
                                ) {
                                    handleWiFiTap(net)
                                }
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 205)
                }
            }

            // Inline Password Prompt Bar (when unknown secured network clicked)
            if let targetSSID = vm.passwordTargetSSID {
                MagpieDivider(palette: palette)
                VStack(alignment: .leading, spacing: 6) {
                    Text("加入“\(targetSSID)”需要密码")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(palette.fg)

                    HStack(spacing: 6) {
                        SecureField("输入 Wi-Fi 密码", text: $vm.passwordInput)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .foregroundColor(palette.fg)
                            .padding(.horizontal, 8)
                            .frame(height: 26)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(palette.card)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(palette.line, lineWidth: 1)
                            )
                            .onSubmit {
                                submitWiFiPassword(for: targetSSID)
                            }

                        MagpieTextButton(title: "取消", palette: palette, fontSize: 11.5) {
                            vm.passwordTargetSSID = nil
                            vm.passwordInput = ""
                            vm.passwordError = nil
                        }

                        Button {
                            submitWiFiPassword(for: targetSSID)
                        } label: {
                            Text("加入")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(.white)
                                .padding(.horizontal, 11)
                                .frame(height: 26)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(palette.accent)
                                )
                        }
                        .buttonStyle(.plain)
                    }

                    if let err = vm.passwordError {
                        Text(err)
                            .font(.system(size: 11))
                            .foregroundColor(palette.red)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(palette.card2)
            }

            // Picker Footer
            MagpieDivider(palette: palette)
            HStack {
                Text(wifiPickerFooterNote)
                    .font(.system(size: 11))
                    .foregroundColor(palette.muted)
                Spacer()
                MagpieTextButton(title: "系统 Wi-Fi 设置…", palette: palette, fontSize: 11.5) {
                    vm.onOpenWiFiSettings?()
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(palette.popBg)
        }
        .background(palette.card2)
    }

    private var wifiPickerFooterNote: String {
        switch vm.wifiState {
        case .permissionRequired: return "定位未授权"
        case .scanning: return "正在扫描…"
        case .error: return "扫描失败"
        case .idle: return "准备扫描"
        case .ready:
            let count = vm.filteredWiFiNetworks.count
            return vm.wifiSearchText.isEmpty ? "附近 \(count) 个网络" : "匹配 \(count) 个网络"
        }
    }

    private func handleWiFiTap(_ net: WiFiNetworkItem) {
        if net.isCurrent {
            withAnimation(.easeOut(duration: 0.14)) {
                vm.isWiFiPickerOpen = false
            }
            return
        }
        vm.passwordError = nil
        if net.isSecured && !net.isKnown {
            vm.passwordTargetSSID = net.ssid
            vm.passwordInput = ""
        } else {
            vm.passwordTargetSSID = nil
            vm.connectingSSID = net.ssid
            vm.onSelectWiFi?(net.ssid, nil)
        }
    }

    private func submitWiFiPassword(for ssid: String) {
        let pwd = vm.passwordInput
        guard !pwd.isEmpty else {
            vm.passwordError = "请输入密码后再加入"
            return
        }
        vm.passwordError = nil
        vm.connectingSSID = ssid
        vm.onSelectWiFi?(ssid, pwd)
    }

    // MARK: - Cellular Row & Drawer

    private var cellularRow: some View {
        let rowContent = HStack(spacing: 9) {
            Image(systemName: "cellularbars")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundColor(vm.moduleDetected ? palette.fg2 : palette.faint)
                .frame(width: 18, height: 18)

            VStack(alignment: .leading, spacing: 1.5) {
                Text(vm.moduleDetected ? "DJI 4G · \(vm.operatorDisplay)" : "DJI 4G 模块")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(palette.fg)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Circle()
                        .fill(cellularStatusDotColor)
                        .frame(width: 5.5, height: 5.5)
                    Text(cellularSubtitle)
                        .font(.system(size: 11.5))
                        .foregroundColor((vm.isRecoveringCellularLink || vm.isCellularLinkStalled) ? palette.amber : palette.muted)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            if vm.moduleDetected {
                HStack(spacing: 5) {
                    MagpiePill(palette: palette, horizontalPadding: 7) {
                        HStack(spacing: 2) {
                            ForEach(0..<4, id: \.self) { index in
                                Circle()
                                    .fill(index < vm.signalDots ? palette.green : palette.line)
                                    .frame(width: 4.5, height: 4.5)
                            }
                        }
                        Text(vm.signalDBM.map { "\($0) dBm" } ?? "--")
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundColor(palette.fg)
                    }

                    MagpiePill(palette: palette, horizontalPadding: 7) {
                        Text(vm.usbModeDescription)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(palette.fg)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(palette.faint)
                            .rotationEffect(.degrees(vm.isLTEDrawerExpanded ? 180 : 0))
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.vertical, 7)
        .padding(.leading, 11)
        .padding(.trailing, 9)
        .contentShape(Rectangle())

        return Group {
            if vm.moduleDetected {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        vm.isLTEDrawerExpanded.toggle()
                    }
                } label: {
                    rowContent
                }
                .buttonStyle(.plain)
            } else {
                rowContent
            }
        }
    }

    private var cellularStatusDotColor: Color {
        guard vm.moduleDetected else { return palette.faint }
        if vm.isRecoveringCellularLink || vm.isCellularLinkStalled {
            return palette.amber
        }
        return palette.green
    }

    private var cellularSubtitle: String {
        guard vm.moduleDetected else {
            if let err = vm.modemErrorText, !err.isEmpty {
                return err
            }
            return "未检测到 USB 模块"
        }
        if vm.isRecoveringCellularLink {
            return "正在恢复 4G 网卡…"
        }
        let base: String
        if vm.registration == "--" || vm.registration.isEmpty {
            base = vm.networkMode
        } else {
            base = "\(vm.networkMode) · \(vm.registration)"
        }
        if vm.isCellularLinkStalled {
            return "\(base) · 网卡未就绪"
        }
        if !vm.privacyModeEnabled,
           case .ready(let loc) = vm.cellLocationState,
           let area = loc.shortArea, !area.isEmpty {
            return "\(base) · \(area)"
        }
        return base
    }

    private var cellularDetailDrawer: some View {
        VStack(alignment: .leading, spacing: 9) {
            if vm.simPinStatus == .simPinRequired {
                simPinUnlockSection
                MagpieDivider(palette: palette)
            }

            cellLocationSection

            MagpieDivider(palette: palette)

            socksProxySection

            MagpieDivider(palette: palette)

            HStack(spacing: 6) {
                Text(
                    vm.isRecoveringCellularLink
                        ? "正在恢复 4G 网卡…"
                        : (vm.isCellularLinkStalled ? "4G 网卡未就绪" : "USB 唤醒恢复：已就绪")
                )
                    .font(.system(size: 11))
                    .foregroundColor((vm.isRecoveringCellularLink || vm.isCellularLinkStalled) ? palette.amber : palette.muted)
                Spacer()
                if vm.isCellularLinkStalled || vm.isRecoveringCellularLink {
                    MagpiePill(
                        palette: palette,
                        interactive: !vm.isRecoveringCellularLink,
                        height: 22,
                        horizontalPadding: 8
                    ) {
                        vm.onRecoverCellularLink?()
                    } content: {
                        if vm.isRecoveringCellularLink {
                            ProgressView().controlSize(.mini)
                        }
                        Text(vm.isRecoveringCellularLink ? "恢复中…" : "恢复网卡")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(palette.amber)
                    }
                }
                if let mode = vm.usbMode, mode != 1 {
                    MagpiePill(
                        palette: palette,
                        interactive: !vm.isSwitchingECM,
                        height: 22,
                        horizontalPadding: 8
                    ) {
                        vm.onSwitchToECM?()
                    } content: {
                        if vm.isSwitchingECM {
                            ProgressView().controlSize(.mini)
                        }
                        Text(vm.isSwitchingECM ? "切换中…" : "切 ECM 上网")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(palette.accent)
                    }
                }
                MagpiePill(
                    palette: palette,
                    interactive: !vm.isRebootingModule,
                    height: 22,
                    horizontalPadding: 8
                ) {
                    vm.onRebootModule?()
                } content: {
                    if vm.isRebootingModule {
                        ProgressView().controlSize(.mini)
                    }
                    Text(vm.isRebootingModule ? "正在重启…" : "重启模块")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(palette.fg)
                }
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 9)
        .padding(.leading, 38)
        .padding(.trailing, 11)
        .background(palette.card2)
    }

    private var simPinUnlockSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("SIM 卡已启用 PIN 锁定")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(palette.amber)

            HStack(spacing: 6) {
                SecureField("输入 4–8 位 SIM PIN", text: $vm.simPinDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(palette.fg)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(palette.card)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(palette.line, lineWidth: 1)
                    )
                    .onSubmit {
                        vm.onUnlockSIMPin?(vm.simPinDraft)
                    }

                MagpiePill(
                    palette: palette,
                    interactive: !vm.isUnlockingSIMPin,
                    height: 24,
                    horizontalPadding: 9
                ) {
                    vm.onUnlockSIMPin?(vm.simPinDraft)
                } content: {
                    if vm.isUnlockingSIMPin {
                        ProgressView().controlSize(.mini)
                    }
                    Text(vm.isUnlockingSIMPin ? "解锁中…" : "解锁")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(palette.accent)
                }
            }

            if let err = vm.simPinError, !err.isEmpty {
                Text(err)
                    .font(.system(size: 10.5))
                    .foregroundColor(palette.red)
            }
        }
    }

    private var socksProxySection: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text("双网代理与分流")
                        .font(.system(size: 11))
                        .foregroundColor(palette.muted)
                    if vm.socksProxyState.isRunning {
                        Circle()
                            .fill(palette.green)
                            .frame(width: 5, height: 5)
                    }
                }
                Text(socksProxyStatusText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(socksProxyStatusColor)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            MagpiePill(
                palette: palette,
                interactive: true,
                height: 22,
                horizontalPadding: 9
            ) {
                vm.onOpenSplitRoutingWindow?()
            } content: {
                Text("打开配置…")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(palette.accent)
            }
        }
    }

    private var socksProxyStatusText: String {
        switch vm.socksProxyState {
        case .stopped:
            return "未开启"
        case .running(let port, let iface, let conns):
            if let iface, !iface.isEmpty {
                return ":\(port) (\(iface)) · \(conns) 连接"
            }
            return ":\(port) · 等待 4G 网卡"
        case .failed(let msg):
            return msg
        }
    }

    private var socksProxyStatusColor: Color {
        switch vm.socksProxyState {
        case .running(_, let iface, _):
            return (iface?.isEmpty == false) ? palette.green : palette.amber
        case .failed:
            return palette.amber
        case .stopped:
            return palette.muted
        }
    }

    @ViewBuilder
    private var cellLocationSection: some View {
        switch vm.cellLocationState {
        case .idle:
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("基站位置")
                        .font(.system(size: 11))
                        .foregroundColor(palette.muted)
                    Text("未查询")
                        .font(.system(size: 11.5))
                        .foregroundColor(palette.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                MagpiePill(
                    palette: palette,
                    interactive: true,
                    height: 22,
                    horizontalPadding: 8
                ) {
                    vm.onLocateCell?(false)
                } content: {
                    Image(systemName: "mappin.and.ellipse")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(palette.accent)
                    Text("定位")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(palette.accent)
                }
            }

        case .locating:
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("基站位置")
                        .font(.system(size: 11))
                        .foregroundColor(palette.muted)
                    Text("正在查询基站坐标并解析地名…")
                        .font(.system(size: 11.5))
                        .foregroundColor(palette.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                MagpiePill(palette: palette, height: 22, horizontalPadding: 8) {
                    ProgressView().controlSize(.mini)
                    Text("定位中")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(palette.fg)
                }
            }

        case .ready(let loc):
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text("基站位置")
                            .font(.system(size: 11))
                            .foregroundColor(palette.muted)
                        Text(loc.source.badgeText)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundColor(loc.source.isFallback ? palette.amber : palette.muted)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(loc.source.isFallback ? palette.amber.opacity(0.14) : palette.card)
                            )
                    }
                    Text(vm.privacyModeEnabled ? "位置已隐藏（隐私模式）" : loc.address)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(vm.privacyModeEnabled ? palette.muted : palette.fg)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(vm.privacyModeEnabled ? "••.••••, •••.••••" : loc.metaText)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(palette.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                HStack(spacing: 5) {
                    MagpiePill(
                        palette: palette,
                        interactive: true,
                        height: 22,
                        horizontalPadding: 8
                    ) {
                        vm.onOpenLocationInMaps?()
                    } content: {
                        Text("地图")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(palette.fg)
                    }

                    MagpiePill(
                        palette: palette,
                        interactive: true,
                        height: 22,
                        horizontalPadding: 6
                    ) {
                        vm.onLocateCell?(true)
                    } content: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(palette.fg2)
                    }
                    .help("重新定位")
                }
            }

        case .notFound:
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("基站位置")
                        .font(.system(size: 11))
                        .foregroundColor(palette.muted)
                    Text("免费基站库暂未收录当前基站")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(palette.amber)
                        .lineLimit(1)
                    Text("已尝试 cellocation 与 BeaconDB")
                        .font(.system(size: 10.5))
                        .foregroundColor(palette.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                MagpiePill(
                    palette: palette,
                    interactive: true,
                    height: 22,
                    horizontalPadding: 8
                ) {
                    vm.onLocateCell?(true)
                } content: {
                    Text("重试")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(palette.fg)
                }
            }

        case .failed(let message):
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("基站位置")
                        .font(.system(size: 11))
                        .foregroundColor(palette.muted)
                    Text(message)
                        .font(.system(size: 11.5))
                        .foregroundColor(palette.amber)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 6)
                MagpiePill(
                    palette: palette,
                    interactive: true,
                    height: 22,
                    horizontalPadding: 8
                ) {
                    vm.onLocateCell?(true)
                } content: {
                    Text("重试")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(palette.fg)
                }
            }
        }
    }

    private var sessionTrafficRow: some View {
        Button {
            withAnimation(.easeOut(duration: 0.16)) {
                vm.isTrafficExpanded.toggle()
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: "chart.bar.xaxis")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(palette.fg2)
                    .frame(width: 18, height: 18)

                VStack(alignment: .leading, spacing: 1.5) {
                    Text("4G 流量")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(palette.fg)
                    HStack(spacing: 4) {
                        Text(vm.trafficScope.title)
                            .font(.system(size: 11.5))
                            .foregroundColor(palette.muted)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundColor(palette.faint)
                            .rotationEffect(.degrees(vm.isTrafficExpanded ? 180 : 0))
                    }
                }

                Spacer(minLength: 6)

                HStack(spacing: 5) {
                    MagpiePill(palette: palette, horizontalPadding: 7) {
                        Text("↓")
                            .font(.system(size: 11))
                            .foregroundColor(palette.faint)
                        Text(vm.sessionRxText)
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundColor(palette.fg)
                    }

                    MagpiePill(palette: palette, horizontalPadding: 7) {
                        Text("↑")
                            .font(.system(size: 11))
                            .foregroundColor(palette.faint)
                        Text(vm.sessionTxText)
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundColor(palette.fg)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .padding(.vertical, 7)
            .padding(.leading, 11)
            .padding(.trailing, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var trafficDetailDrawer: some View {
        let snap = vm.trafficSnapshot
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                segmentedSwitch(
                    options: TrafficScope.allCases.map { ($0, $0.shortLabel) },
                    selection: vm.trafficScope
                ) { scope in
                    vm.selectTrafficScope(scope)
                }

                Spacer(minLength: 6)

                MagpiePill(
                    palette: palette,
                    interactive: true,
                    height: 22,
                    horizontalPadding: 8
                ) {
                    vm.onResetTraffic?(vm.trafficScope)
                } content: {
                    Text("清零\(vm.trafficScope.shortLabel)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(palette.muted)
                }
            }

            HStack(spacing: 12) {
                trafficMetricColumn(title: "今日", rx: snap.todayRx, tx: snap.todayTx)
                trafficMetricColumn(title: "本月", rx: snap.monthRx, tx: snap.monthTx)
            }
        }
        .padding(.top, 8)
        .padding(.bottom, 9)
        .padding(.leading, 38)
        .padding(.trailing, 11)
        .background(palette.card2)
    }

    private func trafficMetricColumn(title: String, rx: Int64, tx: Int64) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundColor(palette.muted)
            Text("↓ \(PanelViewModel.formatBytes(rx)) · ↑ \(PanelViewModel.formatBytes(tx))")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundColor(palette.fg)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - View 2: SMS Inbox

    private var smsInboxView: some View {
        VStack(spacing: 6) {
            MagpieCard(palette: palette) {
                // Single Unified Toolbar: Phone Number (click to edit) | On-demand Search | Compose
                smsUnifiedToolbar

                // Inline SMS Composer Drawer (.card-2)
                if vm.isComposerOpen {
                    MagpieDivider(palette: palette)
                    smsComposerDrawer
                }

                MagpieDivider(palette: palette)

                // Module disconnected cache notice
                if !vm.moduleDetected {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(palette.amber)
                            .frame(width: 5.5, height: 5.5)
                        Text(vm.modemErrorText ?? "未检测到 4G 模块，当前显示本地缓存短信")
                            .font(.system(size: 11.5))
                            .foregroundColor(palette.amber)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(palette.amberSoft)

                    MagpieDivider(palette: palette)
                }

                // SMS Content Area
                if vm.isLoadingSMS && vm.smsMessages.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在读取短信…")
                            .font(.system(size: 12))
                            .foregroundColor(palette.muted)
                    }
                    .padding(.vertical, 28)
                    .frame(maxWidth: .infinity)
                } else if vm.filteredSMSMessages.isEmpty {
                    emptySMSState(
                        title: vm.smsSearchText.isEmpty ? "暂无短信" : "未找到匹配短信",
                        subtitle: vm.smsSearchText.isEmpty ? "收到新短信时将自动同步到此处" : "试试其他关键词或清空搜索"
                    )
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(vm.filteredSMSMessages.enumerated()), id: \.element.id) { index, message in
                                if index > 0 {
                                    MagpieDivider(palette: palette)
                                }
                                SMSMessageRow(
                                    message: message,
                                    isExpanded: vm.expandedSMSID == message.id,
                                    isCodeFlashing: vm.flashingCodeID == message.id,
                                    privacyMode: vm.privacyModeEnabled,
                                    displaySender: vm.displayPhone(message.sender),
                                    palette: palette,
                                    onToggleExpand: {
                                        withAnimation(.easeOut(duration: 0.14)) {
                                            let opening = (vm.expandedSMSID != message.id)
                                            vm.expandedSMSID = opening ? message.id : nil
                                            if opening && message.code != nil {
                                                vm.onMarkOTPRead?(message.id)
                                            }
                                        }
                                    },
                                    onCopyCode: { code in
                                        vm.onMarkOTPRead?(message.id)
                                        vm.copyToClipboard(
                                            code,
                                            toastMessage: vm.privacyModeEnabled ? "验证码已复制" : "验证码 \(code) 已复制",
                                            flashID: message.id
                                        )
                                    },
                                    onCopyFull: {
                                        vm.copyToClipboard(
                                            message.content,
                                            toastMessage: vm.privacyModeEnabled ? "短信全文已复制" : "已复制来自 \(message.sender) 的短信"
                                        )
                                    },
                                    onReply: {
                                        withAnimation(.easeOut(duration: 0.15)) {
                                            vm.openReplyComposer(to: message.sender)
                                        }
                                    },
                                    onDelete: {
                                        vm.onDeleteSMS?(message.id)
                                    }
                                )
                            }
                        }
                    }
                    .frame(maxHeight: 310)
                }
            }

            // Quiet SMS Telemetry Strip
            HStack {
                Text(vm.smsTelemetryLine)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundColor(palette.muted)
                    .lineLimit(1)
                Spacer()
                if !vm.smsMessages.isEmpty {
                    MagpieTextButton(title: "清空", palette: palette, fontSize: 11) {
                        vm.onClearAllSMS?()
                    }
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private var smsUnifiedToolbar: some View {
        HStack(spacing: 6) {
            if vm.isEditingPhoneNumber {
                Image(systemName: "simcard")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(palette.muted)
                    .frame(width: 15)

                TextField("输入本机号码", text: $vm.phoneNumberDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(palette.fg)
                    .padding(.horizontal, 7)
                    .frame(height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(palette.card2)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(palette.accent, lineWidth: 1)
                    )
                    .onSubmit {
                        vm.onSaveCustomPhoneNumber?(vm.phoneNumberDraft)
                    }

                MagpieTextButton(title: "取消", palette: palette, fontSize: 11) {
                    vm.isEditingPhoneNumber = false
                }

                Button {
                    vm.onSaveCustomPhoneNumber?(vm.phoneNumberDraft)
                } label: {
                    Text("保存")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(.white)
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(palette.accent)
                        )
                }
                .buttonStyle(.plain)
            } else if vm.isSMSSearchOpen {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(palette.accent)
                    .frame(width: 15)

                TextField("搜索发件人、短信内容或验证码…", text: $vm.smsSearchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundColor(palette.fg)

                MagpieIconButton(
                    systemName: "xmark",
                    tooltip: "退出搜索 (Esc)",
                    palette: palette
                ) {
                    withAnimation(.easeOut(duration: 0.14)) {
                        vm.isSMSSearchOpen = false
                        vm.smsSearchText = ""
                    }
                }
            } else {
                SMSPhoneNumberButton(
                    phoneNumber: vm.phoneNumber.map(vm.displayPhone),
                    moduleDetected: vm.moduleDetected,
                    simInserted: vm.simInserted && !vm.privacyModeEnabled,
                    palette: palette
                ) {
                    guard vm.moduleDetected && vm.simInserted && !vm.privacyModeEnabled else { return }
                    vm.phoneNumberDraft = vm.phoneNumber ?? ""
                    withAnimation(.easeOut(duration: 0.14)) {
                        vm.isEditingPhoneNumber = true
                    }
                }

                Spacer(minLength: 6)

                MagpieIconButton(
                    systemName: "magnifyingglass",
                    tooltip: "搜索短信",
                    palette: palette
                ) {
                    withAnimation(.easeOut(duration: 0.14)) {
                        vm.isSMSSearchOpen = true
                    }
                }

                MagpiePill(
                    palette: palette,
                    interactive: vm.moduleDetected,
                    isOpen: vm.isComposerOpen,
                    height: 23,
                    horizontalPadding: 8
                ) {
                    withAnimation(.easeOut(duration: 0.15)) {
                        vm.isComposerOpen.toggle()
                        vm.composeError = nil
                    }
                } content: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundColor(vm.isComposerOpen ? palette.accent : (vm.moduleDetected ? palette.fg2 : palette.faint))
                    Text("发短信")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(vm.moduleDetected ? palette.fg : palette.faint)
                }
            }
        }
        .frame(height: 36)
        .padding(.horizontal, 10)
    }

    private var smsComposerDrawer: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("收件人")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(palette.muted)
                    .frame(width: 40, alignment: .leading)

                TextField("如 10010 或手机号", text: $vm.composeRecipient)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(palette.fg)
                    .padding(.horizontal, 8)
                    .frame(height: 25)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(palette.card)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(palette.line, lineWidth: 1)
                    )
            }

            TextField("输入短信内容（支持中文与长短信）", text: $vm.composeBody, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundColor(palette.fg)
                .lineLimit(2 ... 4)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(palette.card)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(palette.line, lineWidth: 1)
                )

            if let err = vm.composeError {
                Text(err)
                    .font(.system(size: 11))
                    .foregroundColor(palette.red)
            }

            HStack(spacing: 6) {
                Text("\(vm.composeBody.count) 字")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundColor(palette.muted)

                Spacer()

                MagpieTextButton(title: "取消", palette: palette, fontSize: 11.5) {
                    withAnimation(.easeOut(duration: 0.14)) {
                        vm.isComposerOpen = false
                        vm.composeError = nil
                    }
                }

                Button {
                    vm.onSendSMS?(vm.composeRecipient, vm.composeBody)
                } label: {
                    HStack(spacing: 4) {
                        if vm.isSendingSMS {
                            ProgressView().controlSize(.mini)
                        }
                        Text(vm.isSendingSMS ? "发送中…" : "发送")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .frame(height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(vm.isSendingSMS ? palette.accent.opacity(0.65) : palette.accent)
                    )
                }
                .buttonStyle(.plain)
                .disabled(vm.isSendingSMS)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(palette.card2)
    }

    private func emptySMSState(title: String, subtitle: String) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(palette.fg)
            Text(subtitle)
                .font(.system(size: 11.5))
                .foregroundColor(palette.muted)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 32)
        .frame(maxWidth: .infinity)
    }

    // MARK: - View 3: Inline Settings

    private var settingsView: some View {
        ScrollView {
            VStack(spacing: 8) {
                // Group 1: General & Appearance
                MagpieCard(palette: palette) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text("状态栏图标")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(palette.fg)
                            Text("经典图标或 Duo 三合一")
                                .font(.system(size: 11.5))
                                .foregroundColor(palette.muted)
                        }
                        Spacer(minLength: 8)
                        segmentedSwitch(
                            options: [(false, "经典"), (true, "Duo")],
                            selection: vm.duoEnabled
                        ) { newValue in
                            vm.duoEnabled = newValue
                            vm.onSetDuoEnabled?(newValue)
                            vm.showToast(newValue ? "状态栏已切换为 Duo 三合一图标" : "状态栏已切换为经典图标")
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 11)

                    MagpieDivider(palette: palette)

                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text("界面外观")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(palette.fg)
                            Text("跟随系统或浅色/深色")
                                .font(.system(size: 11.5))
                                .foregroundColor(palette.muted)
                        }
                        Spacer(minLength: 8)
                        segmentedSwitch(
                            options: PanelAppearance.allCases.map { ($0, $0.label) },
                            selection: vm.appearance
                        ) { newValue in
                            vm.appearance = newValue
                            vm.onSetAppearance?(newValue)
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 11)

                    MagpieDivider(palette: palette)

                    settingsToggleRow(
                        title: "登录时自动启动",
                        subtitle: "开机后静默驻留菜单栏",
                        isOn: vm.launchAtLogin
                    ) { next in
                        vm.launchAtLogin = next
                        vm.onSetLaunchAtLogin?(next)
                    }

                    MagpieDivider(palette: palette)

                    settingsToggleRow(
                        title: "演示隐私模式",
                        subtitle: "隐藏号码、短信、验证码与卡标识",
                        isOn: vm.privacyModeEnabled
                    ) { next in
                        vm.privacyModeEnabled = next
                        vm.onSetPrivacyMode?(next)
                    }
                }

                // Group 2: SMS & Notifications
                MagpieCard(palette: palette) {
                    settingsToggleRow(
                        title: "后台新短信通知",
                        subtitle: "收到短信弹系统横幅并可一键复制验证码",
                        isOn: vm.smsNotificationsEnabled
                    ) { next in
                        vm.smsNotificationsEnabled = next
                        vm.onSetSMSNotificationsEnabled?(next)
                    }

                    MagpieDivider(palette: palette)

                    settingsToggleRow(
                        title: "验证码 30 分钟自动删除",
                        subtitle: "复制或展开验证码短信 30 分钟后自动清理",
                        isOn: vm.autoDeleteReadOTPs
                    ) { next in
                        vm.autoDeleteReadOTPs = next
                        vm.onSetAutoDeleteReadOTPs?(next)
                    }
                }

                // Group 3: Per-App 4G Split Routing (Clash Verge Incremental Merge YAML)
                splitRoutingSettingsCard

                // Group 4: Module, SIM Info & Updates
                MagpieCard(palette: palette) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text("4G 模块与 SIM 状态")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(palette.fg)
                            Text(vm.moduleDetected ? "QDC507 · \(vm.simPinStatus.displayText)" : "未检测到 USB 4G 模块")
                                .font(.system(size: 11.5))
                                .foregroundColor(vm.simPinStatus == .simPinRequired ? palette.amber : palette.muted)
                        }
                        Spacer(minLength: 8)
                        Text(vm.moduleDetected ? "直连中" : "待机")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(vm.moduleDetected ? palette.green : palette.muted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(vm.moduleDetected ? palette.greenSoft : palette.segTrack))
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 11)

                    if vm.moduleDetected {
                        MagpieDivider(palette: palette)
                        simIdentifierRow(label: "IMEI", rawValue: vm.currentIMEI)
                        MagpieDivider(palette: palette)
                        simIdentifierRow(label: "IMSI", rawValue: vm.currentIMSI)
                        MagpieDivider(palette: palette)
                        simIdentifierRow(label: "ICCID", rawValue: vm.currentICCID)
                    }

                    MagpieDivider(palette: palette)

                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text("定位权限（Wi-Fi 列表）")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(palette.fg)
                            Text(vm.locationPermissionSummary)
                                .font(.system(size: 11.5))
                                .foregroundColor(palette.muted)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        MagpiePill(palette: palette, interactive: true) {
                            vm.onOpenLocationSettings?()
                        } content: {
                            Text("隐私设置…")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundColor(palette.fg)
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 11)

                    MagpieDivider(palette: palette)

                    updateSettingsRow
                }
            }
        }
        .frame(maxHeight: 420)
    }

    private var splitRoutingSettingsCard: some View {
        let s = vm.splitRoutingSummary
        let statusLine: String = {
            var parts: [String] = []
            if vm.socksProxyEnabled {
                parts.append("代理已开启")
            }
            if s.totalConfigured > 0 {
                parts.append("4G \(s.cellularCount) · Wi-Fi \(s.wifiCount)")
            }
            return parts.isEmpty ? "默认 / 4G / Wi-Fi" : parts.joined(separator: " · ")
        }()
        return MagpieCard(palette: palette) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("双网代理与 App 分流")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(palette.fg)
                    Text(statusLine)
                        .font(.system(size: 11.5))
                        .foregroundColor((vm.socksProxyEnabled || s.totalConfigured > 0) ? palette.accent : palette.muted)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                MagpiePill(palette: palette, interactive: true) {
                    vm.onOpenSplitRoutingWindow?()
                } content: {
                    Text("打开配置…")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(palette.accent)
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 11)
        }
    }

    private func settingsToggleRow(
        title: String,
        subtitle: String,
        isOn: Bool,
        onToggle: @escaping (Bool) -> Void
    ) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(palette.fg)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundColor(palette.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            segmentedSwitch(
                options: [(false, "关"), (true, "开")],
                selection: isOn,
                onSelect: onToggle
            )
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 11)
    }

    private func simIdentifierRow(label: String, rawValue: String?) -> some View {
        let display = vm.displayIdentifier(rawValue)
        let canCopy = (rawValue?.isEmpty == false)
        return Button {
            guard let rawValue, !rawValue.isEmpty else { return }
            vm.copyToClipboard(
                rawValue,
                toastMessage: vm.privacyModeEnabled ? "\(label) 已复制" : "已复制 \(label) \(rawValue)"
            )
        } label: {
            HStack(spacing: 8) {
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(palette.muted)
                    .frame(width: 46, alignment: .leading)
                Text(display)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundColor(canCopy ? palette.fg : palette.faint)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                if canCopy {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 10.5))
                        .foregroundColor(palette.faint)
                }
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canCopy)
        .help(canCopy ? "点击复制 \(label)" : "")
    }

    private var updateSettingsRow: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1.5) {
                Text("版本 v\(vm.appVersion)")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(palette.fg)
                Text(updateStatusSubtitle)
                    .font(.system(size: 11.5))
                    .foregroundColor(updateStatusColor)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            switch vm.updateState {
            case .checking:
                MagpiePill(palette: palette) {
                    ProgressView().controlSize(.mini)
                    Text("检查中…")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(palette.muted)
                }
            case .updateAvailable(let version, let url, _):
                MagpiePill(palette: palette, interactive: true) {
                    vm.onOpenUpdateURL?(url)
                } content: {
                    Text("下载 v\(version)")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(palette.accent)
                }
            default:
                MagpiePill(palette: palette, interactive: true) {
                    vm.onCheckForUpdates?()
                } content: {
                    Text("检查更新")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(palette.fg)
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 11)
    }

    private var updateStatusSubtitle: String {
        switch vm.updateState {
        case .idle:
            return "通过 GitHub Releases 检查更新"
        case .checking:
            return "正在连接 GitHub…"
        case .upToDate:
            return "当前已是最新版本"
        case .updateAvailable(let version, _, _):
            return "发现新版本 v\(version) 可用"
        case .failed(let msg):
            return msg
        }
    }

    private var updateStatusColor: Color {
        switch vm.updateState {
        case .updateAvailable: return palette.accent
        case .failed: return palette.amber
        default: return palette.muted
        }
    }

    private func segmentedSwitch<T: Equatable>(
        options: [(T, String)],
        selection: T,
        onSelect: @escaping (T) -> Void
    ) -> some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let isSelected = option.0 == selection
                Button {
                    withAnimation(.easeOut(duration: 0.14)) {
                        onSelect(option.0)
                    }
                } label: {
                    Text(option.1)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(isSelected ? palette.fg : palette.ctlFg)
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(isSelected ? palette.segThumb : Color.clear)
                                .shadow(
                                    color: isSelected ? palette.pillShadow : Color.clear,
                                    radius: 1.2,
                                    x: 0,
                                    y: 0.8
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

    // MARK: - Footer (.foot)

    private var footerBar: some View {
        HStack(spacing: 8) {
            if let toast = vm.toast {
                HStack(spacing: 4) {
                    Text(toast.isWarning ? "!" : "✓")
                        .font(.system(size: 11, weight: .bold))
                    Text(toast.text)
                        .font(.system(size: 11.5, weight: .medium))
                        .lineLimit(1)
                }
                .foregroundColor(toast.isWarning ? palette.amber : palette.green)
                .padding(.horizontal, 8)
                .padding(.vertical, 2.5)
                .background(
                    Capsule().fill(toast.isWarning ? palette.amberSoft : palette.greenSoft)
                )
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else {
                HStack(spacing: 6) {
                    Circle()
                        .fill(vm.moduleDetected ? palette.green : palette.faint)
                        .frame(width: 5.5, height: 5.5)
                    Text(vm.moduleDetected ? "USB 直连 · QDC507" : "未检测到 4G 模块")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(palette.muted)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            MagpieTextButton(title: "退出", palette: palette) {
                vm.onQuit?()
            }
            .keyboardShortcut("q", modifiers: .command)
        }
        .frame(minHeight: 30)
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.top, 2)
        .padding(.bottom, 7)
        .animation(.easeOut(duration: 0.16), value: vm.toast)
    }
}

// MARK: - Supporting Subviews

private struct WiFiPickerRow: View {
    let network: WiFiNetworkItem
    let isConnecting: Bool
    let palette: MagpiePalette
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "wifi", variableValue: network.signalStrength)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(network.isCurrent ? palette.accent : palette.fg2)
                    .frame(width: 16)

                Text(network.ssid)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(palette.fg)
                    .lineLimit(1)

                Text(network.isKnown ? network.bandLabel : "\(network.bandLabel) · 未知")
                    .font(.system(size: 11))
                    .foregroundColor(palette.muted)
                    .lineLimit(1)

                Spacer(minLength: 6)

                if network.isSecured {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9.5))
                        .foregroundColor(palette.muted)
                }

                if isConnecting {
                    ProgressView()
                        .controlSize(.mini)
                } else if network.isCurrent {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(palette.accent)
                } else {
                    Text("\(network.rssi)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(palette.faint)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(network.isCurrent ? palette.sel : (isHovered ? palette.pillHover : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

private struct SMSMessageRow: View {
    let message: SMSMessage
    let isExpanded: Bool
    let isCodeFlashing: Bool
    let privacyMode: Bool
    let displaySender: String
    let palette: MagpiePalette
    let onToggleExpand: () -> Void
    let onCopyCode: (String) -> Void
    let onCopyFull: () -> Void
    let onReply: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    private var isOutgoing: Bool {
        message.isOutgoing == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(isOutgoing ? "发往 \(displaySender)" : displaySender)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(palette.fg)
                    .lineLimit(1)

                if isOutgoing {
                    Text("已发送")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(palette.muted)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(palette.segTrack))
                }

                Spacer(minLength: 6)

                Text(message.formattedTime)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundColor(palette.muted)
            }

            Text(privacyMode ? "内容已隐藏（演示隐私模式）" : message.content)
                .font(.system(size: 12))
                .foregroundColor(privacyMode ? palette.muted : palette.fg2)
                .lineSpacing(2)
                .lineLimit(isExpanded ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)

            if let code = message.code {
                HStack(spacing: 6) {
                    Button {
                        onCopyCode(code)
                    } label: {
                        HStack(spacing: 5) {
                            Text(privacyMode ? "验证码 ••••••" : "验证码 \(code)")
                                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundColor(isCodeFlashing ? palette.green : palette.accent)
                        .padding(.horizontal, 8)
                        .frame(height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isCodeFlashing ? palette.greenSoft : palette.accentSoft)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(isCodeFlashing ? palette.green : Color.clear, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("点击一键复制验证码")

                    Spacer()

                    if isExpanded {
                        if !isOutgoing {
                            MagpieTextButton(title: "回复", palette: palette, fontSize: 11, action: onReply)
                        }
                        MagpieTextButton(title: "复制全文", palette: palette, fontSize: 11, action: onCopyFull)
                        MagpieTextButton(title: "删除", palette: palette, fontSize: 11, action: onDelete)
                    } else {
                        Text("点击展开")
                            .font(.system(size: 10.5))
                            .foregroundColor(palette.faint)
                    }
                }
                .padding(.top, 3)
            } else if isExpanded {
                HStack(spacing: 4) {
                    Spacer()
                    if !isOutgoing {
                        MagpieTextButton(title: "回复", palette: palette, fontSize: 11, action: onReply)
                    }
                    MagpieTextButton(title: "复制全文", palette: palette, fontSize: 11, action: onCopyFull)
                    MagpieTextButton(title: "删除", palette: palette, fontSize: 11, action: onDelete)
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isHovered ? palette.card2 : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture(perform: onToggleExpand)
        .onHover { isHovered = $0 }
    }
}

private struct SMSPhoneNumberButton: View {
    let phoneNumber: String?
    let moduleDetected: Bool
    let simInserted: Bool
    let palette: MagpiePalette
    let action: () -> Void

    @State private var isHovered = false

    private var canEdit: Bool {
        moduleDetected && simInserted
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "simcard")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(moduleDetected ? palette.muted : palette.faint)

                if let number = phoneNumber, !number.isEmpty {
                    Text(number)
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(palette.fg)
                        .lineLimit(1)
                } else if !moduleDetected {
                    Text("未连接模块")
                        .font(.system(size: 12))
                        .foregroundColor(palette.faint)
                } else if !simInserted {
                    Text("未检测到 SIM")
                        .font(.system(size: 12))
                        .foregroundColor(palette.faint)
                } else {
                    Text("点击录入本机号码")
                        .font(.system(size: 12))
                        .foregroundColor(palette.muted)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(canEdit && isHovered ? palette.pillHover : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canEdit)
        .help(canEdit ? "点击直接编辑本机号码" : "")
        .onHover { isHovered = $0 }
    }
}
