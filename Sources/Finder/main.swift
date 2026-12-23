import AppKit
import ScreenCaptureKit
import CoreMedia

final class FinderDemo: NSObject, NSApplicationDelegate, SCContentSharingPickerObserver, SCStreamDelegate {
    private let picker = SCContentSharingPicker.shared
    private var capture: SCStream?
    private var output: CaptureOutput?
    private var preview: FinderPreview?
    private var stopping = false
    private var exitCode: Int32 = 0

    func applicationDidFinishLaunching(_ notification: Notification) {
        var config = SCContentSharingPickerConfiguration()
        config.allowedPickerModes = [.singleWindow]
        config.allowsChangingSelectedContent = false
        config.excludedBundleIDs = [Bundle.main.bundleIdentifier ?? "local.swifters.BlancmangeFinder"]
        picker.defaultConfiguration = config
        picker.add(self)
        picker.isActive = true
        NSApp.activate(ignoringOtherApps: true)
        fputs("Select one Finder window in the macOS picker. Drag the labeled copy. F shows timings. Q stops.\n", stderr)
        picker.present(using: .window)
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        DispatchQueue.main.async { [self] in if capture == nil { NSApp.terminate(nil) } }
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        DispatchQueue.main.async { [self] in fail(error.localizedDescription) }
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter,
                              for stream: SCStream?) {
        DispatchQueue.main.async { [self] in
            guard !stopping, capture == nil, stream == nil else { return }
            start(filter)
        }
    }

    private func start(_ filter: SCContentFilter) {
        // This public property arrived in macOS 15.2. The local SDK is 15.1.
        let key = "includedWindows"
        guard filter.style == .window, filter.responds(to: NSSelectorFromString(key)),
              let selection = filter.value(forKey: key) as? [SCWindow],
              selection.count == 1, selection[0].owningApplication?.bundleIdentifier == "com.apple.finder",
              selection[0].windowLayer == 0 else {
            fail("Choose a regular Finder window. No capture started.")
            return
        }
        guard let screen = NSScreen.main,
              let layout = PreviewLayout(content: filter.contentRect.size, screen: screen.visibleFrame.size),
              let sky = SkyLight() else {
            fail("Could not prepare the preview window or its warp backend.")
            return
        }
        let config = SCStreamConfiguration()
        let scale = min(screen.backingScaleFactor, max(1, CGFloat(filter.pointPixelScale)))
        config.width = Int(layout.video.width * scale)
        config.height = Int(layout.video.height * scale)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 3
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false
        config.capturesAudio = false
        config.ignoreShadowsSingleWindow = true
        config.includeChildWindows = false
        config.scalesToFit = true
        config.preservesAspectRatio = true
        let source = SCStream(filter: filter, configuration: config, delegate: self)
        let sink = CaptureOutput { [weak self] frame, time in self?.preview?.display(frame, timestamp: time) }
        do {
            try source.addStreamOutput(sink, type: .screen,
                                       sampleHandlerQueue: DispatchQueue(label: "BlancmangeFinder.video", qos: .userInteractive))
        } catch { fail(error.localizedDescription); return }
        capture = source
        output = sink
        preview = FinderPreview(sky: sky, layout: layout, screen: screen.visibleFrame)
        NSApp.activate(ignoringOtherApps: true)
        source.startCapture { [weak self] error in
            if let error { DispatchQueue.main.async { self?.fail(error.localizedDescription) } }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [self] in
            guard !stopping else { return }
            capture = nil
            fputs("Finder stream stopped. \(error.localizedDescription)\n", stderr)
            NSApp.terminate(nil)
        }
    }

    private func fail(_ message: String) {
        guard !stopping else { return }
        fputs("\(message)\n", stderr)
        exitCode = 1
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopping = true
        preview?.stop()
        preview = nil
        capture?.stopCapture(completionHandler: nil)
        picker.remove(self)
        picker.isActive = false
        if exitCode != 0 { exit(exitCode) }
    }
}

requireDisplay()
guard #available(macOS 15.2, *) else {
    fputs("The Finder demo requires macOS 15.2 or newer to verify the selected window.\n", stderr)
    exit(2)
}
let app = NSApplication.shared
let demo = FinderDemo()
app.setActivationPolicy(.regular)
app.delegate = demo
app.run()
