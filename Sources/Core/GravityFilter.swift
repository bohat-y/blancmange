import Foundation

// Tracks the direction of gravity in the sensor's own axes. The accelerometer
// alone cannot tell a tilt from a shove: both show up as sideways g. The gyro
// sees only rotation, so it carries the estimate from sample to sample and the
// accelerometer corrects the drift, with less say while it reads anything other
// than one g.
struct GravityFilter {
    typealias Axes = SIMD3<Double>
    private(set) var gravity: Axes?
    private(set) var gyroTrusted = true
    private var hasGyro = false
    private var smooth = Axes.zero
    // Both sensors are undocumented. Compare a gyro-only prediction with what
    // the accelerometer settles on, and drop the gyro if they keep disagreeing.
    private var check: (start: Axes, predicted: Axes, age: Double)?
    private var agreement = 0.0

    // Angular velocity in radians per second.
    mutating func rotate(_ rate: Axes, dt: Double) {
        guard gyroTrusted, let g = gravity, dt > 0 else { return }
        hasGyro = true
        let dt = min(dt, 0.05)
        // A direction fixed in the room turns the opposite way in the laptop.
        gravity = g - Self.cross(rate, g) * dt
        if let c = check { check!.predicted = c.predicted - Self.cross(rate, c.predicted) * dt }
    }

    // Specific force in g.
    mutating func correct(_ reading: Axes, dt: Double) {
        guard let g = gravity else {
            gravity = reading
            smooth = reading
            return
        }
        guard dt > 0 else { return }
        let dt = min(dt, 0.05)
        let error = abs(Self.length(reading) - 1)
        let trust = max(0.05, 1 - error / 0.15)
        // Slow when the gyro fills in between corrections, quick without it.
        let tau = hasGyro && gyroTrusted ? 0.5 : 0.08
        gravity = g + (reading - g) * (1 - exp(-dt * trust / tau))
        smooth += (reading - smooth) * (1 - exp(-dt / 0.04))
        verify(dt)
    }

    private mutating func verify(_ dt: Double) {
        guard hasGyro, gyroTrusted else { return }
        guard var c = check, c.age < 0.4 else {
            if let c = check {
                let predicted = c.predicted - c.start, seen = smooth - c.start
                let a = Self.length(predicted), b = Self.length(seen)
                if a > 0.1, b > 0.1 {
                    agreement = min(3, max(-3, agreement + Self.dot(predicted, seen) / (a * b)))
                    if agreement < -1.5 { gyroTrusted = false }
                }
            }
            check = (smooth, smooth, 0)
            return
        }
        c.age += dt
        check = c
    }

    private static func dot(_ a: Axes, _ b: Axes) -> Double { (a * b).sum() }
    private static func length(_ a: Axes) -> Double { dot(a, a).squareRoot() }
    private static func cross(_ a: Axes, _ b: Axes) -> Axes {
        Axes(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
    }
}
