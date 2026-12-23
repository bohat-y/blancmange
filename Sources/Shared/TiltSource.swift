import Foundation
import IOKit
import IOKit.hid

// Reads the Mac's built-in accelerometer and gyro (AppleSPUHIDDevice, Apple
// vendor HID page 0xFF00) through raw IOKit HID and exposes a calibrated in-plane
// gravity vector for the jelly to pour toward. Opens unprivileged on Apple
// Silicon; a no-op (gravity stays zero) on machines without the sensors.
final class TiltSource {
    private enum Usage: Int { case accelerometer = 3, gyro = 9 }

    // One report stream. The callback gets a pointer to this, so it must live
    // as long as the device it belongs to.
    private final class Stream {
        unowned let source: TiltSource
        let usage: Usage
        let device: IOHIDDevice   // must retain, or ARC tears down the callback
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        var last: Double?
        init(_ source: TiltSource, _ usage: Usage, _ device: IOHIDDevice) {
            self.source = source; self.usage = usage; self.device = device
        }
        deinit { buffer.deallocate() }
    }

    private let lock = NSLock()
    private var filter = GravityFilter()
    private var zero: Point?               // "level", unknown until calibrated
    private var streams: [Stream] = []

    // In-plane gravity relative to level, ~[-1, 1] per axis (≈ sin of the tilt).
    // x = tilt right, y = tilt front/back. The deadzone is subtracted, not cut
    // off, so crossing it does not make the content hop.
    var gravity: Point {
        lock.withLock {
            guard let g = filter.gravity, let zero else { return .zero }
            func d(_ v: Double) -> Double { v.magnitude < 0.012 ? 0 : v - (v < 0 ? -0.012 : 0.012) }
            return Point(d(g.x - zero.x), d(g.y - zero.y))
        }
    }

    // Capture the current resting orientation as "flat" (removes desk tilt + bias).
    func calibrate() {
        lock.withLock { zero = filter.gravity.map { Point($0.x, $0.y) } ?? .zero }
    }

    func start() {
        let t = Thread { [weak self] in self?.run() }
        t.name = "TiltSource"; t.stackSize = 1 << 19
        t.start()
    }

    private func run() {
        wake()
        guard let it = services("AppleSPUHIDDevice") else { return }
        defer { IOObjectRelease(it) }
        var svc = IOIteratorNext(it)
        while svc != 0 {
            if let usage = usage(of: svc), let dev = IOHIDDeviceCreate(kCFAllocatorDefault, svc) {
                let kr = IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeNone))
                if kr == kIOReturnSuccess {
                    let stream = Stream(self, usage, dev)
                    streams.append(stream)
                    IOHIDDeviceRegisterInputReportCallback(dev, stream.buffer, 4096, Self.onReport,
                                                           Unmanaged.passUnretained(stream).toOpaque())
                    IOHIDDeviceScheduleWithRunLoop(dev, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
                } else {
                    fputs(String(format: "[tilt] %@ open failed kr=0x%x\n", "\(usage)", kr), stderr)
                }
            }
            IOObjectRelease(svc); svc = IOIteratorNext(it)
        }
        fputs("[tilt] streaming \(streams.isEmpty ? "nothing" : streams.map { "\($0.usage)" }.joined(separator: " + "))\n", stderr)
        if !streams.isEmpty { CFRunLoopRun() }
    }

    private func usage(of svc: io_service_t) -> Usage? {
        regInt(svc, "PrimaryUsagePage") == 0xFF00 ? Usage(rawValue: regInt(svc, "PrimaryUsage")) : nil
    }

    // Turn on the two sensors we read (AppleSPUHIDDriver power/report props) and
    // leave the lid and light sensors alone. 200 Hz is ample for a 120 Hz mesh.
    private func wake() {
        guard let it = services("AppleSPUHIDDriver") else { return }
        defer { IOObjectRelease(it) }
        var s = IOIteratorNext(it)
        while s != 0 {
            if usage(of: s) != nil {
                setInt(s, "SensorPropertyReportingState", 1)
                setInt(s, "SensorPropertyPowerState", 1)
                setInt(s, "ReportInterval", 5000)
            }
            IOObjectRelease(s); s = IOIteratorNext(it)
        }
    }

    private static let onReport: IOHIDReportCallback = { ctx, _, _, _, _, report, len in
        guard let ctx, len >= 18 else { return }
        let stream = Unmanaged<Stream>.fromOpaque(ctx).takeUnretainedValue()
        // 16.16 fixed point: g for the accelerometer, degrees per second for the gyro.
        func value(_ o: Int) -> Double {
            Double(Int32(bitPattern: UInt32(report[o]) | UInt32(report[o + 1]) << 8
                         | UInt32(report[o + 2]) << 16 | UInt32(report[o + 3]) << 24)) / 65536
        }
        let axes = SIMD3(value(6), value(10), value(14))
        let now = ProcessInfo.processInfo.systemUptime
        let dt = now - (stream.last ?? now)
        stream.last = now
        let me = stream.source
        let lostGyro = me.lock.withLock {
            let trusted = me.filter.gyroTrusted
            switch stream.usage {
            case .accelerometer: me.filter.correct(axes, dt: dt)
            case .gyro: me.filter.rotate(axes * .pi / 180, dt: dt)
            }
            return trusted && !me.filter.gyroTrusted
        }
        if lostGyro { fputs("[tilt] gyro disagrees with the accelerometer. Using the accelerometer alone.\n", stderr) }
    }

    private func services(_ cls: String) -> io_iterator_t? {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(cls), &it) == KERN_SUCCESS
        else { return nil }
        return it
    }
    private func regInt(_ svc: io_service_t, _ key: String) -> Int {
        guard let v = IORegistryEntryCreateCFProperty(svc, key as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber else { return -1 }
        return v.intValue
    }
    private func setInt(_ svc: io_service_t, _ key: String, _ val: Int32) {
        var v = val
        IORegistryEntrySetCFProperty(svc, key as CFString, CFNumberCreate(kCFAllocatorDefault, .sInt32Type, &v))
    }
}
