import AppKit
import ScreenCaptureKit
import CoreMedia

// Only one frame can be waiting for the UI thread, even during a slow drag.
final class CaptureOutput: NSObject, SCStreamOutput {
    private let lock = NSLock()
    private var latest: (CMSampleBuffer, UInt64?)?
    private let show: (CMSampleBuffer, UInt64?) -> Void

    init(show: @escaping (CMSampleBuffer, UInt64?) -> Void) { self.show = show }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer,
                of type: SCStreamOutputType) {
        if type == .screen { accept(sample) }
    }

    func accept(_ sample: CMSampleBuffer) {
        guard sample.isValid, sample.imageBuffer != nil,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete else { return }
        let timestamp = info[.displayTime] as? UInt64
        sample.sampleAttachments[0][.displayImmediately] = true
        let schedule = lock.withLock {
            let empty = latest == nil
            latest = (sample, timestamp)
            return empty
        }
        if schedule {
            DispatchQueue.main.async { [self] in
                let frame = lock.withLock { () -> (CMSampleBuffer, UInt64?)? in
                    defer { latest = nil }
                    return latest
                }
                if let frame { show(frame.0, frame.1) }
            }
        }
    }
}

