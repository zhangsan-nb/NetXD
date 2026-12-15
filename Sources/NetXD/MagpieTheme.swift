import AppKit
import SwiftUI

/// Exact visual palette distilled from yetone/magpie `internal/gui/assets/app.css` (`body.panel`).
struct MagpiePalette {
    let isDark: Bool

    var panelTint: Color {
        isDark ? Color(hex: 0x1B1C20).opacity(0.88) : Color(hex: 0xF2F2F5).opacity(0.88)
    }
    var card: Color {
        isDark ? Color(hex: 0x25262C) : Color(hex: 0xFFFFFF)
    }
    var card2: Color {
        isDark ? Color(hex: 0x212227) : Color(hex: 0xF8F8FA)
    }
    var line: Color {
        isDark ? Color.white.opacity(0.08) : Color.black.opacity(0.075)
    }
    var line2: Color {
        isDark ? Color.white.opacity(0.06) : Color.black.opacity(0.06)
    }
    var pill: Color {
        isDark ? Color(hex: 0x2E2F36) : Color(hex: 0xFFFFFF)
    }
    var pillHover: Color {
        isDark ? Color(hex: 0x383942) : Color(hex: 0xF4F4F7)
    }
    var pillLine: Color {
        isDark ? Color.white.opacity(0.11) : Color.black.opacity(0.12)
    }
    var pillShadow: Color {
        isDark ? Color.black.opacity(0.28) : Color.black.opacity(0.06)
    }
    var cardEdge: Color {
        isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.06)
    }
    var cardShadow: Color {
        isDark ? Color.black.opacity(0.18) : Color.black.opacity(0.04)
    }
    var segTrack: Color {
        isDark ? Color.white.opacity(0.055) : Color(hex: 0xE6E6EB)
    }
    var segThumb: Color {
        isDark ? Color.white.opacity(0.16) : Color(hex: 0xFFFFFF)
    }
    var ptabThumb: Color {
        isDark ? Color(hex: 0x2B2C33) : Color(hex: 0xFFFFFF)
    }
    var fg: Color {
        isDark ? Color(hex: 0xEDEDF1) : Color(hex: 0x1C1C21)
    }
    var fg2: Color {
        isDark ? Color(hex: 0xB9B9C1) : Color(hex: 0x4B4B53)
    }
    var muted: Color {
        isDark ? Color(hex: 0x9C9CA6) : Color(hex: 0x68686F)
    }
    var faint: Color {
        isDark ? Color(hex: 0x90909A) : Color(hex: 0x6E6E76)
    }
    var ctlFg: Color {
        isDark ? Color(hex: 0xA1A1AA) : Color(hex: 0x63636B)
    }
    var accent: Color {
        isDark ? Color(hex: 0xA5B4FC) : Color(hex: 0x4F46E5)
    }
    var accentSoft: Color {
        isDark ? Color(hex: 0x2B2C47) : Color(hex: 0xEEEDFD)
    }
    var sel: Color {
        isDark ? Color(hex: 0x33345A) : Color(hex: 0xECEBFB)
    }
    var green: Color {
        isDark ? Color(hex: 0x6FD99B) : Color(hex: 0x189A58)
    }
    var greenSoft: Color {
        isDark ? Color(hex: 0x1E3A2B) : Color(hex: 0xE4F6EC)
    }
    var amber: Color {
        isDark ? Color(hex: 0xF2B544) : Color(hex: 0xB45309)
    }
    var amberSoft: Color {
        isDark ? Color(hex: 0x3F3220) : Color(hex: 0xFBF0DF)
    }
    var red: Color {
        isDark ? Color(hex: 0xF28B82) : Color(hex: 0xD64545)
    }
    var redSoft: Color {
        isDark ? Color(hex: 0x45272A) : Color(hex: 0xFBE9E9)
    }
    var popBg: Color {
        isDark ? Color(hex: 0x26262B).opacity(0.98) : Color.white.opacity(0.98)
    }
    var popShadow: Color {
        isDark ? Color.black.opacity(0.50) : Color(hex: 0x14161E).opacity(0.16)
    }

    init(colorScheme: ColorScheme) {
        self.isDark = colorScheme == .dark
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

/// Frosted macOS popover backdrop matching Magpie's `NSVisualEffectView` + thin tint.
struct MagpieBackdrop: NSViewRepresentable {
    let appearance: PanelAppearance

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        applyAppearance(to: view)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        applyAppearance(to: nsView)
    }

    private func applyAppearance(to view: NSVisualEffectView) {
        switch appearance {
        case .system:
            view.appearance = nil
        case .light:
            view.appearance = NSAppearance(named: .aqua)
        case .dark:
            view.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// Magpie grouped list card container (`.list` in `body.panel`).
struct MagpieCard<Content: View>: View {
    let palette: MagpiePalette
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            content()
        }
        .background(palette.card)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(palette.cardEdge, lineWidth: 1)
        )
        .shadow(color: palette.cardShadow, radius: 1.5, x: 0, y: 1)
    }
}

/// Hairline 1px row separator matching `--line-2`.
struct MagpieDivider: View {
    let palette: MagpiePalette

    var body: some View {
        Rectangle()
            .fill(palette.line2)
            .frame(height: 1)
    }
}

/// Quiet 26x26 header icon button matching Magpie `.top .icon`.
struct MagpieIconButton: View {
    let systemName: String
    let tooltip: String
    let palette: MagpiePalette
    var isActive: Bool = false
    var isSpinning: Bool = false
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(isActive ? palette.accent : (isHovered ? palette.fg : palette.ctlFg))
                .rotationEffect(.degrees(isSpinning ? 360 : 0))
                .animation(
                    isSpinning ? .linear(duration: 0.65).repeatForever(autoreverses: false) : .default,
                    value: isSpinning
                )
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isActive ? palette.accentSoft : (isHovered ? palette.pillHover : Color.clear))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(tooltip)
        .onHover { isHovered = $0 }
    }
}

/// Quiet footer/inline text button matching Magpie `.text`.
struct MagpieTextButton: View {
    let title: String
    let palette: MagpiePalette
    var fontSize: CGFloat = 12
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: fontSize, weight: .regular))
                .foregroundColor(isHovered ? palette.fg : palette.ctlFg)
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isHovered ? palette.pillHover : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

/// Magpie signature pop-up / readout pill (`.field`).
struct MagpiePill<Content: View>: View {
    let palette: MagpiePalette
    var interactive: Bool = false
    var isOpen: Bool = false
    var isFlashing: Bool = false
    var height: CGFloat = 24
    var horizontalPadding: CGFloat = 8
    var action: (() -> Void)? = nil
    @ViewBuilder let content: () -> Content

    @State private var isHovered = false

    private var fillColor: Color {
        if isFlashing { return palette.greenSoft }
        if interactive && (isHovered || isOpen) { return palette.pillHover }
        return palette.pill
    }

    private var strokeColor: Color {
        if isFlashing { return palette.green }
        if isOpen { return palette.accent }
        return palette.pillLine
    }

    private var pillShape: some View {
        HStack(spacing: 4) {
            content()
        }
        .frame(height: height)
        .padding(.horizontal, horizontalPadding)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(fillColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(strokeColor, lineWidth: isOpen || isFlashing ? 1.15 : 1)
        )
        .shadow(color: palette.pillShadow, radius: 1, x: 0, y: 1)
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .animation(.easeOut(duration: 0.2), value: isFlashing)
    }

    var body: some View {
        if interactive, let action {
            Button(action: action) {
                pillShape.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
        } else {
            pillShape
        }
    }
}
