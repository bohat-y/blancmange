import AppKit
import AVFoundation

// The preview is the only window the driver ever receives. Its video layer
// consumes the selected stream independently of the display-driven physics.
final class FinderPreview: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    private let driver: Driver
    private let video = AVSampleBufferDisplayLayer()
    private let label = NSTextField(labelWithString: "")
    private let meter = WindowMetrics()
    private var physics: CADisplayLink?
    private var previousTarget: Double?
    private var pendingDrag: Double?
    private var readings: Timer?
    private var grab: Point?
    private var stats = false
    private var frames = 0, timed = 0
    private var delay = 0.0
    private var received = false
    private var summary = "Move –   Frame –"
    private var primaryTop: CGFloat { NSScreen.screens[0].frame.maxY }
    private var origin: Point { Point(frame.minX, primaryTop - frame.maxY) }
    private var mouse: Point {
        let p = NSEvent.mouseLocation
        return Point(p.x, primaryTop - p.y)
    }

    init(sky: SkyLight, layout: PreviewLayout, screen: NSRect) {
        let size = layout.size
        let rect = NSRect(x: (screen.midX - size.width / 2).rounded(),
                          y: (screen.midY - size.height / 2).rounded(),
                          width: size.width, height: size.height)
        driver = Driver("copy", sky, automated: false, pid: getpid(),
                        extent: Point(size.width, size.height)) { feedback in
            if case .status(let s) = feedback, s.contains("failed") || s.contains("mismatch") {
                fputs("[copy] \(s)\n", stderr)
            }
        }
        super.init(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        title = "Blancmange Finder • Live copy"
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        let view = NSView(frame: NSRect(origin: .zero, size: size))
        view.wantsLayer = true
        view.layer?.cornerRadius = 12
        view.layer?.masksToBounds = true
        view.layer?.backgroundColor = NSColor(white: 0.08, alpha: 1).cgColor
        video.frame = layout.video
        video.videoGravity = .resizeAspect
        view.layer?.addSublayer(video)
        label.frame = NSRect(x: 12, y: size.height - 24, width: size.width - 24, height: 17)
        label.textColor = .white
        label.font = .monospacedSystemFont(ofSize: 11, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        view.addSubview(label)
        contentView = view
        updateLabel()
        makeKeyAndOrderFront(nil)
        driver.metrics = meter
        announce()
        let clock = view.displayLink(target: self, selector: #selector(refresh(_:)))
        clock.add(to: .main, forMode: .common)
        physics = clock
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.report() }
        RunLoop.main.add(timer, forMode: .common)
        readings = timer
    }

    // Move, solve and warp once per display frame, like the paired windows.
    @objc private func refresh(_ clock: CADisplayLink) {
        let elapsed = clock.targetTimestamp - (previousTarget ?? clock.timestamp)
        previousTarget = clock.targetTimestamp
        followPointer()
        driver.refresh(now: clock.targetTimestamp, elapsed: elapsed)
    }

    private func followPointer() {
        guard let grab else { return }
        let p = mouse - grab
        setFrameTopLeftPoint(NSPoint(x: p.x, y: primaryTop - p.y))
        driver.handle(.move(origin, movedAt: pendingDrag))
        pendingDrag = nil
    }

    private func announce() {
        guard let id = UInt32(exactly: windowNumber), id != 0 else { return }
        driver.handle(.ready(window: id, pid: getpid()))
    }

    func display(_ sample: CMSampleBuffer, timestamp: UInt64?) {
        let renderer = video.sampleBufferRenderer
        if renderer.requiresFlushToResumeDecoding { renderer.flush() }
        guard renderer.isReadyForMoreMediaData else { return }
        renderer.enqueue(sample)
        frames += 1
        if let timestamp, timestamp > 0 {
            let now = mach_absolute_time()
            if now >= timestamp {
                delay += CMClockMakeHostTimeFromSystemUnits(now - timestamp).seconds * 1000
                timed += 1
            }
        }
        if !received {
            received = true
            updateLabel()
        }
    }

    private func updateLabel() {
        let hint = stats ? summary : "Drag anywhere    F Stats    Q Quit"
        label.stringValue = received ? "FINDER COPY    " + hint : "FINDER COPY    Waiting for a frame…    Q Quit"
    }

    private func report() {
        guard let sample = meter.sample(now: ProcessInfo.processInfo.systemUptime) else { return }
        let move = sample.submitMS.map { String(format: "%.1f ms", $0) } ?? "–"
        let age = timed == 0 ? "–" : String(format: "%.1f ms", delay / Double(timed))
        summary = "Move \(move)   Frame \(age)"
        if frames > 0 || sample.meshHz > 0 {
            fputs("[copy] \(summary)   (\(sample.moves) moves, \(frames) frames)\n", stderr)
        }
        frames = 0
        timed = 0
        delay = 0
        updateLabel()
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            makeKeyAndOrderFront(nil)
            announce()
            if let content = driver.source(at: mouse) {
                let start = mouse - content
                setFrameTopLeftPoint(NSPoint(x: start.x, y: primaryTop - start.y))
            }
            let pin = mouse - origin
            grab = pin
            driver.handle(.press(origin, pin))
        case .leftMouseDragged:
            if grab != nil { pendingDrag = ProcessInfo.processInfo.systemUptime }
        case .leftMouseUp:
            releasePin()
        case .keyDown:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "q", "w", "\u{1b}": NSApp.terminate(nil)
            case "f" where !event.isARepeat: stats.toggle(); updateLabel()
            default: break
            }
        default: super.sendEvent(event)
        }
    }

    private func releasePin() {
        guard grab != nil else { return }
        followPointer()
        grab = nil
        driver.handle(.release)
    }

    override func resignKey() {
        super.resignKey()
        releasePin()
    }

    func stop() {
        physics?.invalidate()
        readings?.invalidate()
        driver.reset()
        video.sampleBufferRenderer.flush()
        orderOut(nil)
    }
}
