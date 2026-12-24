import AppKit

enum Input: Codable {
    case ready(window: UInt32, pid: Int32)
    case press(Point, Point)
    case move(Point, movedAt: Double? = ProcessInfo.processInfo.systemUptime)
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
    // False while a script moves the window, which must ignore the real pointer.
    private var followsPointer = false
    var pointerLocation: () -> NSPoint = { NSEvent.mouseLocation }
    private var probing = false
    private var displayClock: CADisplayLink?
    weak var frameDriver: Driver?
    var tilt: TiltSource?
    private var tiltLog = 0
    // Tilt in g → solver gravity. Env-tunable.
    private static let tiltGain = ProcessInfo.processInfo.environment["JELLY_TILT_GAIN"].flatMap(Double.init) ?? 10
    private var previousTarget: Double?
    private var pendingDrag: Double?
    private var snapAnim: (start: Double, from: NSRect, to: NSRect)?
    private var preMaxFrame: NSRect?
    private var burnStart: Double?
    private var waves: MetalWaves?
    private let epoch = CACurrentMediaTime()
    private var demo: (start: Double, origin: Point, collision: Bool)?
    private var primaryTop: Double { NSScreen.screens[0].frame.maxY }
    // Where SkyLight has the window during a drag. AppKit's own move usually takes
    // 0.2 ms but sometimes blocks for many frames, so AppKit only hears about the
    // result afterwards. `frame` is out of date while this is set.
    private var held: Point?
    var topLeft: Point { held ?? Point(frame.minX, primaryTop - frame.maxY) }
    private var contentTurn = 0
    private var fingers = FingerTracker()
    private var detents = Detents()
    // Raw touches, which reach this window even while the other app is active.
    // Without them AppKit's own touches still work in the active window.
    var trackpad: Trackpad?
    private var landed = Point.zero
    func pose(dragging: Bool) -> WindowPose {
        WindowPose(origin: topLeft, dragging: dragging,
                   visible: burnStart == nil && isVisible && !isMiniaturized && !NSApp.isHidden && isOnActiveSpace,
                   size: Point(frame.width, frame.height))
    }
    private var mouse: Point {
        let p = pointerLocation()
        return Point(p.x, primaryTop - p.y)
    }
    // The pointer in flat window coordinates, undoing the warp while one is up.
    private var pointerInContent: Point { frameDriver?.source(at: mouse) ?? mouse - topLeft }

