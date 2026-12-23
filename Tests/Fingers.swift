import Foundation

private let pad = Point(354, 218)   // a 14-inch MacBook Pro trackpad, in points

// Two fingers around `middle`, `apart` points from each other, turned by `angle`.
private func pair(_ apart: Double, angle: Double = 0, middle: Point = pad / 2) -> [Int: Point] {
    let arm = Point(cos(angle), sin(angle)) * (apart / 2)
    return [7: middle - arm, 9: middle + arm]
}

private func hold(scale: Double, angle: Double, at center: Point, extent: Point, slide: Point = .zero) -> Touch {
    Touch(fingers: [-1.0, 1].map { side in
        let arm = Point(0.3 * extent.x * side, 0)
        let turned = Point(cos(angle) * arm.x, sin(angle) * arm.x) * scale
        return Finger(anchor: center + arm, target: center + turned + slide)
    })
}

func testFingerTracker() {
    let extent = Jelly.size, pointer = extent / 2
    var tracker = FingerTracker()
    func update(_ fingers: [Int: Point], pointer: Point = pointer) -> [Finger] {
        tracker.update(fingers, size: pad, extent: extent, pointer: pointer)
    }
    // Landing and resting never bends the window, and taking hold never jumps.
    precondition(update([7: pad / 2]).isEmpty && update(pair(100)).isEmpty && update(pair(103)).isEmpty)
    let first = update(pair(112))
    precondition(first.count == 2 && first.allSatisfy { $0.anchor == $0.target })
    // The middle of the fingers is the pointer.
    precondition(distance((first[0].anchor + first[1].anchor) / 2, pointer) < 1e-9)
    // Moving the fingers 1.5 times as far apart moves the spots just as much.
    let wide = update(pair(168))
    precondition(abs(distance(wide[0].target, wide[1].target) / distance(wide[0].anchor, wide[1].anchor) - 1.5) < 1e-9)
    // A third finger starts a system gesture, and a lifted one ends the hold.
    var three = pair(168)
    three[11] = Point(20, 20)
    precondition(update(three).isEmpty && update(pair(168)).isEmpty)
    precondition(!update(pair(180)).isEmpty && update([7: pad / 2]).isEmpty && update([:]).isEmpty)
    // The far corners of the trackpad still land on the window.
    for corner in [Point.zero, extent, Point(extent.x, 0), Point(-50, 400)] {
        tracker = FingerTracker()
        _ = tracker.update([1: Point(20, 10), 2: pad - Point(20, 10)], size: pad, extent: extent, pointer: corner)
        let fingers = tracker.update([1: .zero, 2: pad], size: pad, extent: extent, pointer: corner)
        precondition(fingers.count == 2 && fingers.allSatisfy {
            $0.anchor.x > -1e-6 && $0.anchor.y > -1e-6 && $0.anchor.x < extent.x + 1e-6 && $0.anchor.y < extent.y + 1e-6
        })
    }
    print("PASS: two fingers take hold without a jump, stay on the window and let go for system gestures")
}

