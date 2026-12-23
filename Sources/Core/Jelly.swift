import Foundation

typealias Point = SIMD2<Double>
typealias Vertex = SIMD4<Float>  // local x,y followed by global x,y in Quartz points

struct Jelly {
    static let side = 5
    static let dt = 1.0 / 120
    // Cap (L1, points) on how far a vertex may trail the moving frame, soft-
    // saturated so a fast flick keeps a bounded trail instead of running past the
    // strain limiter and lurching/freezing. Larger than the panel because the
    // whole sheet shears cohesively (Compiz "wobbly windows"), which spreads the
    // lag so it never concentrates. Env-overridable for feel tuning.
    static let maxLag = ProcessInfo.processInfo.environment["JELLY_MAX_LAG"].flatMap(Double.init) ?? 200
    // Strength of the absolute spring pulling each vertex back to its rigid grid
    // position. Low so the sheet leans cohesively while dragged (a big, smooth
    // shear) and springs back with a fluid wobble; the neighbour springs restore
    // the exact shape. At 1.0 the window stays stiff/rectangular.
    static let restScale = ProcessInfo.processInfo.environment["JELLY_REST"].flatMap(Double.init) ?? 0.5
    // Points the body slumps per unit of ambient gravity while the tilt is
    // small, and the share of the shorter window side it can never pass.
    static let sloshGain = 37.0
    static let sloshLimit = 0.34
    // How long a tilt keeps the body jiggling. 0 is syrup, 1 hardly stops.
    static let bounce = min(1, max(0, ProcessInfo.processInfo.environment["JELLY_TILT_BOUNCE"].flatMap(Double.init) ?? 0.6))
    static let size = Point(440, 300)
    static let testShift = 64.0

    private(set) var extent: Point
    private(set) var rest: [Point]
    static let links: [(Int, Int)] = {
        var pairs: [(Int, Int)] = []
        for i in 0..<(side * side) {
            if i % side > 0 { pairs.append((i - 1, i)) }
            if i >= side { pairs.append((i - side, i)) }
        }
        return pairs
    }()
    // How freely each vertex moves: 0 at the pin, 1 far away. After a regrab the
    // weights ease from "free" to their target so the shape never jumps.
    private var freedom: [Double]
    private var targetFreedom: [Double]
    private(set) var pin: Int?
    private(set) var origin: Point
    private var current = Array(repeating: Point.zero, count: side * side)
    // Velocity in points per nominal 120 Hz step, independent of display rate.
    private var velocity = Array(repeating: Point.zero, count: side * side)
    private var compression = Array(repeating: Point.zero, count: side * side)
    private var compressionVelocity = Array(repeating: Point.zero, count: side * side)
    // Tilt has its own springs, so leaning the laptop never changes how a drag
    // feels. Neighbors pull on each other and ripples cross the window.
    private var slosh = Array(repeating: Point.zero, count: side * side)
    private var sloshVelocity = Array(repeating: Point.zero, count: side * side)
    // Trackpad fingers and hard presses. They sit on top of a drag, so a dent can
    // form right at the pin.
    private var squeeze = Array(repeating: Point.zero, count: side * side)
    private var squeezeVelocity = Array(repeating: Point.zero, count: side * side)

    init(origin: Point, grab: Point? = nil, extent: Point = Jelly.size) {
        self.origin = origin
        self.extent = extent
        (rest, pin) = Self.layout(extent, grab)
        targetFreedom = Self.weights(rest, grab)
        freedom = targetFreedom
    }

    // Split each axis at the press so the pin is exactly under the mouse,
    // including a press between the regular grid points.
    private static func layout(_ extent: Point, _ grab: Point?) -> ([Point], Int?) {
        func axis(_ length: Double, _ click: Double?) -> ([Double], Int) {
            let at = min(length, max(0, click ?? length / 2))
            let index = at == 0 ? 0 : at == length ? 4 : min(3, max(1, Int((4 * at / length).rounded())))
            return ((0...4).map { i in
                if i == index { return at }
                if i < index { return at * Double(i) / Double(index) }
                return at + (length - at) * Double(i - index) / Double(4 - index)
            }, index)
        }
        let (xs, column) = axis(extent.x, grab?.x)
        let (ys, row) = axis(extent.y, grab?.y)
        return (ys.flatMap { y in xs.map { Point($0, y) } }, grab == nil ? nil : row * side + column)
    }

    // Spread the grab across nearby vertices so even a press one point
    // from the edge pulls a broad patch instead of a narrow spike.
    private static func weights(_ rest: [Point], _ grab: Point?) -> [Double] {
        rest.map { p in
            guard let grab else { return 1 }
            let d = p - grab
            let u = min(1, hypot(d.x, d.y) / 210)
            return u * u * (3 - 2 * u)
        }
    }

