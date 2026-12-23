import AppKit

final class Panel: NSView {
    override var isFlipped: Bool { true }
    var peer = false
    // The mesh summary takes the clock's place while the overlay is on.
    var debugMesh: MeshDebug? { didSet { needsDisplay = true; clock.isHidden = debugMesh != nil } }
    let metrics = WindowMetrics()
    var showMetrics = false { didSet { needsDisplay = true } }
    var status = "Drag anywhere to pull the mesh" { didSet { if status != oldValue { needsDisplay = true } } }
    var metalBackground = false
    private var lastTenth = -1
    private let mode = TargetMode(arguments: CommandLine.arguments)
    // Interactive owners send each move and warp together.
    private lazy var method = mode == .independent ? "MOVE + WARP"
        : CommandLine.arguments.contains("--transaction") ? "TRANSACTION" : "DIRECT"
    private let start = ProcessInfo.processInfo.systemUptime
    // The clock ticks ten times a second. In its own view it repaints a few
    // hundred pixels. Drawn by the panel it repainted the whole window, which
    // took most of a frame once the window filled a 6K display.
    private let clock = ClockView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        clock.frame = NSRect(x: frame.width - 110, y: frame.height - 35, width: 90, height: 20)
        clock.autoresizingMask = [.minXMargin, .minYMargin]
        addSubview(clock)
    }

    required init?(coder: NSCoder) { nil }

    enum WindowButton { case close, minimize, maximize }
    // Traffic-light buttons, top-left in the flipped (y-down) panel space.
    // 12 pt dots, 20 pt centre-to-centre, like macOS.
    static let buttonRects: [(WindowButton, NSRect)] = [
        (.close, NSRect(x: 18, y: 18, width: 12, height: 12)),
        (.minimize, NSRect(x: 38, y: 18, width: 12, height: 12)),
        (.maximize, NSRect(x: 58, y: 18, width: 12, height: 12)),
    ]
    // Glyphs on the traffic lights appear only while the pointer is over them,
    // as in macOS.
    var hoverButtons = false { didSet { if hoverButtons != oldValue { needsDisplay = true } } }
    // Which button a window-local (top-left, y-down) point hits, if any.
    static func button(at p: Point) -> WindowButton? {
        for (kind, r) in buttonRects where r.insetBy(dx: -4, dy: -4).contains(NSPoint(x: p.x, y: p.y)) {
            return kind
        }
        return nil
    }

    func recordFrame(now: Double) {
        let tenth = Int((now - start) * 10)
        if tenth != lastTenth {
            lastTenth = tenth
            clock.show(String(format: "%.1f s", now - start), ink: peer ? .black : .white)
        }
        if let sample = metrics.draw(now: now) {
            if showMetrics { needsDisplay = true }
            guard sample.meshHz > 0 else { return }
            let name = peer ? "target" : "local"
            fputs("[\(name)] \(metrics.fields.joined(separator: "  |  "))  (\(sample.moves) moves)\n", stderr)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let now = ProcessInfo.processInfo.systemUptime
        if metalBackground {
            NSColor.clear.setFill()
            dirtyRect.fill(using: .copy)
        } else {
            recordFrame(now: now)
        }
        drawPanel(time: now - start)
    }

    func drawPanel(time: Double) {
        let paper = NSColor(white: peer ? 0.975 : 0.045, alpha: 1)
        let ink = peer ? NSColor.black : NSColor.white
        let muted = ink.withAlphaComponent(0.65)
        let hairline = ink.withAlphaComponent(0.16)
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                 xRadius: 20, yRadius: 20)
        shape.addClip()
        if !metalBackground {
            paper.setFill()
            shape.fill()
        }

        // Measure the actual text so the method and clock keep their right margin.
        func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ font: NSFont,
                   _ color: NSColor, align: CGFloat = 0) {
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let size = (text as NSString).size(withAttributes: attributes)
            let p = NSPoint(x: x - align * size.width, y: y - size.height / 2)
            if debugMesh != nil {
                paper.withAlphaComponent(0.94).setFill()
                let area = NSRect(origin: p, size: size).insetBy(dx: -3, dy: -1)
                NSBezierPath(roundedRect: area, xRadius: 3, yRadius: 3).fill()
            }
            (text as NSString).draw(at: p, withAttributes: attributes)
        }

        if !metalBackground { drawWaves(time: time, ink: ink) }
        if let debugMesh { drawMesh(debugMesh, ink: ink, paper: paper) }

        drawButtons()
        label(peer ? "Jelly Target" : "Jelly Lab", 86, 25, .systemFont(ofSize: 16, weight: .semibold), ink)
        let mono = NSFont.monospacedSystemFont(ofSize: 11, weight: .medium)
        let role = peer ? (mode == .external ? "TARGET" : mode == .relay ? "RELAY" : "OWNER") : "LOCAL"
        label(role + "  /  " + method, bounds.width - 20, 25, mono, muted, align: 1)

        if showMetrics {
            let strip = NSRect(x: 16, y: 41, width: bounds.width - 32, height: 23)
            let background = NSBezierPath(roundedRect: strip, xRadius: 6, yRadius: 6)
            paper.setFill()
            background.fill()
            ink.withAlphaComponent(0.055).setFill()
            background.fill()
            let n = max(1, metrics.fields.count)
            let colW = strip.width / CGFloat(n)
            for (i, field) in metrics.fields.enumerated() {
                if i > 0 {
                    hairline.setFill()
                    NSRect(x: strip.minX + colW * CGFloat(i), y: 47, width: 0.75, height: 11).fill()
                }
                label(field, strip.minX + colW * (CGFloat(i) + 0.5), strip.midY, mono, ink, align: 0.5)
            }
        }

        // Centre the probe ring in whatever size the window currently is.
        if debugMesh == nil || status.hasPrefix("Probe") {
            let ring = NSBezierPath(ovalIn: NSRect(x: bounds.midX - 15, y: bounds.midY - 15, width: 30, height: 30))
            paper.setFill()
            ring.fill()
            paper.setStroke()
            ring.lineWidth = 7
            ring.stroke()
            ink.setStroke()
            ring.lineWidth = 1.75
            ring.stroke()
            ink.setFill()
            NSBezierPath(ovalIn: NSRect(x: bounds.midX - 5, y: bounds.midY - 5, width: 10, height: 10)).fill()
        }
        if status.hasPrefix("Probe") {
            // These marks sit on the two stationary rows of the test mesh.
            NSRect(x: bounds.midX - 1, y: 1, width: 2, height: 14).fill()
            NSRect(x: bounds.midX - 1, y: bounds.maxY - 15, width: 2, height: 14).fill()
        }

        // Anchor the status line and key hints to the bottom edge so they stay in
        // the footer when a snap tile resizes the window.
        let baseY = bounds.maxY
        hairline.setFill()
        NSRect(x: 20, y: baseY - 72, width: bounds.width - 40, height: 0.75).fill()
        label(status, 20, baseY - 52, .systemFont(ofSize: 13, weight: .medium), ink)
        let keys = debugMesh == nil
            ? [(20.0, "H", "Hit test"), (108, "Esc", "Reset"), (195, "Q", "Quit"), (265, "F", "Stats")]
            : [(20.0, "D", "Hide mesh")]
        for (x, key, action) in keys {
            let width = key == "Esc" ? 30.0 : 19.0
            let cap = NSRect(x: x, y: baseY - 34, width: width, height: 18)
            ink.withAlphaComponent(0.085).setFill()
            NSBezierPath(roundedRect: cap, xRadius: 4, yRadius: 4).fill()
            label(key, cap.midX, cap.midY, mono, ink, align: 0.5)
            label(action, cap.maxX + 6, cap.midY, .systemFont(ofSize: 12), muted)
        }
        if let debugMesh {
            label(debugMesh.summary, bounds.width - 20, baseY - 25, mono, muted, align: 1)
        }
        ink.withAlphaComponent(0.24).setStroke()
        shape.stroke()
        if let mesh = debugMesh, let pin = mesh.pin {
            let p = mesh.source[pin]
            // Keep the grab visible even when the press is over a label.
            for (r, color) in [(10.0, paper), (9, ink), (6.5, paper), (3, ink)] {
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)).fill()
            }
        }
    }

    // macOS-style traffic lights: red close / amber minimize / green maximize,
    // with a soft rim and glyphs revealed on hover.
    private func drawButtons() {
        let fills: [(WindowButton, NSColor)] = [
            (.close, NSColor(srgbRed: 1.0, green: 0.373, blue: 0.337, alpha: 1)),
            (.minimize, NSColor(srgbRed: 1.0, green: 0.741, blue: 0.180, alpha: 1)),
            (.maximize, NSColor(srgbRed: 0.153, green: 0.788, blue: 0.247, alpha: 1)),
        ]
        let glyphColor = NSColor.black.withAlphaComponent(0.52)
        for (kind, r) in Self.buttonRects {
            let color = fills.first { $0.0 == kind }!.1
            color.setFill()
            NSBezierPath(ovalIn: r).fill()
            // Subtle darker rim for definition on any background.
            (color.blended(withFraction: 0.35, of: .black) ?? color).withAlphaComponent(0.55).setStroke()
            let rim = NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5))
            rim.lineWidth = 0.75
            rim.stroke()
            guard hoverButtons else { continue }
            let c = NSPoint(x: r.midX, y: r.midY)
            let d = 2.4
            switch kind {
            case .close:
                let x = NSBezierPath()
                x.lineWidth = 1.25; x.lineCapStyle = .round
                x.move(to: NSPoint(x: c.x - d, y: c.y - d)); x.line(to: NSPoint(x: c.x + d, y: c.y + d))
                x.move(to: NSPoint(x: c.x - d, y: c.y + d)); x.line(to: NSPoint(x: c.x + d, y: c.y - d))
                glyphColor.setStroke(); x.stroke()
            case .minimize:
                let m = NSBezierPath()
                m.lineWidth = 1.25; m.lineCapStyle = .round
                m.move(to: NSPoint(x: c.x - d - 0.4, y: c.y)); m.line(to: NSPoint(x: c.x + d + 0.4, y: c.y))
                glyphColor.setStroke(); m.stroke()
            case .maximize:
                // Two filled triangles meeting at the centre (the fullscreen glyph).
                let t = NSBezierPath()
                t.move(to: NSPoint(x: c.x - d, y: c.y - d + 0.6)); t.line(to: NSPoint(x: c.x - d, y: c.y + d)); t.line(to: NSPoint(x: c.x + d - 0.6, y: c.y + d)); t.close()
                t.move(to: NSPoint(x: c.x + d, y: c.y + d - 0.6)); t.line(to: NSPoint(x: c.x + d, y: c.y - d)); t.line(to: NSPoint(x: c.x - d + 0.6, y: c.y - d)); t.close()
                glyphColor.setFill(); t.fill()
            }
        }
    }

    private func drawMesh(_ mesh: MeshDebug, ink: NSColor, paper: NSColor) {
        // Nudge perimeter markers inside the rounded clip. Keep the actual
        // grab at its exact position, even for an edge press.
        let points = mesh.source.enumerated().map { i, p in
            if i == mesh.pin { return NSPoint(x: p.x, y: p.y) }
            return NSPoint(x: min(bounds.width - 9, max(9, p.x)),
                           y: min(bounds.height - 9, max(9, p.y)))
        }
        let lines = NSBezierPath()
        for (a, b) in Jelly.links {
            lines.move(to: points[a])
            lines.line(to: points[b])
        }
        ink.withAlphaComponent(0.5).setStroke()
        lines.lineWidth = 0.9
        lines.stroke()

        for (i, p) in points.enumerated() where mesh.pin != i {
            func circle(_ r: Double) -> NSBezierPath {
                NSBezierPath(ovalIn: NSRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
            }
            if mesh.displacement[i] > 1 {
                ink.withAlphaComponent(0.16).setFill()
                circle(5 + min(12, mesh.displacement[i] / 5)).fill()
            }
            paper.setFill()
            circle(4).fill()
            ink.setFill()
            circle(3).fill()
        }
    }

    private func drawWaves(time: Double, ink: NSColor) {
        // Vary the spacing and opacity across the ribbon to give its folds depth.
        let top = 103 + (bounds.height - 300) / 2
        for line in 0...34 {
            let f = Double(line) / 34
            let path = NSBezierPath()
            for step in 0...110 {
                let x = Double(step) * bounds.width / 110
                let phase = x * 0.014 + f * 3.6
                let wave = 33 * sin(phase - 1.65 * time) + 12 * sin(phase * 1.9 + time)
                let p = NSPoint(x: x, y: top + 73 * f + wave)
                if step == 0 { path.move(to: p) } else { path.line(to: p) }
            }
            let fade = debugMesh == nil ? 1.0 : 0.22
            ink.withAlphaComponent(fade * (0.16 + 0.76 * (1 - f))).setStroke()
            path.lineWidth = 1.1
            path.stroke()
        }
    }
}

final class ClockView: NSView {
    override var isFlipped: Bool { true }
    private var text = ""
    private var ink = NSColor.white

    func show(_ value: String, ink: NSColor) {
        guard value != text else { return }
        text = value
        self.ink = ink
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let label = text as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: ink.withAlphaComponent(0.65),
        ]
        let size = label.size(withAttributes: attributes)
        label.draw(at: NSPoint(x: bounds.maxX - size.width, y: bounds.midY - size.height / 2),
                   withAttributes: attributes)
    }
}