    init(peer: Bool, on display: NSScreen, emit: @escaping (Input) -> Void) {
        self.emit = emit
        let screen = display.visibleFrame
        let size = NSSize(width: Jelly.size.x, height: Jelly.size.y)
        let x = screen.midX + (peer ? 12 : -size.width - 76)
        let rect = NSRect(x: x.rounded(), y: (screen.midY - size.height / 2).rounded(),
                          width: size.width, height: size.height)
        panel = Panel(frame: NSRect(origin: .zero, size: size))
        panel.peer = peer
        super.init(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        title = peer ? "Blancmange White" : "Blancmange"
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
        panel.onTouches = { [weak self] in
            if let self, trackpad == nil { touch($0, on: $1) }
        }
        makeKeyAndOrderFront(nil)
        let clock = panel.displayLink(target: self, selector: #selector(refresh(_:)))
        clock.add(to: .main, forMode: .common)
        displayClock = clock
        matchDisplayRate()
        // Moving to another display or changing its mode can change the rate.
        for name in [NSWindow.didChangeScreenNotification, NSApplication.didChangeScreenParametersNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(matchDisplayRate), name: name,
                                                   object: name == NSWindow.didChangeScreenNotification ? self : nil)
        }
    }

    // Pin to the cadence of the display the window is on so it can't throttle
    // toward the 30 Hz floor mid-drag, which reads as stutter.
    @objc private func matchDisplayRate() {
        guard let displayClock, let screen = screen ?? NSScreen.main else { return }
        let fps = Float(screen.maximumFramesPerSecond)
        guard fps > 0, displayClock.preferredFrameRateRange.maximum != fps else { return }
        displayClock.preferredFrameRateRange = CAFrameRateRange(minimum: fps, maximum: fps, preferred: fps)
        fputs("[\(title)] display \(Int(fps)) Hz\n", stderr)
    }

    @objc private func refresh(_ clock: CADisplayLink) {
        let elapsed = clock.targetTimestamp - (previousTarget ?? clock.timestamp)
        previousTarget = clock.targetTimestamp
        flushDrag()
        advanceDemo(now: clock.targetTimestamp)
        advanceSnap(now: clock.targetTimestamp)
        if let burnStart { waves?.burnSeconds = clock.targetTimestamp - burnStart }
        updateButtonHover()
        if let tilt {
            let g = tilt.gravity
            let pull = Point(g.x * Self.tiltGain, -g.y * Self.tiltGain)
            // A burning window drifts back to flat.
            frameDriver?.gravity = burnStart == nil ? pull : .zero
            tiltLog += 1
            if tiltLog % 60 == 0 {
                fputs(String(format: "[tilt] in-plane g=(%+.3f, %+.3f) -> jelly=(%+.3f, %+.3f)\n",
                             g.x, g.y, pull.x, pull.y), stderr)
            }
        }
        if let trackpad { follow(trackpad.touching.fingers, on: trackpad.touching.size) }
        frameDriver?.refresh(now: clock.targetTimestamp, elapsed: elapsed)
        // Only now, with the last move and its mesh on their way.
        if grab == nil { settleFrame() }
        // A frame takes three refreshes to reach a 120 Hz display and the layer has
        // three drawables, so drawing on every refresh keeps running out and blocks
        // this thread. Every second one is plenty for the wave. The window itself
        // still moves and warps on every refresh. A resize needs each frame drawn.
        contentTurn += 1
        if waves != nil, clock.duration < 1.0 / 90, snapAnim == nil, contentTurn % 2 == 1 { return }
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
        case .replay, .warp: break // Routed by Blancmange White before display.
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
            } else if let button = Panel.button(at: pointerInContent) {
                switch button {
                case .close: beginBurn()
                case .minimize: miniaturize(nil)
                case .maximize: toggleMaximize()
                }
            } else {
                emit(.click(local, mouse - topLeft))
                // A tile in progress owns the frame. Let it land first.
                guard snapAnim == nil else { return }
                // Over a warped window the pointer is on content that belongs
                // elsewhere in the frame. Bring the frame to the pointer, so the
                // spot that was pressed is the spot that stays under it.
                if let content = frameDriver?.source(at: mouse) {
                    place(at: mouse - content)
                }
                followsPointer = true
                begin(at: mouse - topLeft)
            }
        case .leftMouseDragged:
            if frameDriver != nil {
                if grab != nil { pendingDrag = ProcessInfo.processInfo.systemUptime }
            } else if let grab {
                move(to: mouse - grab)
            }
        case .leftMouseUp:
            end(snap: true)
        case .pressure:
            // Press harder during a drag to push a dent into the window. Past the
            // deep click the pressure starts again from zero.
            guard let grab, let frameDriver else { return }
            let force = Double(event.pressure)
            let depth = event.stage >= 2 ? 0.25 + 0.75 * force : event.stage == 1 ? 0.25 * force : 0
            frameDriver.touch.dent = depth > 0.02 ? (grab, depth) : nil
        case .keyDown:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "q", "w": NSApp.terminate(nil)
            case "d" where !event.isARepeat: emit(.toggleDebug)
            case "f" where !event.isARepeat: panel.showMetrics.toggle()
            case "h" where grab == nil && !probing && !event.isARepeat:
                demo = nil
                probe()
            case "\u{1b}": letGo(); demo = nil; pendingDrag = nil; grab = nil; followsPointer = false; emit(.cancel)
            default: break
            }
        default: super.sendEvent(event)
        }
    }

    // Two fingers pinch, stretch and twist the window around the pointer.
    func touch(_ pad: [Int: Point], on size: Point) {
        // A finger that drags the window also lands here. Leave its dent alone.
        guard let frameDriver, grab == nil else { return }
        guard demo == nil, snapAnim == nil, burnStart == nil, !probing else { return letGo() }
        frameDriver.touch.fingers = fingers.update(pad, size: size, extent: Point(frame.width, frame.height),
                                                   pointer: pointerInContent)
        if let click = detents.update(frameDriver.touch) {
            NSHapticFeedbackManager.defaultPerformer.perform(click == .limit ? .levelChange : .alignment,
                                                             performanceTime: .now)
        }
    }

    // Raw touches come without a window. They are for this one if it is under the
    // pointer when two fingers take hold.
    func follow(_ pad: [Int: Point], on size: Point) {
        if frameDriver?.touch.fingers.isEmpty ?? true {
            // While the pointer moves, one finger is steering and the other is a
            // resting thumb.
            let at = mouse, steering = hypot(at.x - landed.x, at.y - landed.y) > 2
            guard pad.count == 2, !steering,
                  NSWindow.windowNumber(at: pointerLocation(), belowWindowWithWindowNumber: 0) == windowNumber else {
                fingers = FingerTracker()
                landed = at
                return
            }
        }
        touch(pad, on: size)
    }

    private func letGo() {
        fingers = FingerTracker()
        detents = Detents()
        frameDriver?.touch = Touch()
    }

    private func begin(at local: Point) {
        guard announce() else { return }
        letGo()
        grab = local
        emit(.press(topLeft, local))
    }

    private func probe() {
        guard announce() else { return }
        emit(.probe(topLeft))
    }

    private func flushDrag() {
        guard let grab, followsPointer else { return }
        // Sample the pointer once per display frame instead of only on frames
        // that carried a drag event. Event delivery (often ~90 Hz) does not line
        // up with a 120 Hz display, so gating on events let the window follow the
        // mouse unevenly — the jiggle felt during an active drag. NSEvent's
        // mouseLocation is always current, so reading it every frame paces the
        // motion to the display. Without an event there is no latency to time.
        let movedAt = pendingDrag
        pendingDrag = nil
        move(to: mouse - grab, movedAt: movedAt)
    }

    private func move(to origin: Point, movedAt: Double? = ProcessInfo.processInfo.systemUptime) {
        place(at: origin)
        emit(.move(topLeft, movedAt: movedAt))
    }

    private func place(at origin: Point) {
        guard let frameDriver, frameDriver.placesWindow else {
            held = nil
            setFrameTopLeftPoint(NSPoint(x: origin.x, y: primaryTop - origin.y))
            return
        }
        // Whole pixels, so the text stays sharp when the window is held still.
        held = (origin * backingScaleFactor).rounded(.toNearestOrAwayFromZero) / backingScaleFactor
        // AppKit has to know when the window reaches another display. The display
        // link and the refresh rate follow it there.
        let middle = NSPoint(x: origin.x + frame.width / 2, y: primaryTop - origin.y - frame.height / 2)
        if let screen, !screen.frame.contains(middle), NSScreen.screens.contains(where: { $0.frame.contains(middle) }) {
            setFrameTopLeftPoint(NSPoint(x: origin.x, y: primaryTop - origin.y))
        }
    }

    // Tell AppKit where the drag left the window.
    private func settleFrame() {
        guard let held else { return }
        self.held = nil
        setFrameTopLeftPoint(NSPoint(x: held.x, y: primaryTop - held.y))
    }

    private func end(snap: Bool = false) {
        guard grab != nil else { return }
        letGo()
        flushDrag()
        // AppKit keeps windows on whole points. Take that last fraction as part of
        // the drag, so the springs absorb it.
        if let last = held {
            held = last.rounded(.toNearestOrAwayFromZero)
            emit(.move(topLeft, movedAt: nil))
        }
        grab = nil
        followsPointer = false
        emit(.release)
        // Snapping tiles the window to a half/quarter of the screen. Resize the
        // frame over time from the display link, which gives the only smooth
        // per-frame window updates here (the same path the drag itself rides).
        // The released mesh follows the frame and settles on the way.
        if snap, frameDriver != nil, let tile = tileFrame() {
            let target = rect(origin: tile.origin, size: tile.size)
            fputs("[\(title)] snap tile origin(\(Int(tile.origin.x)),\(Int(tile.origin.y))) " +
                  "size(\(Int(tile.size.x))x\(Int(tile.size.y))) from \(Int(frame.width))x\(Int(frame.height))\n", stderr)
            snapAnim = (ProcessInfo.processInfo.systemUptime, rect(origin: topLeft, size: Point(frame.width, frame.height)), target)
        }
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
        held = nil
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
        // The relay and external experiments use meshes of a fixed size.
        guard frameDriver != nil, snapAnim == nil else { return }
        settleFrame()
        letGo()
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
        let local = pointerInContent
        panel.hoverButtons = local.x >= 0 && local.x < 92 && local.y >= 0 && local.y < 44
    }

    // Close with a burn (see Burn.metal). The window grows a transparent margin
    // for the flames, and the paper in the middle is drawn by the shader.
    private func beginBurn() {
        guard burnStart == nil else { return }
        end()
        settleFrame()
        letGo()
        snapAnim = nil
        // Snapshot the chrome so the controls burn with the window, then hide the
        // live panel (the burn shader composites the snapshot over the wave).
        var chrome: CGImage?
        if let rep = panel.bitmapImageRepForCachingDisplay(in: panel.bounds) {
            panel.cacheDisplay(in: panel.bounds, to: rep)
            chrome = rep.cgImage
        }
        guard let waves, let seconds = waves.ignite(paper: frame.size, chrome: chrome) else {
            NSApp.terminate(nil)
            return
        }
        burnStart = ProcessInfo.processInfo.systemUptime
        ignoresMouseEvents = true
        panel.alphaValue = 0
        hasShadow = false
        contentView?.layer?.cornerRadius = 0
        contentView?.layer?.masksToBounds = false
        let margin = BurnRenderer.margin, content = Point(frame.width, frame.height)
        setFrame(NSRect(x: frame.minX - margin.left, y: frame.minY - margin.bottom,
                        width: frame.width + margin.left + margin.right,
                        height: frame.height + margin.top + margin.bottom), display: false)
        // Draw at the new size in the same turn, so the paper never jumps. A warp
        // for that size must not reach the window before the size does. Send the
        // resize and its picture now, and the warp straight after.
        _ = waves.render(time: CACurrentMediaTime() - epoch, debug: false)
        CATransaction.flush()
        frameDriver?.embed(inset: Point(margin.left, margin.top), content: content,
                           outer: Point(frame.width, frame.height))
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { NSApp.terminate(nil) }
    }

    override func resignKey() {
        super.resignKey()
        letGo()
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
