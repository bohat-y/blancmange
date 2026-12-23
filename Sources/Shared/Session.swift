import AppKit

enum Input: Codable {
    case ready(window: UInt32, pid: Int32)
    case press(Point, Point)
    case move(Point, movedAt: Double = ProcessInfo.processInfo.systemUptime)
    case release
    case probe(Point)
    case click(Point, Point)
    case cancel
    case toggleDebug
    case ownerResult(window: UInt32, applying: Bool, status: Int32, rights: String)
    case presented(window: UInt32, frames: Int, peak: Float, status: Int32)
}

enum Feedback: Codable {
    case status(String)
    case debug(MeshDebug?)
    case replay(origin: Point)
    case warp(OwnerFrame?)
}

// Only the bundled apps use these pipes. A warp contains window-relative
// geometry, never a destination window ID.
func send<T: Encodable>(_ value: T, to file: FileHandle) {
    guard var data = try? JSONEncoder().encode(value) else { return }
    data.append(10)
    try? file.write(contentsOf: data)
}

func listen<T: Decodable>(_ file: FileHandle, receive: @escaping (T) -> Void,
                          closed: @escaping () -> Void) {
    DispatchQueue.global().async {
        var buffer = Data()
        while true {
            // Read whatever is available. Waiting for a full block delays
            // small drag events indefinitely on a live pipe.
            let chunk = file.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let end = buffer.firstIndex(of: 10) {
                if let event = try? JSONDecoder().decode(T.self, from: buffer[..<end]) {
                    DispatchQueue.main.async { receive(event) }
                }
                buffer.removeSubrange(...end)
            }
        }
        DispatchQueue.main.async { closed() }
    }
}

func requireDisplay() {
    guard CGMainDisplayID() != 0, CGDisplayPixelsWide(CGMainDisplayID()) > 0 else {
        fputs("No GUI display. Run in Terminal in a logged-in macOS desktop session.\n", stderr)
        exit(2)
    }
    signal(SIGPIPE, SIG_IGN)
}

