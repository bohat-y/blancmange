import Foundation

// The ID is bound once by the owning AppKit process. Only this process
// makes the SkyLight calls for the white window during cooperative runs.
final class OwnerRenderer {
    private let sky: WindowBackend
    private let window: UInt32
    private let metrics: WindowMetrics?
    private var frames = 0
    private var peak: Float = 0
    private var failure: Int32 = 0

    init(_ sky: WindowBackend, window: UInt32, metrics: WindowMetrics? = nil) {
        self.sky = sky
        self.window = window
        self.metrics = metrics
    }

    func present(_ frame: OwnerFrame?, at origin: Point) -> Input? {
        guard let frame else { return clear() }
        guard failure == 0 else { return nil }
        if let vertices = frame.vertices(at: origin) {
            failure = sky.place(vertices, on: window, at: origin)
            if failure == 0 { metrics?.submitted(vertices: vertices.count, movedAt: frame.movedAt) }
        } else {
            failure = -1
        }
        if failure != 0 {
            _ = sky.clear(window)
            return .presented(window: window, frames: frames, peak: peak, status: failure)
        }
        frames += 1
        peak = max(peak, frame.peak)
        return nil
    }

    @discardableResult
    func clear() -> Input? {
        guard frames > 0 || failure != 0 else { return nil }
        let status = sky.clear(window)
        let result = Input.presented(window: window, frames: frames, peak: peak, status: status)
        frames = 0
        peak = 0
        failure = status
        return result
    }
}
