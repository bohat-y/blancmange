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
    // Ambient gravity (points/step², mesh-local: +x right, +y down-screen) applied
    // to the free vertices so a tilt pours the content downhill. Set from the
    // accelerometer each frame; zero by default so nothing changes until tilt mode
    // feeds it. See TiltSource / JELLY_TILT_GAIN.
    static var gravity = Point.zero
    static let size = Point(440, 300)
    static let testShift = 64.0
    let extent: Point

    let rest: [Point]
    static let links: [(Int, Int)] = {
        var pairs: [(Int, Int)] = []
        for i in 0..<(side * side) {
            if i % side > 0 { pairs.append((i - 1, i)) }
            if i >= side { pairs.append((i - side, i)) }
        }
        return pairs
    }()
    private var freedom: [Double]
    // How much ambient gravity each vertex feels: 0 on the border (anchored like
    // the walls of a glass), 1 at the centre — so tilt makes the interior pool
    // and wobble instead of the whole sheet sliding rigidly.
    private let interior: [Double]
    private(set) var pin: Int?
    private(set) var origin: Point
    private var current = Array(repeating: Point.zero, count: side * side)
    // Velocity in points per nominal 120 Hz step, independent of display rate.
    private var velocity = Array(repeating: Point.zero, count: side * side)
    private var compression = Array(repeating: Point.zero, count: side * side)
    private var compressionVelocity = Array(repeating: Point.zero, count: side * side)

    init(origin: Point, grab: Point? = nil, extent: Point = Jelly.size) {
        self.origin = origin
        self.extent = extent
        // Split each axis at the press so the pin is exactly under the mouse,
        // including a press between the regular grid points.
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
        rest = ys.flatMap { y in xs.map { Point($0, y) } }
        let mid = Double((Self.side - 1) / 2)
        interior = (0 ..< (Self.side * Self.side)).map { i in
            let r = i / Self.side, c = i % Self.side
            return Double(min(min(r, Self.side - 1 - r), min(c, Self.side - 1 - c))) / mid
        }
        if grab != nil { pin = row * Self.side + column }
        // Spread the grab across nearby vertices so even a press one point
        // from the edge pulls a broad patch instead of a narrow spike.
        freedom = rest.map { p in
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
            current[i] = visible[i] - compression[i]
            freedom[i] = 1
        }
        pin = nil
    }

    // Local displacements and world velocities. A move of the rigid frame
    // shifts displacement without imparting an instantaneous velocity.
    mutating func step(to next: Point, contact: Contact? = nil, stepScale h: Double = 1) {
        let delta = next - origin
        origin = next
        let drag = pow(0.88, h)
        let pressureDrag = pow(0.72, h)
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
        for i in rest.indices where i != pin {
            velocity[i] = velocity[i] * drag + acceleration[i] * h
            let gstep: Point = Self.gravity * (h * interior[i])
            velocity[i] += gstep
            // Soft-saturate the frame-move injection: as this vertex's lag nears
            // maxLag, take in less of the move so a fast flick caps the stretch
            // smoothly instead of running away into the strain limiter.
            let lag = abs(current[i].x) + abs(current[i].y)
            let follow = max(0, 1 - lag / cap)
            current[i] += velocity[i] * h - delta * follow

            // A separate damped spring preserves drag inertia during contact.
            let target = contact?.offset(at: rest[i]) ?? .zero
            compressionVelocity[i] = compressionVelocity[i] * pressureDrag + (target - compression[i]) * (0.082 * h)
            compression[i] += compressionVelocity[i] * h
        }
    }

    var settled: Bool {
        pin == nil && current.indices.allSatisfy { i in
            let d = current[i], v = velocity[i]
            let c = compression[i], cv = compressionVelocity[i]
            return abs(d.x) + abs(d.y) < 0.15 && abs(v.x) + abs(v.y) < 0.02
                && abs(c.x) + abs(c.y) < 0.15 && abs(cv.x) + abs(cv.y) < 0.02
        }
    }

    private var offsets: [Point] {
        var offsets = rest.indices.map { (current[$0] + compression[$0]) * freedom[$0] }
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