    mutating func release() {
        // Preserve the visible state, then let the former pin flow with
        // its neighbors. Keeping its weight at zero left a rigid dimple.
        let visible = offsets
        for i in rest.indices {
            velocity[i] *= freedom[i]
            compression[i] *= freedom[i]
            compressionVelocity[i] *= freedom[i]
            slosh[i] *= freedom[i]
            sloshVelocity[i] *= freedom[i]
            current[i] = visible[i] - compression[i] - slosh[i] - squeeze[i]
            freedom[i] = 1
            targetFreedom[i] = 1
        }
        pin = nil
    }

    // Pin a sheet that is still moving. The grid is split again at the new press,
    // so carry the visible shape and the momentum across instead of starting flat.
    // `next` is the frame origin that puts `grab` under the pointer.
    mutating func regrab(at grab: Point, origin next: Point) {
        let shown = WarpGrid.refine(vertices)
        let side = Self.side, fine = shown.count == rest.count ? side : WarpGrid.side
        let shift = origin - next
        let shape = shown.map { Point(Double($0.z - $0.x), Double($0.w - $0.y)) - origin }
        let (grid, index) = Self.layout(extent, grab)
        let fineX = (0..<fine).map { Double(shown[$0].x) }, fineY = (0..<fine).map { Double(shown[$0 * fine].y) }
        let xs = (0..<side).map { rest[$0].x }, ys = (0..<side).map { rest[$0 * side].y }
        let weight = freedom
        func carry(_ field: [Point], weighted: Bool = true) -> [Point] {
            let visible = weighted ? field.indices.map { field[$0] * weight[$0] } : field
            return grid.map { Self.sample(visible, xs, ys, at: $0) }
        }
        let speed = carry(velocity)
        let press = carry(compression), pressSpeed = carry(compressionVelocity)
        let pour = carry(slosh), pourSpeed = carry(sloshVelocity)
        let touch = carry(squeeze, weighted: false), touchSpeed = carry(squeezeVelocity, weighted: false)
        velocity = speed
        squeeze = touch; squeezeVelocity = touchSpeed
        compression = press; compressionVelocity = pressSpeed
        slosh = pour; sloshVelocity = pourSpeed
        for i in grid.indices {
            current[i] = Self.sample(shape, fineX, fineY, at: grid[i]) + shift - compression[i] - slosh[i] - squeeze[i]
        }
        rest = grid
        pin = index
        origin = next
        targetFreedom = Self.weights(rest, grab)
        freedom = Array(repeating: 1, count: rest.count)
        // The pin belongs to the pointer now. Momentum left on it would keep
        // tugging at its neighbors for as long as it is held.
        if let index {
            freedom[index] = 0
            current[index] = .zero; velocity[index] = .zero
            compression[index] = .zero; compressionVelocity[index] = .zero
            slosh[index] = .zero; sloshVelocity[index] = .zero
            squeeze[index] = .zero; squeezeVelocity[index] = .zero
        }
    }

    // The frame moved or resized without being dragged (a tile, a restore).
    // Follow it rigidly, keeping whatever wobble is left.
    mutating func carry(to next: Point, extent size: Point) {
        origin = next
        guard pin == nil, size != extent, size.x > 0, size.y > 0 else { return }
        let scale = size / extent
        rest = rest.map { $0 * scale }
        // Land exactly on the frame. Scaling can miss by a rounding error.
        for i in rest.indices {
            if i % Self.side == Self.side - 1 { rest[i].x = size.x }
            if i / Self.side == Self.side - 1 { rest[i].y = size.y }
        }
        extent = size
    }

    // The point of the flat window drawn at a screen position while warped.
    func source(at screen: Point) -> Point {
        let grid = WarpGrid.refine(vertices)
        let n = grid.count == rest.count ? Self.side : WarpGrid.side
        let shape = grid.map { Point(Double($0.z - $0.x), Double($0.w - $0.y)) - origin }
        let xs = (0..<n).map { Double(grid[$0].x) }, ys = (0..<n).map { Double(grid[$0 * n].y) }
        // Strain is limited below one, so stepping back by the offset converges.
        var p = screen - origin
        for _ in 0..<32 {
            let error = screen - origin - Self.sample(shape, xs, ys, at: p) - p
            p += error
            if abs(error.x) + abs(error.y) < 0.01 { break }
        }
        return p
    }

