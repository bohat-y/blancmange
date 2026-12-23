import Foundation

// Springs a window frame — origin *and* size — into a snap tile with a damped
// spring, so the window flows into a half- or quarter-screen tile with a fluid
// overshoot instead of jumping. Kept free of AppKit so the tile geometry and
// the spring stay unit-testable. All coordinates are the top-left space the
// windows already use (y grows downward from the top of the display).
struct SnapMotion {
    // Screen edges in the top-left coordinate space.
    struct Bounds {
        let left, right, top, bottom: Double
    }

    // Duration of the snap resize animation, in seconds.
    static let duration = 0.4

    // ~2.4 Hz, lightly underdamped so the tile arrives with a small, fluid
    // overshoot and settles cleanly.
    static let omega = 15.0
    static let zeta = 0.78

    var origin: Point
    var size: Point
    var originVelocity: Point = .zero
    var sizeVelocity: Point = .zero
    let originTarget: Point
    let sizeTarget: Point

    // Advance one step. Returns true once the frame has arrived so the caller
    // can stop driving the resize.
    mutating func advance(dt: Double) -> Bool {
        let stiffness = Self.omega * Self.omega
        let damping = 2 * Self.zeta * Self.omega
        let originPull: Point = (originTarget - origin) * stiffness
        let originDrag: Point = originVelocity * damping
        let originAccel: Point = originPull - originDrag
        originVelocity += originAccel * dt
        origin += originVelocity * dt

        let sizePull: Point = (sizeTarget - size) * stiffness
        let sizeDrag: Point = sizeVelocity * damping
        let sizeAccel: Point = sizePull - sizeDrag
        sizeVelocity += sizeAccel * dt
        size += sizeVelocity * dt

        let near = abs(originTarget.x - origin.x) + abs(originTarget.y - origin.y)
            + abs(sizeTarget.x - size.x) + abs(sizeTarget.y - size.y) < 1
        let slow = abs(originVelocity.x) + abs(originVelocity.y)
            + abs(sizeVelocity.x) + abs(sizeVelocity.y) < 4
        guard near && slow else { return false }
        origin = originTarget
        size = sizeTarget
        originVelocity = .zero
        sizeVelocity = .zero
        return true
    }

    // The tile the window should snap to when released with the pointer near a
    // screen edge or corner: left/right edge → that half, top/bottom edge → that
    // half, a corner → that quarter. Returns nil when the pointer is away from
    // every edge, so the caller leaves the window where it is.
    static func tile(pointer: Point, in bounds: Bounds,
                     threshold: Double = 48) -> (origin: Point, size: Point)? {
        let width = bounds.right - bounds.left
        let height = bounds.bottom - bounds.top
        let left = pointer.x - bounds.left < threshold
        let right = bounds.right - pointer.x < threshold
        let top = pointer.y - bounds.top < threshold
        let bottom = bounds.bottom - pointer.y < threshold
        guard left || right || top || bottom else { return nil }

        var x = bounds.left, w = width
        if left && !right { w = width / 2 }
        else if right && !left { x = bounds.left + width / 2; w = width / 2 }

        var y = bounds.top, h = height
        if top && !bottom { h = height / 2 }
        else if bottom && !top { y = bounds.top + height / 2; h = height / 2 }

        return (Point(x, y), Point(w, h))
    }
}
