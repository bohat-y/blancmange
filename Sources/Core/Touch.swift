import Foundation

// A finger on the trackpad, holding one spot of a window.
struct Finger: Equatable {
    var anchor: Point   // the spot it took hold of, in flat window points
    var target: Point   // where it has moved that spot
}

// Everything touching one window. The solver turns it into a shape to spring to.
struct Touch {
    var fingers: [Finger] = []
    // A hard press: the content sinks toward one point. Depth runs from 0 to 1.
    var dent: (center: Point, depth: Double)?

    var isEmpty: Bool { fingers.isEmpty && dent == nil }

    // How far a pinch or a twist can go. The solver limits the summed x and y
    // strain of a cell to 0.6, and this keeps any mix of the two inside it.
    static let limit = 0.42

    // The slide, and the turn and scale around `center`, that carry the fingers
    // from their anchors to their targets. `bend` is a complex number less one:
    // x < 0 squeezes, x > 0 stretches, y > 0 turns clockwise on screen.
    private var fit: (center: Point, slide: Point, bend: Point) {
        let n = Double(max(1, fingers.count))
        let from = fingers.reduce(Point.zero) { $0 + $1.anchor } / n
        let to = fingers.reduce(Point.zero) { $0 + $1.target } / n
        var turn = Point.zero, size = 0.0
        for f in fingers {
            let a = f.anchor - from, b = f.target - to
            turn += Point(a.x * b.x + a.y * b.y, a.x * b.y - a.y * b.x)
            size += a.x * a.x + a.y * a.y
        }
        return (from, to - from, size > 1 ? turn / size - Point(1, 0) : .zero)
    }

    // 1 when the fingers have reached the limit, more beyond it.
    var strain: Double {
        let bend = fit.bend
        return hypot(bend.x, bend.y) / Self.limit
    }

    // How far the fingers have turned, in degrees, clockwise.
    var twist: Double {
        let bend = fit.bend
        return atan2(bend.y, 1 + bend.x) * 180 / .pi
    }

    // Approaches `limit` smoothly instead of stopping dead.
    private static func soften(_ v: Point, _ limit: Double) -> Point {
        let length = hypot(v.x, v.y)
        return length > 0 ? v * (limit * tanh(length / limit) / length) : v
    }

    // Where the touch wants each vertex, as an offset from its place at rest.
    func shape(_ rest: [Point], extent: Point) -> [Point] {
        var result = Array(repeating: Point.zero, count: rest.count)
        let short = min(extent.x, extent.y)
        if !fingers.isEmpty {
            let (center, raw, turn) = fit
            let slide = Self.soften(raw, 0.3 * short), bend = Self.soften(turn, Self.limit)
            for i in rest.indices {
                let r = rest[i] - center
                let turned = Point(bend.x * r.x - bend.y * r.y, bend.x * r.y + bend.y * r.x)
                // The whole body follows. Its far ends hang back a little.
                let far = (r.x * r.x + r.y * r.y) / (0.30 * (extent.x * extent.x + extent.y * extent.y))
                result[i] = (slide + turned) * (0.55 + 0.45 * exp(-far))
            }
        }
        if let dent {
            let radius = 0.42 * short
            for i in rest.indices {
                let r = rest[i] - dent.center
                result[i] -= r * (0.45 * dent.depth * exp(-(r.x * r.x + r.y * r.y) / (2 * radius * radius)))
            }
        }
        return result
    }
}

// Turns two fingers on the trackpad into two spots on a window. The pad has no
// place on screen, so the middle of the fingers stands for the pointer.
struct FingerTracker {
    private var start: [Int: Point] = [:]
    private var anchors: [Int: Point] = [:]   // empty until the fingers take hold

    // `pad` holds each finger in trackpad points with y running down. `pointer` is
    // the spot of the window under the pointer. One finger moves the pointer and
    // three or more belong to system gestures, so both let go.
    mutating func update(_ pad: [Int: Point], size: Point, extent: Point, pointer: Point) -> [Finger] {
        guard pad.count == 2, size.x > 0, size.y > 0 else {
            self = FingerTracker()
            return []
        }
        // The whole trackpad reaches across the window, whatever its size.
        let gain = min(extent.x / size.x, extent.y / size.y)
        if Set(pad.keys) != Set(start.keys) {
            start = pad
            anchors = [:]
        }
        if anchors.isEmpty {
            // Fingers that only rest or land must not disturb the window.
            let moved = pad.map { id, p in hypot(p.x - start[id]!.x, p.y - start[id]!.y) }.max()!
            guard moved > 0.012 * size.x else { return [] }
            // Start from here, so taking hold never makes a jump.
            start = pad
            let middle = pad.values.reduce(.zero, +) / 2
            let offsets = pad.mapValues { ($0 - middle) * gain }
            // Keep both on the window, even with the pointer in a corner.
            let reach = offsets.values.reduce(Point.zero) { pointwiseMax($0, pointwiseMax($1, -$1)) }
            let center = pointwiseMin(extent - reach, pointwiseMax(reach, pointer))
            anchors = offsets.mapValues { center + $0 }
        }
        return pad.map { id, p in
            Finger(anchor: anchors[id]!, target: anchors[id]! + (p - start[id]!) * gain)
        }
    }
}

// What the fingertips feel: a light click for every few degrees of a twist, like a
// dial, and a firmer one where the stretch ends.
struct Detents {
    enum Click { case step, limit }
    static let degrees = 5.0
    private var last = 0.0, atLimit = false

    mutating func update(_ touch: Touch) -> Click? {
        guard !touch.fingers.isEmpty else {
            self = Detents()
            return nil
        }
        let strain = touch.strain, twist = touch.twist
        if strain < 0.9 { atLimit = false }
        if atLimit { return nil }
        // The next click is a full step from the last, so a still hand is silent.
        let stepped = abs(twist - last) >= Self.degrees
        if stepped { last = (twist / Self.degrees).rounded() * Self.degrees }
        if strain > 1.15 {
            atLimit = true
            return .limit
        }
        return stepped ? .step : nil
    }
}
