import Foundation

// Where a point of the flat window is drawn, from the mesh the app submits.
private func shown(_ mesh: [Vertex], _ p: Point) -> Point {
    let n = mesh.count == 25 ? 5 : WarpGrid.side
    func cell(_ at: (Int) -> Float, _ v: Double) -> (Int, Double) {
        var i = 0
        while i < n - 2 && v > Double(at(i + 1)) { i += 1 }
        return (i, (v - Double(at(i))) / Double(at(i + 1) - at(i)))
    }
    let (x, u) = cell({ mesh[$0].x }, p.x), (y, v) = cell({ mesh[$0 * n].y }, p.y)
    func at(_ i: Int) -> Point { Point(Double(mesh[i].z), Double(mesh[i].w)) }
    let i = y * n + x
    let top = at(i) + (at(i + 1) - at(i)) * u, bottom = at(i + n) + (at(i + n + 1) - at(i + n)) * u
    return top + (bottom - top) * v
}

private func distance(_ a: Point, _ b: Point) -> Double { hypot(a.x - b.x, a.y - b.y) }

func testRegrab() {
    // Flick, let go, then catch the window mid-wobble at another spot.
    for spot in [Point(200, 150), Point(35, 20), Point(430, 280), Point(4, 150)] {
        var model = Jelly(origin: .zero, grab: Point(60, 30))
        var o = Point.zero
        for _ in 0..<20 { o += Point(12, 3); model.step(to: o) }
        model.release()
        for _ in 0..<6 { model.step(to: o) }
        let before = WarpGrid.refine(model.vertices)
        let wobble = (0..<25).map { i in
            distance(Point(Double(model.vertices[i].z), Double(model.vertices[i].w)), o + model.rest[i])
        }.max()!
        precondition(wobble > 20)

        let pointer = shown(before, spot)
        let content = model.source(at: pointer)
        precondition(distance(content, spot) < 0.1)
        let next = pointer - content
        model.regrab(at: content, origin: next)
        let after = WarpGrid.refine(model.vertices)
        var jump = 0.0
        for x in stride(from: 0.0, through: 440, by: 20) {
            for y in stride(from: 0.0, through: 300, by: 20) {
                jump = max(jump, distance(shown(before, Point(x, y)), shown(after, Point(x, y))))
            }
        }
        // The grid is split again at the new press, so allow a little
        // resampling error. It stays near one ordinary frame of motion.
        precondition(jump < 0.2 * wobble, "regrab at \(spot) moved the window by \(jump) of \(wobble) pt")
        // Held still, the sheet comes to rest flat around the pointer.
        for _ in 0..<240 {
            model.step(to: next)
            let pin = model.vertices[model.pin!]
            precondition(distance(Point(Double(pin.z), Double(pin.w)), pointer) < 0.1)
        }
        for v in model.vertices { precondition(distance(Point(Double(v.z - v.x), Double(v.w - v.y)), next) < 0.5) }
    }
    print("PASS: catching a wobbling window keeps its shape and the spot under the pointer")

    // Turn back during a 3000 pt/s drag. The far corner has to coast on, not
    // jump back along with the frame.
    var model = Jelly(origin: .zero, grab: Point(10, 10))
    var o = Point.zero
    for _ in 0..<60 { o.x += 25; model.step(to: o) }
    for _ in 0..<4 {
        let before = Double(model.vertices[24].z)
        o.x -= 25
        model.step(to: o)
        precondition(Double(model.vertices[24].z) > before)
    }
    print("PASS: far edge trails through a change of direction")

    // The window's owner sends its position with every mesh, and a press on a
    // moving sheet neither clears the warp nor skips a frame.
    let fake = Fake()
    let owner = Driver("owner", fake, automated: false, pid: getpid()) { _ in }
    fake.listed = false
    owner.handle(.ready(window: 10, pid: getpid()))
    owner.handle(.press(.zero, Point(60, 30)))
    for i in 1...20 {
        owner.handle(.move(Point(Double(i) * 12, 0)))
        owner.refresh(elapsed: Jelly.dt)
        precondition(fake.placed.last == Point(Double(i) * 12, 0))
    }
    owner.handle(.release)
    for _ in 0..<6 { owner.refresh(elapsed: Jelly.dt) }
    precondition(!owner.placesWindow)
    fake.canPlace = true
    precondition(owner.placesWindow)
    let pointer = Point(400, 200), content = owner.source(at: pointer)!
    let count = fake.applied
    owner.handle(.press(pointer - content, content))
    precondition(fake.cleared == 0 && fake.applied == count + 1 && fake.placed.last == pointer - content)
    for _ in 0..<240 { owner.refresh(elapsed: Jelly.dt) }
    let rest = fake.applied
    for _ in 0..<60 { owner.refresh(elapsed: Jelly.dt) }
    precondition(fake.applied == rest && fake.warped)
    owner.reset()
    precondition(!owner.placesWindow)
    print("PASS: owned windows place every mesh, catch without clearing and go quiet at rest")
}

