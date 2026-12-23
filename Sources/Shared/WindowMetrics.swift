import Foundation

// Each AppKit owner records its own draws and successful mesh submissions
// on the main thread. Both processes use the same monotonic uptime clock.
final class WindowMetrics {
    struct Sample {
        let fps: Double
        let meshHz: Double
        let submitMS: Double?
        let meshKBps: Double
        let moves: Int

        var fields: [String] {
            [String(format: "%.0f FPS", fps),
             String(format: "%.0f Hz mesh", meshHz),
             submitMS.map { String(format: "%.1f ms submit", $0) } ?? "– ms submit",
             String(format: "%.1f kB/s", meshKBps)]
        }
    }

    private var start: Double
    private var draws = 0, submissions = 0, bytes = 0, moves = 0
    private var totalDelay = 0.0
    private(set) var fields = ["– FPS", "– Hz mesh", "– ms submit", "– kB/s"]

    init(now: Double = ProcessInfo.processInfo.systemUptime) {
        start = now
    }

    func submitted(vertices: Int, movedAt: Double?, now: Double = ProcessInfo.processInfo.systemUptime) {
        submissions += 1
        bytes += vertices * MemoryLayout<Vertex>.stride
        if let movedAt, movedAt >= 0, movedAt <= now {
            moves += 1
            totalDelay += now - movedAt
        }
    }

    @discardableResult
    func draw(now: Double) -> Sample? {
        draws += 1
        return sample(now: now)
    }

    func sample(now: Double) -> Sample? {
        let elapsed = now - start
        guard elapsed >= 0.5 else { return nil }
        let sample = Sample(fps: Double(draws) / elapsed, meshHz: Double(submissions) / elapsed,
                            submitMS: moves == 0 ? nil : 1000 * totalDelay / Double(moves),
                            meshKBps: Double(bytes) / 1000 / elapsed, moves: moves)
        fields = sample.fields
        start = now
        draws = 0
        submissions = 0
        bytes = 0
        moves = 0
        totalDelay = 0
        return sample
    }
}
