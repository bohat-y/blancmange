import Foundation
import IOKit
import IOKit.hid

// Reads the Mac's built-in accelerometer (AppleSPUHIDDevice, Apple vendor HID
// page 0xFF00, usage 3) through raw IOKit HID and exposes a smoothed, calibrated
// in-plane gravity vector for the jelly to pour toward. Opens unprivileged on
// Apple Silicon; a no-op (gravity stays zero) on machines without the sensor.
final class TiltSource {
    private(set) var available = false
    private let lock = NSLock()
    private var raw = Point.zero          // latest gravity (g), low-passed: x=right, y=front
    private var rawZ = -1.0
    private var zero = Point.zero          // "level" calibration offset
    private(set) var samples = 0           // input reports received (0 = callback never fired)
    private let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
    private var thread: Thread?
    private var devices: [IOHIDDevice] = []   // must retain, or ARC tears down the callback

    deinit { buf.deallocate() }

    // In-plane gravity, calibrated to level and deadzoned. ~[-1, 1] per axis
    // (≈ sin of the tilt). x = tilt right, y = tilt front/back.
    var gravity: Point {
        lock.lock(); defer { lock.unlock() }
        let dz = 0.012
        func d(_ v: Double) -> Double { abs(v) < dz ? 0 : v }
        return Point(d(raw.x - zero.x), d(raw.y - zero.y))
    }

    // Capture the current resting orientation as "flat" (removes desk tilt + bias).
    func calibrate() { lock.lock(); zero = raw; lock.unlock() }

    func start() {
        let t = Thread { [weak self] in self?.run() }
        t.name = "TiltSource"; t.stackSize = 1 << 19
        thread = t; t.start()
    }

    private func run() {
        wake()
        guard let it = services("AppleSPUHIDDevice") else { return }
        defer { IOObjectRelease(it) }
        var svc = IOIteratorNext(it)
        var opened = 0
        while svc != 0 {
            if regInt(svc, "PrimaryUsagePage") == 0xFF00, regInt(svc, "PrimaryUsage") == 3,
               let dev = IOHIDDeviceCreate(kCFAllocatorDefault, svc) {
                let kr = IOHIDDeviceOpen(dev, IOOptionBits(kIOHIDOptionsTypeNone))
                if kr == kIOReturnSuccess {
                    let ctx = Unmanaged.passUnretained(self).toOpaque()
                    IOHIDDeviceRegisterInputReportCallback(dev, buf, 4096, Self.onReport, ctx)
                    IOHIDDeviceScheduleWithRunLoop(dev, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
                    devices.append(dev)   // keep the device alive so reports keep arriving
                    available = true; opened += 1
                } else {
                    fputs(String(format: "[tilt] accel open failed kr=0x%x\n", kr), stderr)
                }
            }
            IOObjectRelease(svc); svc = IOIteratorNext(it)
        }
        fputs("[tilt] accelerometer opened=\(opened) streaming=\(available)\n", stderr)
        if available { CFRunLoopRun() }
    }

    // Turn the sensors on before reading (AppleSPUHIDDriver power/report props).
    private func wake() {
        guard let it = services("AppleSPUHIDDriver") else { return }
        defer { IOObjectRelease(it) }
        var s = IOIteratorNext(it)
        while s != 0 {
            setInt(s, "SensorPropertyReportingState", 1)
            setInt(s, "SensorPropertyPowerState", 1)
            setInt(s, "ReportInterval", 1000)
            IOObjectRelease(s); s = IOIteratorNext(it)
        }
    }

    private static let onReport: IOHIDReportCallback = { ctx, _, _, _, _, report, len in
        guard let ctx, len >= 18 else { return }
        let me = Unmanaged<TiltSource>.fromOpaque(ctx).takeUnretainedValue()
        func i32(_ o: Int) -> Int32 {
            Int32(bitPattern: UInt32(report[o]) | UInt32(report[o + 1]) << 8
                  | UInt32(report[o + 2]) << 16 | UInt32(report[o + 3]) << 24)
        }
        let g = 65536.0
        let x = Double(i32(6)) / g, y = Double(i32(10)) / g, z = Double(i32(14)) / g
        me.lock.lock()
        me.samples += 1
        me.raw.x = me.raw.x * 0.85 + x * 0.15   // low-pass to kill sensor noise
        me.raw.y = me.raw.y * 0.85 + y * 0.15
        me.rawZ = me.rawZ * 0.85 + z * 0.15
        me.lock.unlock()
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
