import Foundation

// Only the two demo windows participate. Coordinates are unwarped Quartz
// points, so neither solver feeds its previous deformation into the other.
struct WindowPose: Codable, Equatable {
    let origin: Point
    let dragging: Bool
    var visible = true
}

struct Contact {
    private let delta: Point
    private let overlap: Point
    private let depth: Point

    init?(_ local: WindowPose, _ other: WindowPose) {
        guard local.visible, other.visible, local.dragging || other.dragging else { return nil }
        let delta = other.origin - local.origin
        let overlap = Jelly.size - Point(abs(delta.x), abs(delta.y))
        guard overlap.x > 0, overlap.y > 0 else { return nil }
        self.delta = delta
        self.overlap = overlap
        func smooth(_ value: Double) -> Double {
            let t = min(1, max(0, value))
            return t * t * (3 - 2 * t)
        }
        func pressure(_ axis: Int) -> Double {
            let span = Jelly.size[axis]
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
        let direction = delta[axis] > 0 ? 1.0 : -1.0
        let center = (Jelly.size[tangent] + delta[tangent]) / 2
        let radius = overlap[tangent] / 2
        let along = p[tangent] - center
        let across = p[axis] / Jelly.size[axis]
        let edge = direction > 0 ? across : 1 - across
        // Flatten the entire shared edge. Fade beyond the contact patch
        // and push material out along the two unconfined sides.
        let beyond = max(0, abs(along) - radius) / 95
        let pressure = depth[axis] / (1 + beyond * beyond)
        let spread = min(1, max(-1, along / max(65, radius)))
        var result = Point.zero
        result[axis] = -direction * pressure * edge * edge
        result[tangent] = 0.36 * spread * pressure * edge * (3 - 2.7 * edge)
        return result
    }
}
