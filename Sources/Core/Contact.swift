import Foundation

// Only the two demo windows participate. Coordinates are unwarped Quartz
// points, so neither solver feeds its previous deformation into the other.
struct WindowPose: Codable, Equatable {
    let origin: Point
    let dragging: Bool
    var visible = true
    var size = Jelly.size
}

struct Contact {
    private let size: Point       // this window
    private let direction: Point  // which side the other window presses from
    private let center: Point     // middle of the shared area, in local points
    private let overlap: Point
    private let depth: Point

    init?(_ local: WindowPose, _ other: WindowPose) {
        guard local.visible, other.visible, local.dragging || other.dragging else { return nil }
        let delta = other.origin - local.origin
        func shared(_ axis: Int) -> (low: Double, high: Double) {
            (max(0, delta[axis]), min(local.size[axis], delta[axis] + other.size[axis]))
        }
        let x = shared(0), y = shared(1)
        let overlap = Point(x.high - x.low, y.high - y.low)
        guard overlap.x > 0, overlap.y > 0 else { return nil }
        self.overlap = overlap
        size = local.size
        center = Point(x.low + x.high, y.low + y.high) / 2
        // Compare centers so a small window beside a tiled one still knows
        // which edge it is pushing.
        let toward = delta + (other.size - local.size) / 2
        direction = Point(toward.x > 0 ? 1 : -1, toward.y > 0 ? 1 : -1)
        func smooth(_ value: Double) -> Double {
            let t = min(1, max(0, value))
            return t * t * (3 - 2 * t)
        }
        // Both owners must reach the same depth to meet at the seam, so
        // measure against the smaller of the two windows.
        func pressure(_ axis: Int) -> Double {
            let span = min(local.size[axis], other.size[axis])
            let passThrough = smooth((overlap[axis] / span - 0.32) / 0.40)
            return min(overlap[axis] * 0.5, span * 0.19) * (1 - passThrough)
        }
        // Blend the normals near a corner. An abrupt axis switch can change
        // the load by dozens of points in response to a subpixel move.
        let width = min(60, overlap.x + overlap.y)
        let horizontal = smooth(0.5 + (overlap.y - overlap.x) / (2 * width))
        depth = Point(pressure(0) * horizontal, pressure(1) * (1 - horizontal))
        if depth == .zero { return nil }
    }

    func offset(at p: Point) -> Point {
        component(at: p, axis: 0) + component(at: p, axis: 1)
    }

    private func component(at p: Point, axis: Int) -> Point {
        guard depth[axis] > 0 else { return .zero }
        let tangent = 1 - axis
        let radius = overlap[tangent] / 2
        let along = p[tangent] - center[tangent]
        let across = p[axis] / size[axis]
        let edge = direction[axis] > 0 ? across : 1 - across
        // Flatten the entire shared edge. Fade beyond the contact patch
        // and push material out along the two unconfined sides.
        let beyond = max(0, abs(along) - radius) / 95
        let pressure = depth[axis] / (1 + beyond * beyond)
        let spread = min(1, max(-1, along / max(65, radius)))
        var result = Point.zero
        result[axis] = -direction[axis] * pressure * edge * edge
        result[tangent] = 0.36 * spread * pressure * edge * (3 - 2.7 * edge)
        return result
    }
}
