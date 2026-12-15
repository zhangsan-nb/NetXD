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
                    systemName: "arrow.up.right.square",
                    tooltip: "打开 DJOneHub 本地管理页",
                    palette: palette
                ) {
                    vm.onOpenDJOneHub?()
                }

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

                // Row 2: Live Speed (only when online)
                if vm.isOnline {
                    MagpieDivider(palette: palette)
                    liveSpeedRow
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

                // Row 5: Session Traffic (when 4G module detected)
                if vm.moduleDetected {
                    MagpieDivider(palette: palette)
                    sessionTrafficRow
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
        HStack(spacing: 9) {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(palette.fg2)
                .frame(width: 18, height: 18)

            Text("实时网速")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(palette.fg)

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
        .frame(minHeight: 40)
        .padding(.vertical, 4)
        .padding(.leading, 11)
        .padding(.trailing, 9)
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
                        .fill(vm.moduleDetected ? palette.green : palette.faint)
                        .frame(width: 5.5, height: 5.5)
                    Text(cellularSubtitle)
                        .font(.system(size: 11.5))
                        .foregroundColor(palette.muted)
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

    private var cellularSubtitle: String {
        guard vm.moduleDetected else {
            return vm.hubOnline ? "未检测到 USB 模块" : "DJOneHub 服务未就绪"
        }
        if vm.registration == "--" || vm.registration.isEmpty {
            return vm.networkMode
        }
        return "\(vm.networkMode) · \(vm.registration)"
    }

    private var cellularDetailDrawer: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("SIM 卡与制式")
                        .font(.system(size: 11))
                        .foregroundColor(palette.muted)
                    Text("\(vm.simInserted ? "已插入" : "未检测到") · \(vm.networkMode)")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(palette.fg)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 2) {
                    Text("网络注册")
                        .font(.system(size: 11))
                        .foregroundColor(palette.muted)
                    Text(vm.registration)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(palette.fg)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            MagpieDivider(palette: palette)

            HStack {
                Text("USB 唤醒自动恢复：已就绪")
                    .font(.system(size: 11))
                    .foregroundColor(palette.muted)
                Spacer()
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
                    Text(vm.isRebootingModule ? "正在重启…" : "重启 4G 模块")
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

    private var sessionTrafficRow: some View {
        HStack(spacing: 9) {
            Image(systemName: "clock")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundColor(palette.fg2)
                .frame(width: 18, height: 18)

            VStack(alignment: .leading, spacing: 1.5) {
                Text("本次流量")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(palette.fg)
                Text("本次会话")
                    .font(.system(size: 11.5))
                    .foregroundColor(palette.muted)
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
    }

    // MARK: - View 2: SMS Inbox

    private var smsInboxView: some View {
        VStack(spacing: 6) {
            MagpieCard(palette: palette) {
                // Search & Manual Refresh Header
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(palette.muted)

                    TextField("搜索发件人、短信内容或验证码…", text: $vm.smsSearchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .foregroundColor(palette.fg)

                    if !vm.smsSearchText.isEmpty {
                        Button {
                            vm.smsSearchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11.5))
                                .foregroundColor(palette.faint)
                        }
                        .buttonStyle(.plain)
                    }

                    MagpiePill(
                        palette: palette,
                        interactive: !vm.isPullingSMS,
                        height: 22,
                        horizontalPadding: 8
                    ) {
                        vm.onPullSMS?()
                    } content: {
                        Text(vm.isPullingSMS ? "收取中…" : "立即收取")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(palette.fg)
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7)

                MagpieDivider(palette: palette)

                // Module disconnected cache notice
                if !vm.moduleDetected && vm.hubOnline {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(palette.amber)
                            .frame(width: 5.5, height: 5.5)
                        Text("未检测到 4G 模块，当前显示 DJOneHub 本地缓存短信")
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
                if !vm.hubOnline && vm.smsMessages.isEmpty {
                    emptySMSState(
                        title: "无法连接 DJOneHub",
                        subtitle: vm.smsErrorText ?? "请确认本地服务 127.0.0.1:7575 正在运行"
                    )
                } else if vm.isLoadingSMS && vm.smsMessages.isEmpty {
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
                                    palette: palette,
                                    onToggleExpand: {
                                        withAnimation(.easeOut(duration: 0.14)) {
                                            vm.expandedSMSID = (vm.expandedSMSID == message.id) ? nil : message.id
                                        }
                                    },
                                    onCopyCode: { code in
                                        vm.copyToClipboard(
                                            code,
                                            toastMessage: "验证码 \(code) 已复制",
                                            flashID: message.id
                                        )
                                    },
                                    onCopyFull: {
                                        vm.copyToClipboard(
                                            message.content,
                                            toastMessage: "已复制来自 \(message.sender) 的短信"
                                        )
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
                MagpieTextButton(title: "管理页发短信 ↗", palette: palette, fontSize: 11) {
                    vm.onOpenDJOneHub?()
                }
            }
            .padding(.horizontal, 4)
        }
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
        MagpieCard(palette: palette) {
            // Row 1: Status bar icon mode
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("状态栏图标")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(palette.fg)
                    Text("切换经典图标或 Duo 三合一图标")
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

            // Row 2: Appearance
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("界面外观")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(palette.fg)
                    Text("跟随系统或手动指定浅色/深色")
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

            // Row 3: DJOneHub service
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("DJOneHub 本地服务")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(palette.fg)
                    Text("127.0.0.1:7575 · \(vm.hubOnline ? "运行中" : "未连接")")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(palette.muted)
                }
                Spacer(minLength: 8)
                MagpiePill(palette: palette, interactive: true) {
                    vm.onOpenLog?()
                } content: {
                    Text("查看日志")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundColor(palette.fg)
                }
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 11)

            MagpieDivider(palette: palette)

            // Row 4: Sleep/Wake Recovery
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("睡眠唤醒自动恢复")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(palette.fg)
                    Text("休眠释放 USB，唤醒自动重枚举")
                        .font(.system(size: 11.5))
                        .foregroundColor(palette.muted)
                }
                Spacer(minLength: 8)
                Text("已启用")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(palette.green)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(palette.greenSoft))
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 11)

            MagpieDivider(palette: palette)

            // Row 5: Location Permission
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
                        .fill(vm.hubOnline ? palette.green : palette.amber)
                        .frame(width: 5.5, height: 5.5)
                    Text(vm.hubOnline ? "DJOneHub :7575" : "DJOneHub 未连接")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(palette.muted)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            HStack(spacing: 2) {
                MagpieTextButton(title: "打开 DJOneHub", palette: palette) {
                    vm.onOpenDJOneHub?()
                }
                MagpieTextButton(title: "退出", palette: palette) {
                    vm.onQuit?()
                }
                .keyboardShortcut("q", modifiers: .command)
            }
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
    let palette: MagpiePalette
    let onToggleExpand: () -> Void
    let onCopyCode: (String) -> Void
    let onCopyFull: () -> Void

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(message.sender)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(palette.fg)
                    .lineLimit(1)

                Spacer(minLength: 6)

                Text(message.formattedTime)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundColor(palette.muted)
            }

            Text(message.content)
                .font(.system(size: 12))
                .foregroundColor(palette.fg2)
                .lineSpacing(2)
                .lineLimit(isExpanded ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)

            if let code = message.code {
                HStack(spacing: 8) {
                    Button {
                        onCopyCode(code)
                    } label: {
                        HStack(spacing: 5) {
                            Text("验证码 \(code)")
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
                        MagpieTextButton(title: "复制全文", palette: palette, fontSize: 11) {
                            onCopyFull()
                        }
                    } else {
                        Text("点击展开")
                            .font(.system(size: 10.5))
                            .foregroundColor(palette.faint)
                    }
                }
                .padding(.top, 3)
            } else if isExpanded {
                HStack {
                    Spacer()
                    MagpieTextButton(title: "复制全文", palette: palette, fontSize: 11) {
                        onCopyFull()
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isHovered ? palette.card2 : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture(perform: onToggleExpand)
        .onHover { isHovered = $0 }
    }
}
