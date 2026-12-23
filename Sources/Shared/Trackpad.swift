import AppKit

// Raw fingers from the private MultitouchSupport framework. AppKit only hands
// touches to the active app's window, and the two windows belong to two apps, so
// one of them would always miss out. The framework tells every process about every
// finger and needs no permission on the tested Mac (macOS 15.8.3).
final class Trackpad {
    private typealias Device = UnsafeMutableRawPointer
    private typealias Frame = @convention(c) (Device?, UnsafeRawPointer?, Int32, Double, Int32, UnsafeMutableRawPointer?) -> Int32

    private let createList: @convention(c) () -> Unmanaged<CFArray>?
    private let register: @convention(c) (Device, Frame, UnsafeMutableRawPointer?) -> Void
    private let unregister: @convention(c) (Device, Frame) -> Void
    private let begin: @convention(c) (Device, Int32) -> Int32
    private let end: @convention(c) (Device) -> Int32
    private let surface: @convention(c) (Device, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32

    private let lock = NSLock()
    private var latest: (fingers: [Int: Point], size: Point) = ([:], .zero)
    private var list: CFArray?          // owns the devices
    private var devices: [Device] = []

    // Fingers on the trackpad now, in trackpad points with y running down, and the
    // size of the trackpad.
    var touching: (fingers: [Int: Point], size: Point) { lock.withLock { latest } }

    init?() {
        guard let library = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW),
              let list = dlsym(library, "MTDeviceCreateList"),
              let register = dlsym(library, "MTRegisterContactFrameCallbackWithRefcon"),
              let unregister = dlsym(library, "MTUnregisterContactFrameCallback"),
              let begin = dlsym(library, "MTDeviceStart"), let end = dlsym(library, "MTDeviceStop"),
              let surface = dlsym(library, "MTDeviceGetSensorSurfaceDimensions") else { return nil }
        createList = unsafeBitCast(list, to: (@convention(c) () -> Unmanaged<CFArray>?).self)
        self.register = unsafeBitCast(register, to: (@convention(c) (Device, Frame, UnsafeMutableRawPointer?) -> Void).self)
        self.unregister = unsafeBitCast(unregister, to: (@convention(c) (Device, Frame) -> Void).self)
        self.begin = unsafeBitCast(begin, to: (@convention(c) (Device, Int32) -> Int32).self)
        self.end = unsafeBitCast(end, to: (@convention(c) (Device) -> Int32).self)
        self.surface = unsafeBitCast(surface, to: (@convention(c) (Device, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Int32).self)
        start()
        guard !devices.isEmpty else { return nil }
        // Sleep can silence the devices, so open them again.
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(restart),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
    }

    deinit { stop() }

    @objc private func restart() {
        stop()
        start()
    }

    private func start() {
        list = createList()?.takeRetainedValue()
        guard let list else { return }
        for i in 0..<CFArrayGetCount(list) {
            let device = Device(mutating: CFArrayGetValueAtIndex(list, i)!)
            register(device, Self.onFrame, Unmanaged.passUnretained(self).toOpaque())
            if begin(device, 0) == 0 { devices.append(device) } else { unregister(device, Self.onFrame) }
        }
    }

    private func stop() {
        for device in devices {
            unregister(device, Self.onFrame)
            _ = end(device)
        }
        devices = []
        lock.withLock { latest.fingers = [:] }
    }

    // Runs on the framework's own thread, about 125 times a second.
    private static let onFrame: Frame = { device, contacts, count, _, _, context in
        guard let device, let context else { return 0 }
        let pad = Unmanaged<Trackpad>.fromOpaque(context).takeUnretainedValue()
        var width: Int32 = 0, height: Int32 = 0   // hundredths of a millimeter
        guard pad.surface(device, &width, &height) == 0 else { return 0 }
        let size = Point(Double(width), Double(height)) * (72 / 2540.0)
        let fingers = contacts.map { decode($0, count: Int(count), size: size) } ?? [:]
        pad.lock.withLock { pad.latest = (fingers, size) }
        return 0
    }

    // The framework's own debug printer (MTPathPrintCallback) gave the layout: 96
    // bytes a finger, with the path number at 16, the state at 20 and the position
    // as two floats from 0 to 1 at 32, y running up.
    static func decode(_ contacts: UnsafeRawPointer, count: Int, size: Point) -> [Int: Point] {
        var fingers: [Int: Point] = [:]
        for i in 0..<count {
            let contact = contacts + i * 96
            // 3 is landing and 4 is touching. The rest hover, lift or have gone.
            guard (3...4).contains(contact.load(fromByteOffset: 20, as: Int32.self)) else { continue }
            let at = Point(Double(contact.load(fromByteOffset: 32, as: Float.self)),
                           1 - Double(contact.load(fromByteOffset: 36, as: Float.self)))
            // Anything else means this macOS lays contacts out differently.
            guard at.x > -0.2, at.x < 1.2, at.y > -0.2, at.y < 1.2 else { return [:] }
            fingers[Int(contact.load(fromByteOffset: 16, as: Int32.self))] = at * size
        }
        return fingers
    }
}
