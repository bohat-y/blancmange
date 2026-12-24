import AppKit

final class Target: NSObject, NSApplicationDelegate {
    var window: DemoWindow!
    var control: OwnerCalibration?
    var renderer: OwnerRenderer?
    var driver: Driver?
    var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let investigate = CommandLine.arguments.contains("--investigate")
        let mode = TargetMode(arguments: CommandLine.arguments)
        let transaction = CommandLine.arguments.contains("--transaction")
        if mode == .independent {
            guard let sky = SkyLight(useTransaction: transaction) else {
                fputs("Target SkyLight warp API unavailable.\n", stderr)
                exit(2)
            }
            let local = Driver("target", sky, automated: false, pid: getpid(),
                               debug: CommandLine.arguments.contains("--debug")) { [weak self] in
                self?.window.display($0)
            }
            driver = local
            window = DemoWindow(peer: true, on: .launch(), emit: local.handle)
            local.metrics = window.panel.metrics
            window.frameDriver = local
            window.trackpad = Trackpad()
            local.currentExtent = { [weak window] in
                guard let f = window?.frame else { return Jelly.size }
                return Point(Double(f.width), Double(f.height))
            }
            local.currentOrigin = { [weak window] in window?.topLeft ?? .zero }
            if ProcessInfo.processInfo.environment["TILT"] != nil {
                let source = TiltSource(); source.start()
                window.tilt = source
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { source.calibrate() }
            }
            timer = local.startWatchdog()
        } else {
            window = DemoWindow(peer: true, on: .launch()) { send($0, to: .standardOutput) }
        }
        if investigate || mode == .relay {
            guard let sky = SkyLight(useTransaction: transaction, inspectRights: investigate),
                  let id = UInt32(exactly: window.windowNumber), id != 0 else {
                fputs("Target SkyLight control unavailable.\n", stderr)
                exit(2)
            }
            if mode == .relay {
                renderer = OwnerRenderer(sky, window: id, metrics: window.panel.metrics)
            } else {
                control = OwnerCalibration(sky)
            }
        }
        window.announce()
        if let driver {
            driver.pair = WindowPair(input: .standardInput, output: .standardOutput,
                                     pose: window.pose, closed: { NSApp.terminate(nil) })
        } else {
            listen(.standardInput, receive: receive, closed: { NSApp.terminate(nil) })
        }
        if investigate || CommandLine.arguments.contains("--probe") {
            window.runProbe()
        } else if CommandLine.arguments.contains("--demo") {
            window.runDemo()
        }
    }

    private func receive(_ feedback: Feedback) {
        if case .warp(let frame) = feedback {
            if let result = renderer?.present(frame, at: window.topLeft) { window.emit(result) }
            return
        }
        guard case .replay(let origin) = feedback else {
            window.display(feedback)
            return
        }
        guard let control, let id = UInt32(exactly: window.windowNumber) else { return }
        let result = control.apply(window: id, actual: window.topLeft, expected: origin)
        if case .ownerResult(_, true, 0, _) = result {
            window.panel.metrics.submitted(vertices: Jelly.side * Jelly.side, movedAt: nil)
        }
        window.emit(result)
        // Clear independently of the controller, including if its pipe closes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            if let result = control.clear() { self.window.emit(result) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        window?.stopDrawing()
        timer?.invalidate()
        driver?.reset()
        renderer?.clear()
        _ = control?.clear()
    }
}

requireDisplay()
let app = NSApplication.shared
let target = Target()
app.setActivationPolicy(.regular)
app.delegate = target
app.run()
