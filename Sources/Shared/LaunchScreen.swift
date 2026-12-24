import AppKit

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    // Where to open. The black app picks the display and names it to the white
    // app, which would otherwise find the black window in front.
    static func launch(arguments: [String] = CommandLine.arguments) -> NSScreen {
        if let flag = arguments.firstIndex(of: "--display"), flag + 1 < arguments.count,
           let id = CGDirectDisplayID(arguments[flag + 1]),
           let screen = screens.first(where: { $0.displayID == id }) { return screen }
        let point = launcherWindowCenter() ?? NSEvent.mouseLocation
        return screens.first { $0.frame.contains(point) } ?? screens[0]
    }

    // The window of the terminal that ran make, found by walking up from this
    // process, or else the active app's. Reading window bounds needs no permission.
    private static func launcherWindowCenter() -> NSPoint? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return nil }
        var candidates: [pid_t] = []
        var pid = tmuxClient() ?? getppid()
        while pid > 1, candidates.count < 32 {
            candidates.append(pid)
            pid = parent(of: pid) ?? 0
        }
        if let front = NSWorkspace.shared.frontmostApplication { candidates.append(front.processIdentifier) }
        for pid in candidates {
            // Windows are listed front to back. Layer 0 leaves out menus and panels.
            let window = list.first {
                ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid
                    && ($0[kCGWindowLayer as String] as? NSNumber)?.intValue == 0
            }
            if let bounds = window?[kCGWindowBounds as String] as? NSDictionary,
               let rect = CGRect(dictionaryRepresentation: bounds) {
                return NSPoint(x: rect.midX, y: screens[0].frame.maxY - rect.midY)
            }
        }
        return nil
    }

    // Shells in tmux descend from its server. The client is what runs in the terminal.
    private static func tmuxClient() -> pid_t? {
        guard ProcessInfo.processInfo.environment["TMUX"] != nil else { return nil }
        let tmux = Process(), output = Pipe()
        tmux.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        tmux.arguments = ["tmux", "display-message", "-p", "#{client_pid}"]
        tmux.standardOutput = output
        tmux.standardError = FileHandle.nullDevice
        guard (try? tmux.run()) != nil else { return nil }
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // sysctl also answers for the root-owned `login` between Terminal and its shell.
    private static func parent(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }
}