func testFastDrags() {
    // Hard shakes from every kind of grab. The native grid must never drop to
    // 5 × 5, which WindowServer draws with torn cells.
    for grab in [Point(220, 25), Point(12, 8), Point(4, 150), Point(220, 150), Point(437, 296)] {
        for speed in [2000.0, 4000, 7000] {
            var model = Jelly(origin: .zero, grab: grab), o = Point.zero
            for i in 0..<240 {
                let t = Double(i) * Jelly.dt
                o += Point(cos(t * 12.6), 0.35 * sin(t * 8.8)) * (speed * Jelly.dt)
                model.step(to: o)
                precondition(WarpGrid.refine(model.vertices).count == WarpGrid.side * WarpGrid.side)
            }
        }
    }
    print("PASS: fast shakes keep the full native grid")
}

func testResizeAndTilt() {
    // Tile a window whose sheet is alive because the laptop is tilted.
    let fake = Fake()
    fake.listed = false
    let owner = Driver("tilt", fake, automated: false, pid: getpid()) { _ in }
    var place = Point(100, 80), size = Jelly.size
    owner.currentOrigin = { place }
    owner.currentExtent = { size }
    owner.handle(.ready(window: 10, pid: getpid()))
    owner.refresh(elapsed: Jelly.dt)
    precondition(fake.applied == 0)
    owner.gravity = Point(3, 0)
    for _ in 0..<30 { owner.refresh(elapsed: Jelly.dt) }
    for i in 1...24 {
        let t = Double(i) / 24
        place = Point(100, 80) * (1 - t)
        size = Jelly.size + (Point(900, 1125) - Jelly.size) * t
        owner.refresh(elapsed: Jelly.dt)
        let last = fake.lastPayload.last!
        precondition(last.x == Float(size.x) && last.y == Float(size.y) && fake.placed.last == place)
    }
    for _ in 0..<600 { owner.refresh(elapsed: Jelly.dt) }
    let mesh = fake.lastPayload
    // The whole body slumps right: least at the corners, most in the middle.
    func slump(_ x: Double, _ y: Double) -> Point {
        let p = Point(size.x * x, size.y * y)
        return shown(mesh, p) - p
    }
    let middle = slump(0.5, 0.5)
    precondition(middle.x > 40 && abs(middle.y) < 0.5)
    for (x, y) in [(0.0, 0.0), (1, 0), (0, 1), (1, 1)] {
        let corner = slump(x, y).x
        precondition(corner > 0.15 * middle.x && corner < 0.6 * middle.x, "corner slumped \(corner) of \(middle.x)")
        precondition(corner < slump(0.5, y).x && corner < slump(x, 0.5).x)
    }
    // No single point is pulled: around the middle the slump is nearly even.
    for (x, y) in [(0.4, 0.5), (0.6, 0.5), (0.5, 0.4), (0.5, 0.6)] {
        precondition(slump(x, y).x > 0.9 * middle.x, "tilt pulls one point")
    }
    precondition(WarpGrid.validated(mesh, fallback: []).count == WarpGrid.side * WarpGrid.side)
    owner.gravity = .zero
    for _ in 0..<600 { owner.refresh(elapsed: Jelly.dt) }
    precondition(!fake.warped)
    print("PASS: tilt slumps the whole body, follows a tile and clears when level")

    for tilt in [Point(0.5, 0), Point(10, 0), Point(-7, 7), Point(0, 40)] {
        var model = Jelly(origin: .zero)
        for _ in 0..<600 {
            model.step(to: .zero, gravity: tilt)
            precondition(WarpGrid.refine(model.vertices).count == WarpGrid.side * WarpGrid.side)
        }
    }
    print("PASS: any tilt stays inside what the smooth grid can show")

    // Closing adds a transparent margin for the flames. The content must not
    // move on screen when it does, even in the middle of a tilt or a wobble.
    let closing = Driver("close", fake, automated: false, pid: getpid()) { _ in }
    var corner = Point(100, 80), area = Jelly.size
    closing.currentOrigin = { corner }
    closing.currentExtent = { area }
    closing.handle(.ready(window: 10, pid: getpid()))
    closing.gravity = Point(2, 3)
    for _ in 0..<40 { closing.refresh(elapsed: Jelly.dt) }
    let open = fake.lastPayload, inset = Point(70, 190)
    corner = corner - inset
    area = area + Point(140, 230)
    closing.embed(inset: inset, content: Jelly.size, outer: area)
    let grown = fake.lastPayload
    precondition(fake.placed.last == corner && grown.last!.x == Float(area.x) && grown.last!.y == Float(area.y))
    var shift = 0.0, bend = 0.0
    for x in stride(from: 0.0, through: 440, by: 20) {
        for y in stride(from: 0.0, through: 300, by: 20) {
            let p = Point(x, y), was = shown(open, p)
            shift = max(shift, distance(was, shown(grown, p + inset)))
            bend = max(bend, distance(was, p + Point(100, 80)))
        }
    }
    precondition(WarpGrid.validated(grown, fallback: []).count == WarpGrid.side * WarpGrid.side)
    precondition(bend > 30 && shift < 1.5, "closing moved the content by \(shift) of \(bend) pt")
    closing.gravity = .zero
    for _ in 0..<600 { closing.refresh(elapsed: Jelly.dt) }
    precondition(!fake.warped)
    print(String(format: "PASS: the burn margin leaves the content where it is, within %.1f pt", shift))

    // A default window beside and on top of a tiled one.
    let tiled = WindowPose(origin: .zero, dragging: false, size: Point(900, 1125))
    let beside = WindowPose(origin: Point(850, 400), dragging: true)
    let a = Contact(tiled, beside)!, b = Contact(beside, tiled)!
    let seamA = 900 + a.offset(at: Point(900, 550)).x, seamB = 850 + b.offset(at: Point(0, 150)).x
    precondition(abs(seamA - 875) < 0.01 && abs(seamB - 875) < 0.01)
    precondition(a.offset(at: Point(0, 550)) == .zero)
    precondition(Contact(tiled, WindowPose(origin: Point(950, 400), dragging: true)) == nil)
    precondition(Contact(tiled, WindowPose(origin: Point(230, 400), dragging: true)) == nil)
    let wire = try! JSONDecoder().decode(WindowPose.self, from: JSONEncoder().encode(tiled))
    precondition(wire == tiled)
    print("PASS: windows of different sizes meet at one seam and stack freely")
}