    // Bilinear lookup on a grid with uneven columns and rows.
    private static func sample(_ field: [Point], _ xs: [Double], _ ys: [Double], at p: Point) -> Point {
        func cell(_ axis: [Double], _ v: Double) -> (Int, Double) {
            var i = 0
            while i < axis.count - 2 && v > axis[i + 1] { i += 1 }
            return (i, min(1, max(0, (v - axis[i]) / max(1e-9, axis[i + 1] - axis[i]))))
        }
        let (x, u) = cell(xs, p.x), (y, v) = cell(ys, p.y)
        let i = y * xs.count + x, j = i + xs.count
        let top = field[i] + (field[i + 1] - field[i]) * u
        let bottom = field[j] + (field[j + 1] - field[j]) * u
        return top + (bottom - top) * v
    }

    // Where ambient gravity wants a vertex: a soft block that slumps downhill as
    // one body. The corners grip, the edges bow, and the far side piles up and
    // spreads. The middle is a broad dome with no single point being pulled. It
    // saturates, so any tilt stays inside what the grid can show.
    private func slump(_ p: Point, _ gravity: Point) -> Point {
        let pull = abs(gravity.x) + abs(gravity.y)
        guard pull > 0 else { return .zero }
        let limit = Self.sloshLimit * min(extent.x, extent.y)
        let reach = limit * tanh(pull * Self.sloshGain / limit)
        let down = gravity / hypot(gravity.x, gravity.y), side = Point(-down.y, down.x)
        let q = p * 2 / extent - Point(1, 1)
        let grip = 1 - 0.36 * (q.x * q.x + q.y * q.y)
        // -1 on the uphill edge, 1 on the downhill edge, and the same across.
        let along = (q.x * down.x + q.y * down.y) / (abs(down.x) + abs(down.y))
        let across = (q.x * side.x + q.y * side.y) / (abs(side.x) + abs(side.y))
        let fall: Point = down * (grip * (1 - 0.22 * along))
        let spread: Point = side * (0.16 * across * along)
        return (fall + spread) * (reach * hypot(down.x, down.y) / (abs(down.x) + abs(down.y)))
    }

    // Accelerations of one set of springs toward `level`. Neighbors share what is
    // left over, so a ripple crosses the window and fades into the shape.
    private static func pull(_ at: [Point], _ speed: [Point], to level: [Point], spring: [Double],
                             coupling: Double, viscosity: Double) -> [Point] {
        var result = at.indices.map { (level[$0] - at[$0]) * spring[$0] }
        for (i, j) in links {
            let apart: Point = (at[j] - level[j]) - (at[i] - level[i])
            let share: Point = apart * coupling + (speed[j] - speed[i]) * viscosity
            result[i] += share
            result[j] -= share
        }
        return result
    }

