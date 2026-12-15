import AppKit

/// AppKit tints the template. Only the green charging arc needs its own color.
struct DuoIndicator {
    let network: ActiveNetwork
    let cellularStrength: Double?
    let battery: MacBattery?

    private var litDots: Int? {
        cellularStrength.map { Int((min(1, max(0, $0)) * 4).rounded(.up)) }
    }

    func description(networkName: String) -> String {
        var parts = [networkName]
        if case .wifi(nil) = network { parts.append("Wi-Fi 信号未知") }
        if let litDots {
            parts.append("蜂窝信号 \(litDots)/4 格")
        } else {
            parts.append("蜂窝信号不可用")
        }
        if let battery { parts.append(battery.description) }
        return parts.joined(separator: " · ")
    }

    func image(menuBarHeight: CGFloat) -> NSImage {
        let side = min(26, menuBarHeight)
        let icon = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let drawing = DuoDrawing(side: side, scale: max(1, abs(context.ctm.a)))
            if let battery { drawing.drawBattery(battery) }
            drawing.drawNetwork(network)
            drawing.drawDots(count: litDots ?? 0)
            return true
        }
        icon.isTemplate = true
        return icon
    }
}

final class ChargingArcView: NSView {
    private var percent = 0
    private var side: CGFloat = 0

    override var allowsVibrancy: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(on button: NSStatusBarButton, battery: MacBattery?) {
        guard let battery, battery.charging, let size = button.image?.size else {
            removeFromSuperview()
            return
        }
        if superview !== button {
            setAccessibilityElement(false)
            frame = button.bounds
            autoresizingMask = [.width, .height]
            button.addSubview(self)
        }
        side = size.width
        percent = battery.percent
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: bounds.midX - side / 2, y: bounds.midY - side / 2)
        let drawing = DuoDrawing(side: side, scale: max(1, abs(context.ctm.a)))
        drawing.drawChargingArc(percent: percent, color: .systemGreen)
    }
}

// Draw in final menu bar points. Snap key edges to the backing pixels while
// retaining antialiasing along curves.
private struct DuoDrawing {
    let side: CGFloat
    let scale: CGFloat
    private var center: NSPoint { NSPoint(x: side / 2, y: side / 2) }
    private var radius: CGFloat { side / 2 - 2 }
    private let muted = NSColor.black.withAlphaComponent(0.36)

    private func aligned(_ value: CGFloat) -> CGFloat {
        (value * scale).rounded() / scale
    }

    func drawBattery(_ battery: MacBattery) {
        // Clockwise from 8 to 4 o'clock. Reserve the lower third for signal dots.
        let fraction = CGFloat(battery.percent) / 100
        if battery.charging {
            drawChargingArc(percent: 100, color: muted)
            drawSymbol("bolt.fill", size: aligned(side * 0.25), y: aligned(side * 0.84))
        } else {
            strokeArc(start: 210, length: 240, color: muted)
            strokeArc(start: 210, length: 240 * fraction, color: .black)
        }
    }

    func drawChargingArc(percent: Int, color: NSColor) {
        // Leave 44 degrees around the bolt, keeping both halves proportional.
        let charge = 196 * CGFloat(percent) / 100
        strokeArc(start: 210, length: min(charge, 98), color: color)
        strokeArc(start: 68, length: charge - 98, color: color)
    }

    private func strokeArc(start: CGFloat, length: CGFloat, color: NSColor) {
        guard length > 0 else { return }
        let path = NSBezierPath()
        path.appendArc(withCenter: center, radius: radius, startAngle: start,
                       endAngle: start - length, clockwise: true)
        path.lineWidth = 2
        path.lineCapStyle = .round
        color.setStroke()
        path.stroke()
    }

    func drawDots(count: Int) {
        let diameter = aligned(side * 0.095)
        // Mirror pixel-aligned pairs so rounding never pushes adjacent dots together.
        let inner = aligned(radius * 0.17 - diameter / 2)
        let outer = max(aligned(radius / 2 - diameter / 2), inner + diameter + 1 / scale)
        for index in 0..<4 {
            let outside = index == 0 || index == 3
            let offset = outside ? outer : inner
            let x = index < 2 ? center.x - offset - diameter : center.x + offset
            let y = center.y - sqrt(radius * radius - pow(offset + diameter / 2, 2))
            (index < count ? NSColor.black : muted).setFill()
            let rect = NSRect(x: x, y: aligned(y - diameter / 2), width: diameter, height: diameter)
            NSBezierPath(ovalIn: rect).fill()
        }
    }

    func drawNetwork(_ network: ActiveNetwork) {
        switch network {
        case .wifi(let strength):
            drawWiFi(strength: strength ?? 0)
        case .offline:
            drawSymbol("wifi.slash", size: aligned(side * 0.41), y: center.y)
        case .cellular:
            let label = NSAttributedString(string: "LTE", attributes: [
                .font: NSFont.systemFont(ofSize: aligned(side * 0.34), weight: .bold),
                .foregroundColor: NSColor.black
            ])
            let size = label.size()
            label.draw(at: NSPoint(x: aligned(center.x - size.width / 2),
                                   y: aligned(center.y - size.height / 2)))
        }
    }

    private func drawWiFi(strength: Double) {
        // Use the ring's axis directly, without the system glyph's uneven margins.
        let halfHeight = aligned(side * 0.19)
        let origin = NSPoint(x: center.x, y: center.y - halfHeight)
        let dotRadius = aligned(side * 0.055)
        let levels = Int(ceil(strength * 3))
        (levels > 0 ? NSColor.black : muted).setFill()
        NSBezierPath(ovalIn: NSRect(x: origin.x - dotRadius, y: origin.y,
                                   width: 2 * dotRadius, height: 2 * dotRadius)).fill()
        for band in 1...2 {
            let arc = NSBezierPath()
            let bandRadius = band == 1 ? halfHeight + dotRadius - 1 : 2 * halfHeight - 1
            arc.appendArc(withCenter: origin, radius: bandRadius,
                          startAngle: 46, endAngle: 134)
            arc.lineCapStyle = .round
            arc.lineWidth = 2
            (levels > band ? NSColor.black : muted).setStroke()
            arc.stroke()
        }
    }

    private func drawSymbol(_ name: String, size: CGFloat, y: CGFloat) {
        let style = NSImage.SymbolConfiguration(pointSize: size, weight: .bold)
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(style)
        else { return }
        let origin = NSPoint(x: aligned(center.x - symbol.size.width / 2),
                             y: aligned(y - symbol.size.height / 2))
        symbol.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1)
    }
}