func testTouch() {
    let extent = Jelly.size, center = extent / 2
    func settled(_ touch: Touch, steps: Int = 240) -> Jelly {
        var model = Jelly(origin: .zero)
        for _ in 0..<steps { model.step(to: .zero, touch: touch) }
        return model
    }
    func width(_ model: Jelly) -> Double {
        let mesh = WarpGrid.refine(model.vertices)
        return shown(mesh, Point(extent.x, center.y)).x - shown(mesh, Point(0, center.y)).x
    }
    // The spots stay close to the fingers for an ordinary pinch or spread.
    for scale in [0.8, 1.2] {
        let touch = hold(scale: scale, angle: 0, at: center, extent: extent)
        let mesh = WarpGrid.refine(settled(touch).vertices)
        for f in touch.fingers {
            let left = distance(shown(mesh, f.anchor), f.target)
            precondition(left < 0.4 * distance(f.anchor, f.target), "finger slipped \(left) pt")
        }
    }
    let narrow = width(settled(hold(scale: 0.7, angle: 0, at: center, extent: extent)))
    let wide = width(settled(hold(scale: 1.3, angle: 0, at: center, extent: extent)))
    precondition(narrow < extent.x - 60 && wide > extent.x + 60)
    // Clockwise fingers turn it clockwise: the top moves right, the right side down.
    let twisted = WarpGrid.refine(settled(hold(scale: 1, angle: 0.35, at: center, extent: extent)).vertices)
    precondition(shown(twisted, Point(220, 0)).x > 230 && shown(twisted, Point(440, 150)).y > 170)
    precondition(shown(twisted, Point(220, 300)).x < 210 && shown(twisted, Point(0, 150)).y < 130)
    print(String(format: "PASS: fingers squeeze 440 pt to %.0f, stretch it to %.0f and twist the right way", narrow, wide))

    // No reachable touch may fold the smooth grid, on the way there or back.
    for size in [extent, Point(1504, 1667), Point(3008, 800)] {
        for place in [Point(0.5, 0.5), Point(0.31, 0.02), Point(0.69, 0.98)] {
            for scale in [0.05, 0.6, 1, 1.6, 6] {
                for angle in [-3.0, -0.5, 0, 0.5, 1.5] {
                    let slide = Point(0.4, -0.4) * size
                    let touch = hold(scale: scale, angle: angle, at: place * size, extent: size, slide: slide)
                    var model = Jelly(origin: .zero, extent: size)
                    for i in 0..<150 {
                        model.step(to: .zero, touch: i < 60 ? touch : Touch())
                        precondition(WarpGrid.refine(model.vertices).count == WarpGrid.side * WarpGrid.side,
                                     "folded at \(size) \(place) scale \(scale) angle \(angle) step \(i)")
                    }
                }
            }
        }
    }
    print("PASS: no pinch, twist or slide folds the smooth grid")

    // Letting go swings past the rest shape and dies out.
    var free = settled(hold(scale: 1.3, angle: 0, at: center, extent: extent))
    var least = width(free), steps = 0
    while !free.settled && steps < 600 {
        free.step(to: .zero)
        least = min(least, width(free))
        steps += 1
    }
    precondition(least < extent.x - 8 && steps > 60 && steps < 360, "least \(least) after \(steps) steps")
    print(String(format: "PASS: a released stretch swings %.0f pt past rest and settles in %.1f s", extent.x - least, Double(steps) * Jelly.dt))

    // The same hold looks the same on a 60 Hz and a 120 Hz display.
    let touch = hold(scale: 1.25, angle: 0.2, at: center, extent: extent)
    var fast = Jelly(origin: .zero), slow = fast, apart = 0.0
    for i in 1...120 {
        let now = i <= 60 ? touch : Touch()
        fast.step(to: .zero, touch: now, stepScale: 0.5)
        fast.step(to: .zero, touch: now, stepScale: 0.5)
        slow.step(to: .zero, touch: now)
        for (a, b) in zip(fast.vertices, slow.vertices) {
            apart = max(apart, distance(Point(Double(a.z), Double(a.w)), Point(Double(b.z), Double(b.w))))
        }
    }
    precondition(apart < 6, "refresh rates differ by \(apart) pt")

    // A hard press gathers the content around a pin that never moves, also mid-drag.
    for grab in [Point(220, 150), Point(30, 20), Point(439, 299)] {
        var plain = Jelly(origin: .zero, grab: grab), pressed = plain, at = Point.zero
        var pulled = 0.0
        for i in 1...120 {
            at = Point(120 * sin(Double(i) / 15), 40 * sin(Double(i) / 11))
            plain.step(to: at)
            pressed.step(to: at, touch: Touch(dent: (grab, 1)))
            let v = pressed.vertices[pressed.pin!]
            precondition(v.z == Float(at.x + grab.x) && v.w == Float(at.y + grab.y))
            let mesh = WarpGrid.refine(pressed.vertices)
            precondition(mesh.count == WarpGrid.side * WarpGrid.side)
            let inner = grab + Point(grab.x > 220 ? -90 : 90, 0)
            pulled = distance(shown(WarpGrid.refine(plain.vertices), inner), at + grab) - distance(shown(mesh, inner), at + grab)
        }
        precondition(pulled > 10, "dent pulled only \(pulled) pt at \(grab)")
        pressed.release()
        for _ in 0..<600 { pressed.step(to: at) }
        precondition(pressed.settled)
    }
    print(String(format: "PASS: a hard press dents around the pin mid-drag, refresh rates agree within %.1f pt", apart))
}