func testGravityFilter() {
    typealias Axes = SIMD3<Double>
    let dt = 1.0 / 200
    // Laptop rolls about its y axis. `flip` models a gyro with the wrong sign.
    func run(seconds: Double, roll: (Double) -> Double, shove: (Double) -> Double = { _ in 0 },
             gyro: Bool = true, flip: Double = 1, each: (GravityFilter, Double) -> Void) -> GravityFilter {
        var filter = GravityFilter()
        for i in 0..<Int(seconds / dt) {
            let t = Double(i) * dt, angle = roll(t), rate = (roll(t + dt) - angle) / dt
            if gyro { filter.rotate(Axes(0, rate * flip, 0), dt: dt) }
            filter.correct(Axes(sin(angle) + shove(t), 0, -cos(angle)), dt: dt)
            each(filter, sin(roll(t + dt)))
        }
        return filter
    }
    let sway: (Double) -> Double = { 0.4 * sin($0 * 3) }

    var worst = 0.0
    var end = run(seconds: 6, roll: sway) { worst = max(worst, abs($0.gravity!.x - $1)) }
    precondition(end.gyroTrusted && worst < 0.02)

    // A sideways shove with no rotation is not a tilt.
    let shove: (Double) -> Double = { $0 > 1 && $0 < 1.25 ? 0.6 : 0 }
    var fused = 0.0, plain = 0.0
    _ = run(seconds: 2, roll: { _ in 0 }, shove: shove) { f, _ in fused = max(fused, abs(f.gravity!.x)) }
    _ = run(seconds: 2, roll: { _ in 0 }, shove: shove, gyro: false) { f, _ in plain = max(plain, abs(f.gravity!.x)) }
    precondition(fused < 0.12 && plain > fused)

    // A gyro that contradicts the accelerometer is dropped, not averaged in.
    var late = 0.0
    end = run(seconds: 12, roll: sway, flip: -1) { f, x in if !f.gyroTrusted { late = max(late, abs(f.gravity!.x - x)) } }
    precondition(!end.gyroTrusted && abs(end.gravity!.x - sin(sway(12))) < 0.12)
    print(String(format: "PASS: gravity follows a tilt within %.3f g, a 0.6 g shove leaks %.2f g with the gyro and %.2f without",
                 worst, fused, plain))
}
