import Foundation

// Metal may call the presented handler off the main thread. Timing is
// diagnostic only and never feeds back into the physics clock.
final class PresentationTiming {
    struct Batch {
        let median, p95, longest: Double
        let missing: Int
    }
    private let lock = NSLock()
    private var last: Double?
    private var gaps = [Double]()
    private var missing = 0

    func record(_ seconds: Double) -> Batch? {
        lock.withLock {
            guard seconds > 0 else { missing += 1; return nil }
            guard let last else { self.last = seconds; return nil }
            guard seconds > last else { return nil }
            self.last = seconds
            gaps.append((seconds - last) * 1000)
            guard gaps.count == 60 else { return nil }
            gaps.sort()
            let batch = Batch(median: (gaps[29] + gaps[30]) / 2, p95: gaps[56],
                              longest: gaps[59], missing: missing)
            gaps.removeAll(keepingCapacity: true)
            missing = 0
            return batch
        }
    }
}
