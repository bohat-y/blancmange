import AppKit

final class Panel: NSView {
    override var isFlipped: Bool { true }
    var peer = false
    // The mesh summary takes the clock's place while the overlay is on.
    var debugMesh: MeshDebug? { didSet { needsDisplay = true; clock.isHidden = !showMetrics || debugMesh != nil } }
    let metrics = WindowMetrics()
    var showMetrics = false { didSet { needsDisplay = true; clock.isHidden = !showMetrics || debugMesh != nil } }
    var status = "Drag anywhere to pull the mesh" { didSet { if status != oldValue { needsDisplay = true } } }
    private var probing: Bool { status.hasPrefix("Probe") }
    var metalBackground = false
    private var lastTenth = -1
    private let mode = TargetMode(arguments: CommandLine.arguments)
    // Interactive owners send each move and warp together.
    private lazy var method = mode == .independent ? "Move + warp"
        : CommandLine.arguments.contains("--transaction") ? "Transaction" : "Direct"
    private let start = ProcessInfo.processInfo.systemUptime
    // The clock ticks ten times a second. In its own view it repaints a few
    // hundred pixels. Drawn by the panel it repainted the whole window, which
    // took most of a frame once the window filled a 6K display.
    private let clock = ClockView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        clock.frame = NSRect(x: frame.width - 110, y: frame.height - 27, width: 90, height: 20)
        clock.isHidden = true
        clock.autoresizingMask = [.minXMargin, .minYMargin]
        addSubview(clock)
        allowedTouchTypes = [.indirect]
    }

    // Every finger on the trackpad, in trackpad points with y running down, and
    // the size of the trackpad. Empty once the last one lifts.
    var onTouches: (([Int: Point], Point) -> Void)?
    override func touchesBegan(with event: NSEvent) { report(event) }
    override func touchesMoved(with event: NSEvent) { report(event) }
    override func touchesEnded(with event: NSEvent) { report(event) }
    override func touchesCancelled(with event: NSEvent) { onTouches?([:], .zero) }

    private func report(_ event: NSEvent) {
        var fingers: [Int: Point] = [:], size = Point.zero
        for touch in event.touches(matching: .touching, in: self) where touch.type == .indirect && !touch.isResting {
            size = Point(touch.deviceSize.width, touch.deviceSize.height)
            let at = touch.normalizedPosition
            fingers[touch.identity.hash] = Point(at.x, 1 - at.y) * size
        }
        onTouches?(fingers, size)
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
            if !clock.isHidden { clock.show(String(format: "%.1f s", now - start), ink: peer ? .black : .white) }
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
        let ink = NSColor(white: peer ? 0.05 : 0.97, alpha: 1)
        NSBezierPath(roundedRect: bounds, xRadius: 20, yRadius: 20).addClip()
        if !metalBackground {
            paper.setFill()
            bounds.fill()
            Engraving.draw(in: bounds, time: time, black: !peer, ink: ink, opacity: debugMesh == nil ? 1 : 0.22)
        }
        if let debugMesh { drawMesh(debugMesh, ink: ink, paper: paper) }
        // The picture is all there is until someone asks for numbers.
        if showMetrics || debugMesh != nil || probing { drawCaption(ink: ink, paper: paper) }
        if probing { drawTarget(ink: ink, paper: paper) }
        drawButtons(ink: ink, paper: paper)
        ink.withAlphaComponent(peer ? 0.12 : 0.22).setStroke()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 19.5, yRadius: 19.5).stroke()
        if let mesh = debugMesh, let pin = mesh.pin {
            let p = mesh.source[pin]
            // Keep the grab visible even when the press is over a label.
            for (r, color) in [(10.0, paper), (9, ink), (6.5, paper), (3, ink)] {
                color.setFill()
                NSBezierPath(ovalIn: NSRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)).fill()
            }
        }
    }

    // The click target for the hit test, in the center of any window size.
    private func drawTarget(ink: NSColor, paper: NSColor) {
        for (r, color) in [(21.0, paper), (15, ink), (13, paper), (5, ink)] {
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: bounds.midX - r, y: bounds.midY - r, width: 2 * r, height: 2 * r)).fill()
        }
        // These marks sit on the two stationary rows of the test mesh.
        for y in [1, bounds.maxY - 15] {
            paper.setFill()
            NSRect(x: bounds.midX - 3, y: y - 1, width: 6, height: 17).fill()
            ink.setFill()
            NSRect(x: bounds.midX - 1, y: y, width: 2, height: 14).fill()
        }
    }

    // Two lines along the bottom edge, whatever size a tile gives the window.
    private func drawCaption(ink: NSColor, paper: NSColor) {
        paper.setFill()
        NSRect(x: 0, y: bounds.maxY - 52, width: bounds.width, height: 52).fill()
        func label(_ text: String, _ x: CGFloat, _ y: CGFloat, weight: NSFont.Weight = .regular, faint: Bool = false, right: Bool = false) {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: weight),
                .foregroundColor: ink.withAlphaComponent(faint ? 0.6 : 1),
            ]
            let size = (text as NSString).size(withAttributes: attributes)
            (text as NSString).draw(at: NSPoint(x: right ? x - size.width : x, y: y - size.height / 2), withAttributes: attributes)
        }
        let top = bounds.maxY - 35, bottom = bounds.maxY - 17
        let role = peer ? (mode == .external ? "Target" : mode == .relay ? "Relay" : "Owner") : "Local"
        label(status, 20, top, weight: .semibold)
        // The target's lower mark needs the middle of the edge.
        if !probing || mode != .independent { label("\(role), \(method.lowercased())", bounds.width - 20, top, faint: true, right: true) }
        if let debugMesh {
            label(debugMesh.summary, 20, bottom, faint: true)
        } else if showMetrics {
            for (i, field) in metrics.fields.enumerated() { label(field, 20 + CGFloat(i) * 84, bottom, faint: true) }
        }
    }

    // Where the traffic lights usually are, in the window's own ink.
    private func drawButtons(ink: NSColor, paper: NSColor) {
        for (kind, r) in Self.buttonRects {
            ink.setFill()
            NSBezierPath(ovalIn: r).fill()
            guard hoverButtons else { continue }
            let c = NSPoint(x: r.midX, y: r.midY), d = 2.4
            let glyph = NSBezierPath()
            glyph.lineWidth = 1.4
            glyph.lineCapStyle = .round
            func stroke(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) {
                glyph.move(to: NSPoint(x: c.x + x0 * d, y: c.y + y0 * d))
                glyph.line(to: NSPoint(x: c.x + x1 * d, y: c.y + y1 * d))
            }
            switch kind {
            case .close: stroke(-1, -1, 1, 1); stroke(-1, 1, 1, -1)
            case .minimize: stroke(-1.2, 0, 1.2, 0)
            case .maximize: stroke(-1.2, 0, 1.2, 0); stroke(0, -1.2, 0, 1.2)
            }
            paper.setStroke()
            glyph.stroke()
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
}

// The picture in Cloth.metal for a Mac without a usable Metal device.
private enum Engraving {
    static let pitch = 16.0, rise = 28.0, hairline = 1.4

    private static func cloth(_ p: Point, _ t: Double) -> (height: Double, slope: Point) {
        let a = p.y * 0.011 + 0.21 * t, b = p.x * 0.009 - 0.17 * t
        let q = p + Point(sin(a), sin(b)) * 34
        var height = 0.0, slope = Point.zero
        for (wave, speed, offset, size) in [(Point(0.0125, 0.0075), -0.42, 0.0, 1.0),
                                            (Point(-0.0070, 0.0190), 0.33, 1.9, 0.52),
                                            (Point(0.0230, -0.0105), -0.55, 0.7, 0.26)] {
            let phase = q.x * wave.x + q.y * wave.y + speed * t + offset
            height += size * sin(phase)
            slope += wave * (size * cos(phase))
        }
        return (height, Point(slope.x + slope.y * 0.306 * cos(b), slope.y + slope.x * 0.374 * cos(a)))
    }

    static func draw(in bounds: NSRect, time: Double, black: Bool, ink: NSColor, opacity: Double) {
        func smoothstep(_ low: Double, _ high: Double, _ v: Double) -> Double {
            let u = min(1, max(0, (v - low) / (high - low)))
            return u * u * (3 - 2 * u)
        }
        let t = time + (black ? 0 : 11), steps = max(2, Int(bounds.width / 8)), reach = 2 * rise
        let lines = NSBezierPath()
        for n in Int(-reach / pitch)...Int((bounds.height + reach) / pitch) {
            var top: [NSPoint] = [], bottom: [NSPoint] = []
            for step in 0...steps {
                let x = Double(step) * bounds.width / Double(steps)
                // Find where this line crosses the column.
                let level = (Double(n) + 0.5) * pitch
                var y = level, slope = Point.zero
                for _ in 0..<6 {
                    let c = cloth(Point(x, y), t)
                    slope = c.slope
                    y -= (y + rise * c.height - level) / max(0.2, 1 + rise * slope.y)
                }
                let steep = 44 / (1 + 1936 * (slope.x * slope.x + slope.y * slope.y)).squareRoot()
                let lit = 0.5 + (black ? 0.5 : -0.5) * steep * (slope.x * 0.78 + slope.y * 0.63)
                let quiet = smoothstep(26, 120, hypot((x - 44) * 0.8, (y - 24) * 1.35))
                let tone = 0.82 * pow(smoothstep(0.30, 0.92, lit), 1.5) * quiet
                let half = 0.5 * max(0, tone * (pitch + hairline) - hairline) / max(0.2, 1 + rise * slope.y)
                top.append(NSPoint(x: x, y: y - half))
                bottom.append(NSPoint(x: x, y: y + half))
            }
            lines.move(to: top[0])
            for p in top.dropFirst() + bottom.reversed() { lines.line(to: p) }
            lines.close()
        }
        ink.withAlphaComponent(opacity).setFill()
        lines.fill()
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
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular),
            .foregroundColor: ink.withAlphaComponent(0.6),
        ]
        let size = label.size(withAttributes: attributes)
        label.draw(at: NSPoint(x: bounds.maxX - size.width, y: bounds.midY - size.height / 2),
                   withAttributes: attributes)
    }
}