func testTouchDriver() {
    // Fingers bend a window nobody has dragged, and it goes quiet afterward.
    let fake = Fake()
    fake.listed = false
    let owner = Driver("touch", fake, automated: false, pid: getpid()) { _ in }
    owner.currentOrigin = { Point(100, 80) }
    owner.currentExtent = { Jelly.size }
    owner.handle(.ready(window: 10, pid: getpid()))
    owner.refresh(elapsed: Jelly.dt)
    precondition(fake.applied == 0)
    owner.touch = hold(scale: 1.3, angle: 0.2, at: Jelly.size / 2, extent: Jelly.size)
    for _ in 0..<240 { owner.refresh(elapsed: Jelly.dt) }
    let still = fake.applied
    precondition(fake.warped && fake.placed.last == Point(100, 80))
    for _ in 0..<60 { owner.refresh(elapsed: Jelly.dt) }
    precondition(fake.applied == still && fake.warped)
    // Catch it while it is stretched. The spot under the pointer must not jump.
    let before = fake.lastPayload, grab = Point(120, 90)
    owner.touch = Touch()
    let at = shown(before, grab)
    owner.handle(.press(at - grab, grab))
    owner.refresh(elapsed: Jelly.dt)
    var jump = 0.0
    for x in stride(from: 0.0, through: 440, by: 40) {
        for y in stride(from: 0.0, through: 300, by: 30) {
            jump = max(jump, distance(shown(before, Point(x, y)), shown(fake.lastPayload, Point(x, y))))
        }
    }
    precondition(jump < 14, "catching a stretched window moved it \(jump) pt")
    owner.handle(.release)
    for _ in 0..<600 { owner.refresh(elapsed: Jelly.dt) }
    precondition(!fake.warped)
    print(String(format: "PASS: fingers bend a resting window, a catch moves it %.1f pt and it clears", jump))
}

func testDetents() {
    let center = Jelly.size / 2
    func turn(_ degrees: Double) -> Touch { hold(scale: 1, angle: degrees * .pi / 180, at: center, extent: Jelly.size) }
    var detents = Detents()
    precondition(abs(turn(17).twist - 17) < 1e-6 && abs(turn(-17).twist + 17) < 1e-6)
    // One click for every five degrees, then one firm tap and silence.
    var steps = 0, limits = 0
    for i in 0...400 {
        switch detents.update(turn(Double(i) * 0.1)) {
        case .step: steps += 1
        case .limit: limits += 1
        case nil: break
        }
    }
    precondition(steps == 5 && limits == 1, "\(steps) clicks and \(limits) taps")
    // Trembling at a click does not rattle.
    _ = detents.update(Touch())
    steps = 0
    for i in 0..<100 where detents.update(turn(5 + (i % 2 == 0 ? 0.4 : -0.4))) != nil { steps += 1 }
    precondition(steps == 1)
    // A pinch turns nothing, so it is silent until the limit.
    _ = detents.update(Touch())
    var pinch: [Detents.Click] = []
    for i in 0...100 { if let click = detents.update(hold(scale: 1 - Double(i) * 0.006, angle: 0, at: center, extent: Jelly.size)) { pinch.append(click) } }
    precondition(pinch == [.limit])
    print("PASS: a twist clicks every 5 degrees and taps once at the limit")
}

func testRawTouches() {
    let size = Point(354, 218)
    let data = UnsafeMutableRawPointer.allocate(byteCount: 96 * 3, alignment: 8)
    defer { data.deallocate() }
    data.initializeMemory(as: UInt8.self, repeating: 0, count: 96 * 3)
    // path, state, x, y with y running up
    for (i, c) in [(Int32(2), Int32(4), Float(0.25), Float(0.75)), (5, 3, 0.5, 0), (6, 5, 0.9, 0.9)].enumerated() {
        data.storeBytes(of: c.0, toByteOffset: i * 96 + 16, as: Int32.self)
        data.storeBytes(of: c.1, toByteOffset: i * 96 + 20, as: Int32.self)
        data.storeBytes(of: c.2, toByteOffset: i * 96 + 32, as: Float.self)
        data.storeBytes(of: c.3, toByteOffset: i * 96 + 36, as: Float.self)
    }
    // The third finger is lifting.
    precondition(Trackpad.decode(data, count: 3, size: size) == [2: Point(88.5, 54.5), 5: Point(177, 218)])
    data.storeBytes(of: Float(40), toByteOffset: 32, as: Float.self)
    precondition(Trackpad.decode(data, count: 3, size: size).isEmpty)
    print("PASS: raw contacts decode, and an unknown layout is ignored")
}
