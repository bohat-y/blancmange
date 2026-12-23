import Foundation

private func checkGrid(_ grid: [Vertex], control: [Vertex]) {
    let n = WarpGrid.side
    precondition(grid.count == n * n)
    for (i, p) in control.enumerated() {
        let x = (i % Jelly.side) * WarpGrid.subdivisions
        let y = (i / Jelly.side) * WarpGrid.subdivisions
        precondition(grid[y * n + x] == p)
    }
    for i in 0..<(n*(n-1)) where i % n != n-1 {
        let cell = [grid[i], grid[i+1], grid[i+n+1], grid[i+n]]
        for j in 0..<4 {
            let a = cell[(j+1)%4] - cell[j], b = cell[(j+3)%4] - cell[j]
            precondition(a.z * b.w > a.w * b.z)
        }
    }
}

func testContacts() throws {
    let a = WindowPose(origin: Point(-420, -180), dragging: true)
    var b = WindowPose(origin: a.origin + Point(360, 0), dragging: false)
    let squeeze = Contact(a,b)!
    precondition(squeeze.offset(at: Point(440,150)) == Point(-40,0))
    precondition(Contact(b,a)!.offset(at: Point(0,150)) == Point(40,0))
    precondition(squeeze.offset(at: Point(440,0)).y < 0 && squeeze.offset(at: Point(0,0)) == .zero)
    let above = WindowPose(origin: a.origin - Point(0,230), dragging: false)
    precondition(Contact(a, above)!.offset(at: Point(220,0)).y == 35)
    precondition(Contact(above, a)!.offset(at: Point(220,300)).y == -35)
    precondition(Contact(a,a) == nil && Contact(b,above) == nil)
    b.visible = false
    precondition(Contact(a,b) == nil)
    b.visible = true
    b = WindowPose(origin: a.origin + Point(440,0), dragging: false)
    precondition(Contact(a,b) == nil)
    print("PASS: opposing horizontal and vertical pressure, bulge, inactive and hidden windows")

    for grab in [Point(220,90), Point(5, 270), Point(440,300), Point(301.5, 99.25)] {
        var model = Jelly(origin: a.origin, grab: grab)
        let pin = model.pin!
        for i in 0...192 {
            let position = a.origin + DemoMotion.collision(Double(i)/192)
            let one = WindowPose(origin: position, dragging: true)
            let two = WindowPose(origin: a.origin + Point(528,0), dragging: false)
            model.step(to: position, contact: Contact(one,two))
            let grid = model.vertices
            precondition(grid[pin].z == Float(position.x + grab.x) && grid[pin].w == Float(position.y + grab.y))
            checkGrid(WarpGrid.refine(grid), control: grid)
        }
        model.release()
        for _ in 0..<180 { model.step(to: a.origin) }
        precondition(model.settled)
    }
    print("PASS: collision path, pinned vertices, convex 17x17 cells and spring recovery")

    let outgoing = Pipe(), incoming = Pipe()
    let left = Fake(), right = Fake()
    let leftDriver = Driver("left", left, automated: false, pid: 42) { _ in }
    let rightDriver = Driver("right", right, automated: false, pid: 42) { _ in }
    let p = Point(0,0), q = Point(360,0)
    leftDriver.pair = WindowPair(input: incoming.fileHandleForReading, output: outgoing.fileHandleForWriting,
                                pose: { WindowPose(origin: p, dragging: $0) }, closed: {})
    rightDriver.pair = WindowPair(input: outgoing.fileHandleForReading, output: incoming.fileHandleForWriting,
                                 pose: { WindowPose(origin: q, dragging: $0) }, closed: {})
    for d in [leftDriver, rightDriver] { d.handle(.ready(window: 10, pid: 42)) }
    leftDriver.handle(.press(p, Point(220,150)))
    var now = ProcessInfo.processInfo.systemUptime
    func ticks(_ count: Int) {
        for _ in 0..<count {
            now += Jelly.dt
            leftDriver.tick(now: now)
            rightDriver.tick(now: now)
        }
    }
    ticks(1)
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    ticks(60)
    precondition(left.lastPayload.count == 289 && right.lastPayload.count == 289)
    for row in 0..<WarpGrid.side {
        let edge = row * WarpGrid.side
        precondition(abs(left.lastPayload[edge + WarpGrid.side - 1].z - 400) < 0.1)
        precondition(abs(right.lastPayload[edge].z - 400) < 0.1)
    }
    leftDriver.handle(.release)
    ticks(1)
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    ticks(150)
    precondition(left.cleared == 1 && right.cleared == 1 && !left.warped && !right.warped)
    leftDriver.handle(.press(p, Point(100,40)))
    ticks(1)
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    ticks(30)
    precondition(right.warped)
    try outgoing.fileHandleForWriting.close()
    leftDriver.pair = nil
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    ticks(150)
    precondition(!right.warped)
    leftDriver.reset()
    try incoming.fileHandleForWriting.close()
    print("PASS: two local drivers exchange poses, meet at the seam, clear after release and peer loss")
}

func testMotion() {
    // Match positions on both sides of the old direction switch.
    let stationary = WindowPose(origin: .zero, dragging: false)
    let before = WindowPose(origin: Point(360, 219.99), dragging: true)
    let after = WindowPose(origin: Point(360, 220.01), dragging: true)
    for p in Jelly(origin: .zero).rest {
        let d = Contact(stationary, before)!.offset(at: p) - Contact(stationary, after)!.offset(at: p)
        precondition(hypot(d.x, d.y) < 0.1)
    }
    print("PASS: corner pressure changes continuously across the contact diagonal")

    var model = Jelly(origin: .zero, grab: Point(220,1))
    let pin = model.pin!
    var previous = model.vertices
    var speeds = Array(repeating: Point.zero, count: previous.count)
    var peak = 0.0
    for i in 1...288 {
        let goal = DemoMotion.offset(Double(i) / 288, peer: false)
        model.step(to: goal)
        let points = model.vertices
        checkGrid(WarpGrid.refine(points), control: points)
        for j in points.indices {
            let delta = points[j] - previous[j]
            let speed = Point(Double(delta.z), Double(delta.w))
            let change = speed - speeds[j]
            if i > 5 && i < 288 { peak = max(peak, hypot(change.x, change.y)) }
            speeds[j] = speed
        }
        previous = points
    }
    precondition(peak < 1)
    model.release()
    precondition(model.vertices == previous)
    for _ in 0..<12 { model.step(to: .zero) }
    precondition(abs(model.vertices[pin].w - 1) > 0.1)
    for _ in 0..<168 { model.step(to: .zero) }
    precondition(model.settled)
    print("PASS: edge grab avoids abrupt changes, release keeps shape and frees the pin")

    let fake = Fake()
    let owner = Driver("cadence", fake, automated: false, pid: 42) { _ in }
    owner.handle(.ready(window: 10, pid: 42))
    owner.handle(.press(.zero, Point(220,150)))
    let rates = [120.0, 119.9, 120.1, 90, 60, 80, 48, 30, 120]
    for i in 1...180 {
        let goal = Point(Double(i), 0)
        owner.handle(.move(goal))
        owner.refresh(elapsed: 1 / rates[i % rates.count])
        precondition(fake.applied == i && fake.lastPayload[12].z == Float(goal.x+220))
        checkOrientation(fake.lastPayload)
    }
    owner.handle(.release)
    for _ in 0..<120 { owner.refresh(elapsed: 1.0/90) }
    precondition(!fake.warped && fake.cleared == 1)
    print("PASS: latest pin and one warp per active display callback from 30 to 120 Hz")
}
