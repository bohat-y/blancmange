import AppKit

final class Lab: NSObject, NSApplicationDelegate {
    var window: DemoWindow!
    var local: Driver!
    var peer: Driver!
    let child = Process()
    let feedback = Pipe()
    let investigate = CommandLine.arguments.contains("--investigate")
    let automated = CommandLine.arguments.contains("--probe") || CommandLine.arguments.contains("--investigate")
    let transaction = CommandLine.arguments.contains("--transaction")
    let debug = CommandLine.arguments.contains("--debug")
    let mode = TargetMode(arguments: CommandLine.arguments)
    var timer: Timer?
    var result: Int32 = 1

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let sky = SkyLight(useTransaction: transaction, inspectRights: investigate) else {
            fputs("SkyLight warp API unavailable on this system.\n", stderr)
            exit(2)
        }
        print("Warp method: \(sky.method)")
        print("White window mode: \(mode.rawValue)")
        local = Driver("local", sky, automated: automated, pid: getpid(), debug: debug,
                       inspectRights: investigate) { self.window.display($0) }
        let screen = NSScreen.launch()
        window = DemoWindow(peer: false, on: screen, emit: local.handle)
        local.metrics = window.panel.metrics
        window.announce()
        let events = Pipe()
        if mode != .independent {
            peer = Driver("target", sky, automated: automated, pid: -1, debug: debug,
                          inspectRights: investigate, ownerControl: investigate, cooperative: mode == .relay) {
                send($0, to: self.feedback.fileHandleForWriting)
            }
        }
        child.standardOutput = events
        child.executableURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Helpers/BlancmangeWhite.app/Contents/MacOS/BlancmangeWhite")
        var args = CommandLine.arguments.dropFirst().filter {
            ["--probe", "--transaction", "--investigate", "--demo", "--debug", "--cpu", "--pacing"].contains($0)
        }
        args.append("--" + mode.rawValue)
        if let id = screen.displayID { args += ["--display", String(id)] }
        child.arguments = args
        child.standardInput = feedback
        do {
            try child.run()
            if let peer {
                peer.expectedPID = child.processIdentifier
                listen(events.fileHandleForReading, receive: peer.handle, closed: { peer.disconnected() })
            } else {
                local.pair = WindowPair(input: events.fileHandleForReading, output: feedback.fileHandleForWriting,
                                        pose: window.pose, closed: {})
            }
        } catch { print("Target launch failed: \(error)") }

        if mode == .independent {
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
            timer = Driver.startClock([local, peer].compactMap { $0 })
        }
        NSApp.activate(ignoringOtherApps: true)
        if !automated && CommandLine.arguments.contains("--collide") {
            window.runDemo(collision: true)
        } else if !automated && CommandLine.arguments.contains("--demo") {
            window.runDemo()
        }
        if automated {
            window.runProbe()
            DispatchQueue.main.asyncAfter(deadline: .now() + (investigate ? 9 : 6)) { [self] in
                for d in [local!, peer!] {
                    print("[\(d.name)] hit test and release: \(d.passed ? "PASS" : "UNCONFIRMED")")
                }
                result = local.passed && peer.passed ? 0 : 1
                if investigate {
                    print("[target] \(peer.comparison)")
                    result = local.passed && peer.comparisonComplete ? 0 : 1
                }
                NSApp.terminate(nil)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        window?.stopDrawing()
        timer?.invalidate()
        local?.reset()
        peer?.reset()
        try? feedback.fileHandleForWriting.close()
        if automated { fflush(stdout); exit(result) }
    }
}

requireDisplay()
let app = NSApplication.shared
let lab = Lab()
app.setActivationPolicy(.regular)
app.delegate = lab
app.run()