final class DemoWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    let emit: (Input) -> Void
    let panel: Panel
    private var grab: Point?
    private var probing = false
    private var displayClock: CADisplayLink?
    weak var frameDriver: Driver?
    var tilt: TiltSource?
    private var tiltLog = 0
    // Accelerometer → solver gravity strength (points/step² per g). Env-tunable.
    private static let tiltGain = ProcessInfo.processInfo.environment["JELLY_TILT_GAIN"].flatMap(Double.init) ?? 10
    private var previousTarget: Double?
    private var pendingDrag: Double?
    private var snapAnim: (start: Double, from: NSRect, to: NSRect)?
    private var preMaxFrame: NSRect?
    private var burnStart: Double?
    private let burnDuration = 1.25
    private var waves: MetalWaves?
    private let epoch = CACurrentMediaTime()
    private var demo: (start: Double, origin: Point, collision: Bool)?
    private var primaryTop: Double { NSScreen.screens[0].frame.maxY }
    var topLeft: Point { Point(frame.minX, primaryTop - frame.maxY) }
    func pose(dragging: Bool) -> WindowPose {
        WindowPose(origin: topLeft, dragging: dragging,
                   visible: isVisible && !isMiniaturized && !NSApp.isHidden && isOnActiveSpace)
    }
    private var mouse: Point {
        let p = NSEvent.mouseLocation
        return Point(p.x, primaryTop - p.y)
    }

    init(peer: Bool, emit: @escaping (Input) -> Void) {
        self.emit = emit
        let screen = NSScreen.screens[0].visibleFrame
        let size = NSSize(width: Jelly.size.x, height: Jelly.size.y)
        let x = screen.midX + (peer ? 12 : -size.width - 76)
        let rect = NSRect(x: x.rounded(), y: (screen.midY - size.height / 2).rounded(),
                          width: size.width, height: size.height)
        panel = Panel(frame: NSRect(origin: .zero, size: size))
        panel.peer = peer
        super.init(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        title = peer ? "Jelly Target" : "Jelly Lab"
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        if !CommandLine.arguments.contains("--cpu"), let renderer = MetalWaves(frame: panel.bounds, peer: peer) {
            waves = renderer
            let stack = NSView(frame: panel.bounds)
            stack.wantsLayer = true
            stack.layer?.cornerRadius = 20
            stack.layer?.masksToBounds = true
            stack.autoresizingMask = [.width, .height]
            panel.metalBackground = true
            panel.wantsLayer = true
            // Follow the window when a snap tile resizes it.
            renderer.view.autoresizingMask = [.width, .height]
            panel.autoresizingMask = [.width, .height]
            stack.addSubview(renderer.view)
            stack.addSubview(panel)
            contentView = stack
        } else {
            contentView = panel
        }
        fputs("[\(title)] renderer=\(waves == nil ? "AppKit" : "Metal")\n", stderr)
        makeKeyAndOrderFront(nil)
        let clock = panel.displayLink(target: self, selector: #selector(refresh(_:)))
        // Pin to the display's native cadence so it can't throttle toward the
        // 30 Hz floor mid-drag, which reads as stutter.
        let fps = Float(NSScreen.screens[0].maximumFramesPerSecond)
        clock.preferredFrameRateRange = CAFrameRateRange(minimum: fps, maximum: fps, preferred: fps)
        clock.add(to: .main, forMode: .common)
        displayClock = clock
    }

    @objc private func refresh(_ clock: CADisplayLink) {
        let elapsed = clock.targetTimestamp - (previousTarget ?? clock.timestamp)
        previousTarget = clock.targetTimestamp
        flushDrag()
        advanceDemo(now: clock.targetTimestamp)
        advanceSnap(now: clock.targetTimestamp)
        advanceBurn(now: clock.targetTimestamp)
        updateButtonHover()
        if let tilt {
            let g = tilt.gravity
            Jelly.gravity = Point(g.x * Self.tiltGain, -g.y * Self.tiltGain)
            tiltLog += 1
            if tiltLog % 60 == 0 {
                fputs(String(format: "[tilt] in-plane g=(%+.3f, %+.3f) -> jelly=(%+.3f, %+.3f)\n",
                             g.x, g.y, Jelly.gravity.x, Jelly.gravity.y), stderr)
            }
        }
        frameDriver?.refresh(now: clock.targetTimestamp, elapsed: elapsed)
        // Drop the shadow while a warp is live; the compositor recomputes the
        // window shape and its shadow on every mesh submission otherwise.
        let wantsShadow = !(frameDriver?.warping ?? false) && burnStart == nil
        if hasShadow != wantsShadow { hasShadow = wantsShadow }
        if let waves {
            if waves.render(time: clock.targetTimestamp - epoch, debug: panel.debugMesh != nil) {
                panel.recordFrame(now: ProcessInfo.processInfo.systemUptime)
            }
        } else {
            panel.needsDisplay = true
        }
    }

    func stopDrawing() {
        displayClock?.invalidate()
        displayClock = nil
    }

    // Both owners announce their own live NSWindow. The companion's only
    // route to the controller is the pipe created for this specific child.
    @discardableResult
    func announce() -> Bool {
        guard let number = UInt32(exactly: windowNumber), number != 0 else {
            display(.status("Waiting for an AppKit window number…"))
            return false
        }
        emit(.ready(window: number, pid: getpid()))
        return true
    }

    func display(_ message: Feedback) {
        switch message {
        case .status(let text):
            panel.status = text
            probing = text.hasPrefix("Probe")
        case .debug(let frame):
            panel.debugMesh = frame
        case .replay, .warp: break // Routed by Jelly Target before display.
        }
    }

    override func sendEvent(_ event: NSEvent) {
        if CommandLine.arguments.contains("--investigate"),
           [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type) { return }
        switch event.type {
        case .leftMouseDown:
            if demo != nil { demo = nil; end() }
            makeKeyAndOrderFront(nil)
            let local = Point(event.locationInWindow.x, frame.height - event.locationInWindow.y)
            if probing {
                emit(.click(local, mouse - topLeft))
            } else if let button = Panel.button(at: local) {
                switch button {
                case .close: beginBurn()
                case .minimize: miniaturize(nil)
                case .maximize: toggleMaximize()
                }
            } else {
                let position = mouse - topLeft
                emit(.click(local, position))
                begin(at: position)
            }
        case .leftMouseDragged:
            if frameDriver != nil {
                if grab != nil { pendingDrag = ProcessInfo.processInfo.systemUptime }
            } else if let grab {
                move(to: mouse - grab)
            }
        case .leftMouseUp:
            end(snap: true)
        case .keyDown:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "q", "w": NSApp.terminate(nil)
            case "d" where !event.isARepeat: emit(.toggleDebug)
            case "f" where !event.isARepeat: panel.showMetrics.toggle()
            case "h" where grab == nil && !probing && !event.isARepeat:
                demo = nil
                probe()
            case "\u{1b}": demo = nil; pendingDrag = nil; grab = nil; emit(.cancel)
            default: break
            }
        default: super.sendEvent(event)
        }
    }

    private func begin(at local: Point) {
        guard announce() else { return }
        grab = local
        emit(.press(topLeft, local))
    }

    private func probe() {
        guard announce() else { return }
        emit(.probe(topLeft))
    }

    private func flushDrag() {
        guard let grab else { return }
        // Sample the pointer once per display frame instead of only on frames
        // that carried a drag event. Event delivery (often ~90 Hz) does not line
        // up with a 120 Hz display, so gating on events let the window follow the
        // mouse unevenly — the jiggle felt during an active drag. NSEvent's
        // mouseLocation is always current, so reading it every frame paces the
        // motion to the display.
        let movedAt = pendingDrag ?? ProcessInfo.processInfo.systemUptime
        pendingDrag = nil
        move(to: mouse - grab, movedAt: movedAt)
    }

    private func move(to origin: Point, movedAt: Double = ProcessInfo.processInfo.systemUptime) {
        setFrameTopLeftPoint(NSPoint(x: origin.x, y: primaryTop - origin.y))
        emit(.move(topLeft, movedAt: movedAt))
    }

    private func end(snap: Bool = false) {
        guard grab != nil else { return }
        flushDrag()
        grab = nil
        // Snapping tiles the window to a half/quarter of the screen. Clear the
        // drag warp (its mesh is sized to the old frame) and resize the frame
        // over time from the display link, which gives the only smooth per-frame
        // window updates here (the same path the drag itself rides).
        if snap, frameDriver != nil, let tile = tileFrame() {
            emit(.cancel)
            let target = rect(origin: tile.origin, size: tile.size)
            fputs("[\(title)] snap tile origin(\(Int(tile.origin.x)),\(Int(tile.origin.y))) " +
                  "size(\(Int(tile.size.x))x\(Int(tile.size.y))) from \(Int(frame.width))x\(Int(frame.height))\n", stderr)
            snapAnim = (ProcessInfo.processInfo.systemUptime, frame, target)
            return
        }
        emit(.release)
    }

    // Resize the frame into the tile over SnapMotion.duration with an ease-out,
    // one setFrame per display frame so the window and its Metal content flow in.
    private func advanceSnap(now: Double) {
        guard let anim = snapAnim else { return }
        let t = min(1, (now - anim.start) / SnapMotion.duration)
        let e = 1 - pow(1 - t, 3)   // ease-out cubic
        let r = NSRect(x: anim.from.minX + (anim.to.minX - anim.from.minX) * e,
                       y: anim.from.minY + (anim.to.minY - anim.from.minY) * e,
                       width: anim.from.width + (anim.to.width - anim.from.width) * e,
                       height: anim.from.height + (anim.to.height - anim.from.height) * e)
        setFrame(r, display: false)
        if t >= 1 { snapAnim = nil }
    }

    // AppKit frame (bottom-left origin) for a tile given in the top-left space.
    private func rect(origin: Point, size: Point) -> NSRect {
        NSRect(x: origin.x, y: primaryTop - (origin.y + size.y), width: size.x, height: size.y)
    }

    private func tileFrame() -> (origin: Point, size: Point)? {
        let visible = (screen ?? NSScreen.screens[0]).visibleFrame
        let bounds = SnapMotion.Bounds(left: visible.minX, right: visible.maxX,
                                       top: primaryTop - visible.maxY,
                                       bottom: primaryTop - visible.minY)
        return SnapMotion.tile(pointer: mouse, in: bounds)
    }

    // Maximize fills the screen's visible frame; a second press restores the
    // previous frame. Reuses the snap resize animation.
    private func toggleMaximize() {
        emit(.cancel)
        let now = ProcessInfo.processInfo.systemUptime
        if let prev = preMaxFrame {
            preMaxFrame = nil
            snapAnim = (now, frame, prev)
        } else {
            preMaxFrame = frame
            snapAnim = (now, frame, (screen ?? NSScreen.screens[0]).visibleFrame)
        }
    }

    // Reveal the traffic-light glyphs while the pointer is over the cluster.
    private func updateButtonHover() {
        let local = mouse - topLeft
        panel.hoverButtons = local.x >= 0 && local.x < 92 && local.y >= 0 && local.y < 44
    }

    // Close with a burn: the Metal view switches to a fractal-noise dissolve
    // shader that eats the window from the bottom up in irregular bites, with a
    // charred contour and fire along the ragged front (see Ribbon.metal). The
    // chrome is hidden so only the burning paper shows.
    private func beginBurn() {
        emit(.cancel)
        grab = nil
        snapAnim = nil
        guard let waves else { NSApp.terminate(nil); return }
        // Snapshot the chrome so the controls burn with the window, then hide the
        // live panel (the burn shader composites the snapshot over the wave).
        if let rep = panel.bitmapImageRepForCachingDisplay(in: panel.bounds) {
            panel.cacheDisplay(in: panel.bounds, to: rep)
            if let cg = rep.cgImage { waves.setChrome(cg) }
        }
        panel.alphaValue = 0
        hasShadow = false
        waves.burnProgress = 0
        waves.burning = true
        burnStart = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.asyncAfter(deadline: .now() + burnDuration + 0.2) { NSApp.terminate(nil) }
    }

    // Drive the shader's burn progress each frame; the scheduled call closes it.
    private func advanceBurn(now: Double) {
        guard let start = burnStart else { return }
        let p = min(1, (now - start) / burnDuration)
        waves?.burnProgress = Float(p)
        if p >= 1 { burnStart = nil }
    }

    override func resignKey() {
        super.resignKey()
        if demo == nil { end() }
    }

    // Let both owners move once, then leave the windows ready for manual drags.
    func runDemo(collision: Bool = false) {
        demo = (CACurrentMediaTime() + 0.9, topLeft, collision)
    }

    private func advanceDemo(now: Double) {
        guard let demo, now >= demo.start else { return }
        if grab == nil { begin(at: DemoMotion.grab) }
        guard grab != nil else { self.demo = nil; return }
        let progress = min(1, (now - demo.start) / (demo.collision ? 3.2 : 2.4))
        let offset = demo.collision ? DemoMotion.collision(progress) : DemoMotion.offset(progress, peer: panel.peer)
        move(to: demo.origin + offset)
        if progress == 1 { self.demo = nil; end() }
    }

    // Exercise the same move/release path in both owners without posting
    // synthetic clicks, moving the user's mouse, or monitoring other apps.
    func runProbe() {
        let start = topLeft
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            self.begin(at: Point(180, 34))
        }
        for i in 1...36 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4 + Double(i) / 60) {
                let t = Double(i) * .pi / 18
                self.move(to: start + Point(32 * sin(t), 48 * sin(2 * t)))
                if i == 36 { self.end() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { self.probe() }
    }
}
