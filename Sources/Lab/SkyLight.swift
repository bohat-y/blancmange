import AppKit

protocol WindowBackend {
    var method: String { get }
    func owner(_ id: UInt32) -> Int32?
    func hit(_ id: UInt32, at point: Point) -> Bool
    func apply(_ mesh: [Vertex], to id: UInt32) -> Int32
    func clear(_ id: UInt32) -> Int32
    func rights(_ id: UInt32) -> String
    // Move a window this process owns and warp it in one WindowServer update.
    var canPlace: Bool { get }
    func place(_ mesh: [Vertex], on id: UInt32, at origin: Point) -> Int32
}

extension WindowBackend {
    var canPlace: Bool { false }
    func place(_ mesh: [Vertex], on id: UInt32, at origin: Point) -> Int32 { apply(mesh, to: id) }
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
    typealias Move = @convention(c) (UnsafeMutableRawPointer, UInt32, CGPoint) -> Void
    let create: Create
    let encode: Encode
    let commit: Commit
    var move: Move?

    static func load(_ library: UnsafeMutableRawPointer) -> Self? {
        guard let create = dlsym(library, "SLSTransactionCreate"),
              let encode = dlsym(library, "SLSTransactionSetWindowWarp"),
              let commit = dlsym(library, "SLSTransactionCommit") else { return nil }
        return Self(create: unsafeBitCast(create, to: Create.self),
                    encode: unsafeBitCast(encode, to: Encode.self),
                    commit: unsafeBitCast(commit, to: Commit.self),
                    move: dlsym(library, "SLSTransactionMoveWindowWithGroup").map {
                        unsafeBitCast($0, to: Move.self)
                    })
    }

    func submit(_ connection: UInt32, _ id: UInt32, _ side: Int32,
                _ bytes: UnsafeRawPointer?) -> Bool {
        guard let tx = create(connection) else { return false }
        defer { Unmanaged<CFTypeRef>.fromOpaque(tx).release() }
        encode(tx, id, side, side, bytes)
        commit(tx, 1)
        return true
    }

    // WindowServer carries a mesh along when its window moves, and AppKit sends
    // its own move at the end of the run loop turn. A warp for the new position
    // sent before that lands one whole move too far. Move first, inside the same
    // transaction. AppKit's later request then finds the window already there.
    // Commit without waiting for a reply, since this runs on every frame.
    func place(_ connection: UInt32, _ id: UInt32, _ side: Int32,
               _ bytes: UnsafeRawPointer?, at origin: Point) -> Bool {
        guard let move, let tx = create(connection) else { return false }
        defer { Unmanaged<CFTypeRef>.fromOpaque(tx).release() }
        move(tx, id, CGPoint(x: origin.x, y: origin.y))
        encode(tx, id, side, side, bytes)
        commit(tx, 0)
        return true
    }
}

struct SkyLight: WindowBackend {
    private typealias MainConnection = @convention(c) () -> UInt32
    private typealias SetWarp = @convention(c)
        (UInt32, UInt32, Int32, Int32, UnsafeRawPointer?) -> Int32
    private let connection: UInt32
    private let setWarp: SetWarp
    private let transaction: WarpTransaction?
    private let placement: WarpTransaction?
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
        let tx = WarpTransaction.load(library)
        placement = tx?.move == nil ? nil : tx
        if useTransaction {
            guard let tx else { return nil }
            transaction = tx
        } else {
            transaction = nil
        }
        guard connection != 0, MemoryLayout<Vertex>.stride == 16 else { return nil }
    }

    var canPlace: Bool { placement != nil }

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
        let n = side(of: mesh)
        return mesh.withUnsafeBytes { send(id, n, $0.baseAddress) }
    }

    func place(_ mesh: [Vertex], on id: UInt32, at origin: Point) -> Int32 {
        guard let placement else { return apply(mesh, to: id) }
        let n = side(of: mesh)
        return mesh.withUnsafeBytes { placement.place(connection, id, n, $0.baseAddress, at: origin) } ? 0 : -1
    }

    private func side(of mesh: [Vertex]) -> Int32 {
        let n = mesh.count == WarpGrid.side * WarpGrid.side ? WarpGrid.side : Jelly.side
        precondition(mesh.count == n * n)
        return Int32(n)
    }

    func clear(_ id: UInt32) -> Int32 { send(id, 0, nil) }

    private func send(_ id: UInt32, _ side: Int32, _ bytes: UnsafeRawPointer?) -> Int32 {
        if let transaction {
            return transaction.submit(connection, id, side, bytes) ? 0 : -1
        }
        return setWarp(connection, id, side, side, bytes)
    }
}
