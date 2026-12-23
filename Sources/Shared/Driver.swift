import AppKit

enum TargetMode: String {
    case independent, relay, external

    init(arguments: [String]) {
        if arguments.contains("--external") || arguments.contains("--investigate") {
            self = .external
        } else if arguments.contains("--relay") || arguments.contains("--probe") {
            self = .relay
        } else {
            self = .independent
        }
    }
}

enum EdgeResponse: String {
    case shifted, unchanged, inconclusive

    init(_ hits: [Bool]) {
        switch hits {
        case [false, true, true]: self = .shifted
        case [true, true, false]: self = .unchanged
        default: self = .inconclusive
        }
    }
}

final class Driver {
    static func startClock(_ drivers: [Driver]) -> Timer {
        let clock = Timer(timeInterval: Jelly.dt, repeats: true) { _ in
            for driver in drivers { driver.tick() }
        }
        RunLoop.main.add(clock, forMode: .common)
        return clock
    }

    // Occluded views can stop receiving display callbacks. Keep release and
    // peer cleanup alive, without running a second animation clock in view.
    func startWatchdog() -> Timer {
        let clock = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            let now = ProcessInfo.processInfo.systemUptime
            guard let self, now - self.lastRefresh > 0.05 else { return }
            self.tick(now: now)
        }
        RunLoop.main.add(clock, forMode: .common)
        return clock
    }

    let name: String
    let sky: WindowBackend
    private let sendFeedback: (Feedback) -> Void
    private var debug: Bool
    let automated: Bool
    var expectedPID: Int32
    private var id: UInt32?
    private var mesh: Jelly?
    private var goal = Point.zero
    var metrics: WindowMetrics?
    var pair: WindowPair?
    private var passive = false
    private var touching = false
    private var pendingMove: Double?
    private var time = 0.0
    private var lastRefresh = 0.0
    private var probe: Jelly?
    private var generation = 0
    private var dirty = false
    private var baseline = false
    private var controllerEdges = EdgeResponse.inconclusive
    private var ownerEdges = EdgeResponse.inconclusive
    private var ownerOrigin: Point?
    private var ownerApplied = false
    private let inspectRights: Bool
    private let ownerControl: Bool
    private let cooperative: Bool
    private let extent: Point
    // The live window frame, when it can change without a drag (a snap tile
    // moves and resizes the window). A released mesh follows it.
    var currentExtent: (() -> Point)?
    var currentOrigin: (() -> Point)?
    private var liveExtent: Point { margin?.content ?? currentExtent?() ?? extent }
    private var liveOrigin: Point? { currentOrigin.map { $0() + (margin?.inset ?? .zero) } }
    // A transparent border around the content. The mesh stays on the content.
    private var margin: (inset: Point, content: Point, outer: Point)?
    // Tilt, in mesh space. While it is not zero a resting window keeps a mesh so
    // its content can pour downhill between drags.
    var gravity = Point.zero
    // Trackpad fingers and hard presses on this window.
    var touch = Touch()
    // Something keeps bending the window even when nobody drags it.
    private var restless: Bool { gravity != .zero || !touch.isEmpty }
    private var submittedMesh: [Vertex] = []
    // Only the owner may move a window, so only it can move and warp together.
    private var ownsWindow: Bool { expectedPID == getpid() }
    // True while each submitted mesh also moves the window, so nothing else has to.
    var placesWindow: Bool { ownsWindow && sky.canPlace && id != nil && mesh != nil && probe == nil }
    private var motionSubmitted = false
    private(set) var comparisonComplete = false
    var comparison: String {
        guard comparisonComplete else { return "Same-window comparison incomplete" }
        return "Same window: controller=\(controllerEdges.rawValue) owner=\(ownerEdges.rawValue) restored=true"
    }
    private var releaseChecked = false
    private(set) var passed = false

    // The point of the flat window under a screen position. Nil unless a warp
    // is up, when the two can be far apart.
    func source(at screen: Point) -> Point? {
        guard dirty, probe == nil, let mesh else { return nil }
        let p = mesh.source(at: screen)
        return Point(min(mesh.extent.x, max(0, p.x)), min(mesh.extent.y, max(0, p.y)))
    }

    init(_ name: String, _ sky: WindowBackend, automated: Bool, pid: Int32,
         debug: Bool = false, inspectRights: Bool = false, ownerControl: Bool = false,
         cooperative: Bool = false, extent: Point = Jelly.size, feedback: @escaping (Feedback) -> Void) {
        self.extent = extent
        self.name = name
        self.sky = sky
        self.automated = automated
        self.expectedPID = pid
        self.debug = debug
        self.inspectRights = inspectRights
        self.ownerControl = ownerControl
        self.cooperative = cooperative
        self.sendFeedback = feedback
    }

    private func update(_ text: String) { sendFeedback(.status(text)) }

    private func showMesh(_ vertices: [Vertex]? = nil) {
        guard debug else { return }
        if let model = mesh ?? probe {
            let points = vertices ?? (probe == nil ? model.vertices : model.testVertices)
            sendFeedback(.debug(MeshDebug(points, origin: model.origin, pin: model.pin)))
        } else {
            sendFeedback(.debug(.idle))
        }
    }

    private func report(_ s: String) {
        // stdout can carry the child process's window positions.
        fputs("[\(name)] \(s)\n", stderr)
    }

    func handle(_ action: Input) {
        if case let .ready(number, pid) = action {
            // The sender is either our own DemoWindow or the bundled child
            // on its private stdout pipe. Quartz may not list a newly ordered
            // window yet. Check it again on each drag and calibration.
            let owner = sky.owner(number)
            let detail = "window=\(number) expected=\(expectedPID) sender=\(pid) quartz=\(owner.map(String.init) ?? "unlisted")"
            guard number > 0, pid > 0, pid == expectedPID, owner == nil || owner == pid else {
                disconnected()
                report("Refusing warp: \(detail)")
                update("Window ID mismatch. Check Terminal")
                return
            }
            if id != number {
                if id != nil { disconnected() }
                update("Ready. Drag anywhere or press H")
                showMesh()
            }
            id = number
            report(detail)
            return
        }
        guard let id else { return }
        switch action {
        case .ready: break
        case let .presented(window, frames, peak, status):
            guard cooperative, window == id else { return }
            report("owner frames=\(frames) peak=\(String(format: "%.1f", peak)) pt status=\(status)")
            guard status == 0 else {
                reset()
                passed = false
                update("Owner warp failed. SkyLight \(status)")
                return
            }
            if frames > 1 && peak > 0.1 { motionSubmitted = true }
        case let .ownerResult(window, applying, status, rights):
            guard ownerControl, window == id, let origin = ownerOrigin else { return }
            report("owner \(applying ? "apply" : "clear") status=\(status) \(rights)")
            guard status == 0 else {
                ownerOrigin = nil
                update("Owner test failed. Check Terminal")
                return
            }
            if applying && !ownerApplied {
                ownerApplied = true
                later(0.25) { driver in
                    guard driver.ownerOrigin != nil else { return }
                    driver.ownerEdges = EdgeResponse(driver.hits(origin))
                    driver.report("owner edges=\(driver.ownerEdges.rawValue)")
                    driver.update("Probe. Owner edges: \(driver.ownerEdges.rawValue)")
                }
            } else if !applying && ownerApplied {
                ownerOrigin = nil
                later(0.15) { driver in
                    let restored = EdgeResponse(driver.hits(origin)) == .unchanged
                    driver.comparisonComplete = restored && driver.ownerEdges != .inconclusive
                    driver.report("after owner clear normal=\(restored)")
                    driver.update(restored ? "Owner test. Hit area normal" : "Owner restoration unconfirmed")
                }
            }
        case .toggleDebug:
            debug.toggle()
            if debug { showMesh() } else { sendFeedback(.debug(nil)) }
        case let .press(origin, grab):
            // Catch a sheet that is still wobbling instead of flattening it.
            if var model = mesh, dirty, probe == nil, ownsWindow, model.extent == liveExtent {
                generation += 1
                pendingMove = nil
                passive = false
                model.regrab(at: grab, origin: origin)
                mesh = model
                // The window may have moved to meet the pointer. Send that move
                // with its mesh now rather than leaving a frame between them.
                guard submit(model.vertices, id, origin: origin) else { return }
            } else {
                guard reset() else { return }
                mesh = Jelly(origin: origin, grab: grab, extent: liveExtent)
            }
            motionSubmitted = false
            releaseChecked = false
            passed = false
            goal = origin
            time = ProcessInfo.processInfo.systemUptime
            update("Dragging. 5 × 5 mesh")
            showMesh()
            report("press at \(grab.x), \(grab.y)")
        case let .move(origin, movedAt):
            goal = origin
            pendingMove = movedAt
        case .release:
            guard var model = mesh else { return }
            // Consume the final pointer delta even on a very short drag.
            if model.origin != goal { model.step(to: goal) }
            model.release()
            mesh = model
            update("Settling…")
            showMesh()
        case .cancel:
            if reset() { update("Reset. Drag anywhere to pull the mesh") }
        case let .probe(origin):
            guard reset() else { return }
            controllerEdges = .inconclusive
            ownerEdges = .inconclusive
            comparisonComplete = false
            passed = false
            let model = Jelly(origin: origin, extent: liveExtent)
            probe = model
            if inspectRights { report("controller window=\(id) \(sky.rights(id))") }
            baseline = hits(origin) == [true, true, false]
            report("baseline normal=\(baseline)")
            guard submit(model.testVertices, id, origin: origin) else { return }
            update("Probe sent. Look for a 64 pt shift right")
            later(0.25) { driver in
                let h = driver.hits(origin)
                driver.controllerEdges = EdgeResponse(h)
                driver.report("\(driver.cooperative ? "owner" : "controller") edges=\(driver.controllerEdges.rawValue)")
                let result = driver.controllerEdges == .shifted ? "Edges shifted" : "Edge shift unconfirmed"
                let hint = driver.automated ? "Watch the ring" : "Click the ring"
                driver.update("Probe. \(result). \(hint)")
            }
            later(automated ? 2 : 12) { $0.finishProbe(click: nil) }
        case let .click(local, global):
            let d = local - liveExtent / 2
            let screen = global - liveExtent / 2
            report("click relative to original center: local=\(d) screen=\(screen)")
            guard probe != nil else { return }
            let distance = min(hypot(screen.x, screen.y), hypot(screen.x - Jelly.testShift, screen.y))
            if distance > 18 {
                report("Click outside both ring positions. Keeping probe active.")
                update("Probe. Click inside the ring or press Esc")
                return
            }
            let result = String(format: "Click Δ local %.0f, %.0f, screen %.0f, %.0f",
                                d.x, d.y, screen.x, screen.y)
            finishProbe(click: result)
        }
    }

    func refresh(now: Double = ProcessInfo.processInfo.systemUptime, elapsed: Double) {
        // Integrate to the display's predicted frame time so the physics and
        // the Metal content advance on one timebase.
        lastRefresh = now
        tick(now: now, displayInterval: elapsed)
    }

    func tick(now: Double = ProcessInfo.processInfo.systemUptime, displayInterval: Double? = nil) {
        guard let id else { return }
        let frame = pair?.sample(dragging: mesh?.pin != nil, enabled: probe == nil)
        let contact = frame?.contact
        if let frame, contact != nil, mesh == nil {
            generation += 1
            passive = true
            mesh = Jelly(origin: frame.origin, extent: liveExtent)
            time = now - Jelly.dt
        }
        if passive, let frame { goal = frame.origin }
        if restless, mesh == nil, probe == nil, let o = liveOrigin {
            generation += 1
            passive = true
            mesh = Jelly(origin: o, extent: liveExtent)
            goal = o
            time = now - Jelly.dt
        }
        guard var model = mesh else { return }
        // Nobody holds the window, so only a tile or a restore can move it.
        if model.pin == nil, let o = liveOrigin {
            goal = o
            model.carry(to: o, extent: liveExtent)
        }
        if touching != (contact != nil) {
            touching = contact != nil
            let motion = model.pin == nil ? "Settling…" : "Dragging. 5 × 5 mesh"
            update(touching ? "Contact. Compressing" : motion)
        }
        let steps: Int
        let stepScale: Double
        if let displayInterval {
            // Integrate the complete display interval, including fractional
            // ticks on variable-refresh displays. Submit exactly once.
            let span = min(8, max(0.25, displayInterval / Jelly.dt))
            steps = max(1, Int(span.rounded()))
            stepScale = span / Double(steps)
            time = now
        } else {
            steps = min(8, Int((now - time) / Jelly.dt))
            guard steps > 0 else { return }
            stepScale = 1
            time = max(time + Jelly.dt * Double(steps), now - Jelly.dt)
        }
        let start = model.origin
        for n in 1...steps {
            model.step(to: start + (goal - start) * (Double(n) / Double(steps)),
                       contact: contact, gravity: gravity, touch: touch, stepScale: stepScale)
        }
        mesh = model
        if model.settled && contact == nil && !restless {
            let origin = goal
            let wasPassive = passive
            guard reset() else { return }
            if wasPassive {
                update("Ready. Drag anywhere or press H")
                return
            }
            update("Released. Checking hit area…")
            later(0.15) { driver in
                driver.releaseChecked = driver.hits(origin) == [true, true, false]
                driver.report("release normal=\(driver.releaseChecked)")
                driver.update(driver.releaseChecked ? "Released. Hit area normal" : "Release hit area unconfirmed")
            }
        } else {
            let vertices = model.vertices
            // A held or tilted window comes to rest while its warp stays up.
            // Leave WindowServer alone until something moves again.
            if pendingMove == nil, !cooperative, dirty, !isVisibleChange(vertices) { return }
            _ = submit(vertices, id, origin: model.origin)
        }
    }

    private func isVisibleChange(_ vertices: [Vertex]) -> Bool {
        guard vertices.count == submittedMesh.count else { return true }
        return vertices.indices.contains { i in
            let change: Vertex = vertices[i] - submittedMesh[i]
            return max(change.max(), -change.min()) > 0.05
        }
    }

    private func submit(_ vertices: [Vertex], _ id: UInt32, origin: Point) -> Bool {
        // Consume only the newest move used by this mesh. Spring-only ticks
        // and calibration frames must not inflate move-to-submit latency.
        let movedAt = pendingMove
        pendingMove = nil
        if cooperative {
            if !dirty { report("streaming 5 × 5 mesh to window owner") }
            dirty = true
            sendFeedback(.warp(OwnerFrame(vertices, origin: origin, movedAt: movedAt)))
            showMesh(vertices)
            return true
        }
        var grid = (ownsWindow || pair != nil) && probe == nil ? WarpGrid.refine(vertices) : vertices
        if let margin { grid = WarpGrid.pad(grid, inset: margin.inset, outer: margin.outer) }
        let placing = ownsWindow && probe == nil
        let code = placing ? sky.place(grid, on: id, at: origin - (margin?.inset ?? .zero)) : sky.apply(grid, to: id)
        submittedMesh = vertices
        if code == 0 { metrics?.submitted(vertices: grid.count, movedAt: movedAt) }
        if !dirty || code != 0 { report("\(placing ? "Move + warp" : sky.method) submission status=\(code)") }
        dirty = true
        guard code == 0 else {
            reset()
            update("Warp failed. SkyLight \(code)")
            return false
        }
        showMesh(vertices)
        return true
    }

    // Call this right after the window grows by a transparent margin. A warp that
    // is up is sent again to match, so the content stays where it is.
    func embed(inset: Point, content: Point, outer: Point) {
        guard margin == nil, probe == nil else { return }
        margin = (inset, content, outer)
        if dirty, let id, let model = mesh { _ = submit(model.vertices, id, origin: model.origin) }
    }

    @discardableResult
    func reset() -> Bool {
        generation += 1
        pendingMove = nil
        passive = false
        touching = false
        let active = mesh != nil || probe != nil
        mesh = nil
        probe = nil
        ownerOrigin = nil
        ownerApplied = false
        if active && id != nil { showMesh() }
        guard dirty, let id else { return true }
        if cooperative {
            dirty = false
            sendFeedback(.warp(nil))
            return true
        }
        let code = sky.clear(id)
        report("clear=\(code)")
        dirty = code != 0
        if dirty { update("Clear failed. SkyLight \(code)") }
        return !dirty
    }

    func disconnected() {
        // The helper's window is gone or its ID no longer matches.
        id = nil
        dirty = false
        passed = false
        comparisonComplete = false
        releaseChecked = false
        reset()
    }

    private func later(_ seconds: Double, _ action: @escaping (Driver) -> Void) {
        let token = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.generation == token else { return }
            action(self)
        }
    }

    // Sample the area the left edge vacates, the interior and the area the
    // right edge enters. Querying the frontmost window doesn't inject input.
    private func hits(_ origin: Point) -> [Bool] {
        let half = Jelly.testShift / 2, size = liveExtent
        let values = [half, size.x / 2, size.x + half].map { x in
            sky.hit(id ?? 0, at: origin + Point(x, size.y / 2))
        }
        report("hit left/center/right: \(values)")
        return values
    }

    private func finishProbe(click: String?) {
        guard let probe else { return }
        let origin = probe.origin
        guard reset() else { return }
        update("Checking restoration…")
        later(0.15) { driver in
            let restored = driver.hits(origin) == [true, true, false]
            let followed = driver.controllerEdges == .shifted
            driver.passed = driver.baseline && followed && restored && driver.releaseChecked
                && (!driver.cooperative || driver.motionSubmitted)
            driver.report("after clear normal=\(restored)")
            let result = followed ? "Edges followed warp" : "Edge shift unconfirmed"
            driver.update(restored ? click ?? "\(result). Normal after clear" : "Restoration unconfirmed")
            guard driver.ownerControl, driver.baseline, restored, driver.releaseChecked,
                  driver.controllerEdges != .inconclusive else { return }
            driver.later(0.6) { driver in
                guard EdgeResponse(driver.hits(origin)) == .unchanged else { return }
                driver.ownerOrigin = origin
                driver.update("Probe. Owner applying the same 64 pt shift")
                driver.sendFeedback(.replay(origin: origin))
            }
        }
    }
}
