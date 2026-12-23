import AppKit

protocol WindowBackend {
    var method: String { get }
    func owner(_ id: UInt32) -> Int32?
    func hit(_ id: UInt32, at point: Point) -> Bool
    func apply(_ mesh: [Vertex], to id: UInt32) -> Int32
    func clear(_ id: UInt32) -> Int32
    func rights(_ id: UInt32) -> String
    // Bracket a frame move and its warp into one WindowServer update so the
    // window is never flushed moved-but-unwarped (which reads as a flicker).
    func beginUpdate()
    func endUpdate()
}

extension WindowBackend {
    func beginUpdate() {}
    func endUpdate() {}
}

// Read-only diagnostic. Keep the three returned masks separate. Only the
// first two are derived from per-connection checks on the tested OS build.
struct WindowRights {
    typealias Query = @convention(c) (UInt32, UInt32, UnsafeMutablePointer<UInt32>,
                                     UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt32>) -> Int32
    typealias Key = @convention(c) (UInt32) -> Unmanaged<CFString>?
    let query: Query

    static func load(_ library: UnsafeMutableRawPointer) -> Self? {
        guard let symbol = dlsym(library, "SLSConnectionGetHeldWindowRights"),
              let lookup = dlsym(library, "SLSWindowRightKeyForMask") else { return nil }
        let key = unsafeBitCast(lookup, to: Key.self)
        guard let name = key(4)?.takeUnretainedValue(),
              name as String == "kCGSWindowRightPresenter" else { return nil }
        return Self(query: unsafeBitCast(symbol, to: Query.self))
    }

    func describe(connection: UInt32, window: UInt32) -> String {
        var first: UInt32 = 0, additional: UInt32 = 0, sharing: UInt32 = 0
        let code = query(connection, window, &first, &additional, &sharing)
        guard code == 0 else { return "query error=\(code)" }
        let masks = String(format: "masks=%#x,%#x,%#x", first, additional, sharing)
        return "\(masks) presenter(first)=\(first & 4 != 0) presenter(additional)=\(additional & 4 != 0)"
    }
}

// Dock uses a retained Core Foundation transaction. The encoder reads the
// mesh immediately. Commit has no documented status, so report submission
// separately from any observed change to window geometry.
struct WarpTransaction {
    typealias Create = @convention(c) (UInt32) -> UnsafeMutableRawPointer?
    typealias Encode = @convention(c)
        (UnsafeMutableRawPointer, UInt32, Int32, Int32, UnsafeRawPointer?) -> Void
    typealias Commit = @convention(c) (UnsafeMutableRawPointer, UInt32) -> Void
    let create: Create
    let encode: Encode
    let commit: Commit

    static func load(_ library: UnsafeMutableRawPointer) -> Self? {
        guard let create = dlsym(library, "SLSTransactionCreate"),
              let encode = dlsym(library, "SLSTransactionSetWindowWarp"),
              let commit = dlsym(library, "SLSTransactionCommit") else { return nil }
        return Self(create: unsafeBitCast(create, to: Create.self),
                    encode: unsafeBitCast(encode, to: Encode.self),
                    commit: unsafeBitCast(commit, to: Commit.self))
    }

    func submit(_ connection: UInt32, _ id: UInt32, _ side: Int32,
                _ bytes: UnsafeRawPointer?) -> Bool {
        guard let tx = create(connection) else { return false }
        defer { Unmanaged<CFTypeRef>.fromOpaque(tx).release() }
        encode(tx, id, side, side, bytes)
        commit(tx, 1)
        return true
    }
}

struct SkyLight: WindowBackend {
    private typealias MainConnection = @convention(c) () -> UInt32
    private typealias SetWarp = @convention(c)
        (UInt32, UInt32, Int32, Int32, UnsafeRawPointer?) -> Int32
    private typealias Fence = @convention(c) (UInt32) -> Int32
    private let connection: UInt32
    private let setWarp: SetWarp
    private let fenceBegin: Fence?
    private let fenceEnd: Fence?
    private let transaction: WarpTransaction?
    private let diagnostic: WindowRights?
    var method: String { transaction == nil ? "SLSSetWindowWarp" : "SLSTransactionSetWindowWarp" }

    init?(useTransaction: Bool = false, inspectRights: Bool = false) {
        let path = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
        guard let library = dlopen(path, RTLD_NOW | RTLD_LOCAL),
              let main = dlsym(library, "SLSMainConnectionID"),
              let warp = dlsym(library, "SLSSetWindowWarp") else { return nil }
        connection = unsafeBitCast(main, to: MainConnection.self)()
        diagnostic = inspectRights ? WindowRights.load(library) : nil
        setWarp = unsafeBitCast(warp, to: SetWarp.self)
        fenceBegin = dlsym(library, "SLSDisableUpdate").map { unsafeBitCast($0, to: Fence.self) }
        fenceEnd = dlsym(library, "SLSReenableUpdate").map { unsafeBitCast($0, to: Fence.self) }
        if useTransaction {
            guard let tx = WarpTransaction.load(library) else { return nil }
            transaction = tx
        } else {
            transaction = nil
        }
        guard connection != 0, MemoryLayout<Vertex>.stride == 16 else { return nil }
    }

    func rights(_ id: UInt32) -> String {
        diagnostic?.describe(connection: connection, window: id) ?? "unavailable"
    }

    func owner(_ id: UInt32) -> Int32? {
        let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]]
        let entry = list?.first {
            ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == id
        }
        return (entry?[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
    }

    func hit(_ id: UInt32, at point: Point) -> Bool {
        let p = NSPoint(x: point.x, y: NSScreen.screens[0].frame.maxY - point.y)
        return NSWindow.windowNumber(at: p, belowWindowWithWindowNumber: 0) == Int(id)
    }

    func apply(_ mesh: [Vertex], to id: UInt32) -> Int32 {
        let n = Int32(mesh.count == WarpGrid.side * WarpGrid.side ? WarpGrid.side : Jelly.side)
        precondition(mesh.count == Int(n * n))
        return mesh.withUnsafeBytes { send(id, n, $0.baseAddress) }
    }

    func clear(_ id: UInt32) -> Int32 { send(id, 0, nil) }

    // SLSDisableUpdate holds this connection's window updates until the matching
    // SLSReenableUpdate, so a move and the warp that follows it flush together.
    func beginUpdate() { _ = fenceBegin?(connection) }
    func endUpdate() { _ = fenceEnd?(connection) }

    private func send(_ id: UInt32, _ side: Int32, _ bytes: UnsafeRawPointer?) -> Int32 {
        if let transaction {
            return transaction.submit(connection, id, side, bytes) ? 0 : -1
        }
        return setWarp(connection, id, side, side, bytes)
    }
}