    // Local displacements and world velocities. A move of the rigid frame
    // shifts displacement without imparting an instantaneous velocity.
    // `gravity` is the tilt in mesh space (+x right, +y down the screen).
    mutating func step(to next: Point, contact: Contact? = nil, gravity: Point = .zero,
                       touch: Touch = Touch(), stepScale h: Double = 1) {
        let delta = next - origin
        origin = next
        let drag = pow(0.88, h)
        let pressureDrag = pow(0.72, h)
        let sloshDrag = pow(0.94 + 0.05 * Self.bounce, h)
        let ease = 1 - exp(-h / 12)
        let k = Self.dt * Self.dt
        // Scale the lag cap with the window so a tiled (larger) window keeps the
        // same proportion of jelly trail as the default-size one, instead of
        // reading as stiff.
        let cap = Self.maxLag * (extent.x / Self.size.x)
        var acceleration: [Point] = rest.indices.map { i in
            let stiffness: Double = -k * (330 - 135 * freedom[i]) * Self.restScale
            return current[i] * stiffness
        }
        for (i, j) in Self.links {
            // Neighbor damping filters fast ripples while allowing a broad
            // wave to travel across the panel after the pointer turns.
            let elastic = (current[j] - current[i]) * (740 * k)
            let viscous = (velocity[j] - velocity[i]) * 0.045
            acceleration[i] += elastic + viscous
            acceleration[j] -= elastic + viscous
        }
        // The gripped corners answer a tilt first and the loose middle follows.
        let edge: [Double] = rest.map { p in
            let q = p * 2 / extent - Point(1, 1)
            return q.x * q.x + q.y * q.y
        }
        let ripple = Self.pull(slosh, sloshVelocity, to: rest.map { slump($0, gravity) },
                               spring: edge.map { 0.0062 * (1 + 0.7 * $0) }, coupling: 0.016, viscosity: 0.012)
        // Fingers lead the middle firmly, about 6 Hz, and the corners whip after it.
        // Once they let go the springs are loose, about 2 Hz, and the shape rings out.
        let held = !touch.isEmpty
        let squeezeDrag = pow(held ? 0.70 : 0.955, h)
        let grip = Self.pull(squeeze, squeezeVelocity, to: touch.shape(rest, extent: extent),
                             spring: edge.map { held ? 0.09 / (1 + $0) : 0.0125 * (1 + 0.3 * $0) },
                             coupling: held ? 0 : 0.02, viscosity: 0.012)
        for i in rest.indices where i != pin {
            freedom[i] += (targetFreedom[i] - freedom[i]) * ease
            velocity[i] = velocity[i] * drag + acceleration[i] * h
            // Soft-saturate the frame-move injection: as this vertex's lag nears
            // the cap, take in less of the part that stretches it further. The
            // rest of the move, and any move back toward it, passes untouched so
            // a change of direction still trails instead of sticking to the frame.
            var trail = -delta
            let reach = current[i].x * current[i].x + current[i].y * current[i].y
            if reach > 0 {
                let outward = (trail.x * current[i].x + trail.y * current[i].y) / reach
                let lag = abs(current[i].x) + abs(current[i].y)
                if outward > 0 { trail -= current[i] * (outward * min(1, lag / cap)) }
            }
            current[i] += velocity[i] * h + trail

            // A separate damped spring preserves drag inertia during contact.
            let target = contact?.offset(at: rest[i]) ?? .zero
            compressionVelocity[i] = compressionVelocity[i] * pressureDrag + (target - compression[i]) * (0.082 * h)
            compression[i] += compressionVelocity[i] * h

            // About 1.5 Hz and lightly damped, so a tilt laps back and forth.
            sloshVelocity[i] = sloshVelocity[i] * sloshDrag + ripple[i] * h
            slosh[i] += sloshVelocity[i] * h
            squeezeVelocity[i] = squeezeVelocity[i] * squeezeDrag + grip[i] * h
            squeeze[i] += squeezeVelocity[i] * h
        }
    }

    var settled: Bool {
        pin == nil && current.indices.allSatisfy { i in
            func still(_ d: Point, _ v: Point) -> Bool {
                abs(d.x) + abs(d.y) < 0.15 && abs(v.x) + abs(v.y) < 0.02
            }
            return still(current[i], velocity[i]) && still(compression[i], compressionVelocity[i])
                && still(slosh[i], sloshVelocity[i]) && still(squeeze[i], squeezeVelocity[i])
        }
    }

    private var offsets: [Point] {
        var offsets = rest.indices.map { (current[$0] + compression[$0] + slosh[$0]) * freedom[$0] + squeeze[$0] }
        // A very narrow cell next to the grab used to scale down the entire
        // deformation. Relax strain locally first, preserving the pin.
        for _ in 0..<4 {
            var limited = false
            for (i, j) in Self.links {
                let d = offsets[j] - offsets[i]
                let span = rest[j] - rest[i]
                let limit = 0.60 * (span.x + span.y)
                let length = abs(d.x) + abs(d.y)
                guard length > limit else { continue }
                let correction = d * (1 - limit / length)
                let weight = i == pin ? 0.0 : (j == pin ? 1.0 : 0.5)
                offsets[i] += correction * weight
                offsets[j] -= correction * (1 - weight)
                limited = true
            }
            if !limited { break }
        }
        // Keep a final safety limit for extreme jumps.
        var scale = 1.0
        for (i, j) in Self.links {
            let d = offsets[i] - offsets[j]
            let span = rest[j] - rest[i]
            let distance = abs(d.x) + abs(d.y)
            if distance > 0 { scale = min(scale, 0.65 * (span.x + span.y) / distance) }
        }
        if scale < 1 { for i in offsets.indices { offsets[i] *= scale } }
        return offsets
    }

    var vertices: [Vertex] {
        let displacement = offsets
        return rest.indices.map { vertex(rest[$0], origin + rest[$0] + displacement[$0]) }
    }

    // An unambiguous hit test: the middle row moves right while the top
    // and bottom stay put. Both the center target and right edge move 64 pt.
    var testVertices: [Vertex] {
        rest.map { p in
            let offset = Self.testShift * (1 - abs(2 * p.y / extent.y - 1))
            return vertex(p, origin + p + Point(offset, 0))
        }
    }

    private func vertex(_ source: Point, _ destination: Point) -> Vertex {
        Vertex(Float(source.x), Float(source.y), Float(destination.x), Float(destination.y))
    }
}
