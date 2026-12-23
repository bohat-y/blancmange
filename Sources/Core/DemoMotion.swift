import Foundation

enum DemoMotion {
    static let grab = Point(220, 90)

    static func collision(_ progress: Double) -> Point {
        // The initial gap is 88 points. Pause at maximum compression before
        // withdrawing so both the resting edge and its recoil are visible.
        let p = min(1, max(0, min(progress, 1 - progress) / 0.39))
        return Point(204 * p * p * (3 - 2 * p), 30 * sin(2 * .pi * progress))
    }

    static func offset(_ progress: Double, peer: Bool) -> Point {
        let phase = progress * 2 * .pi
        let x = 38 * (1 - cos(2 * phase))
        return Point(peer ? x : -x, 65 * sin(3 * phase))
    }
}
