import Foundation

// The target constructs the fixed calibration mesh itself. Both its origin
// and its destination window number come from the target's own NSWindow.
final class OwnerCalibration {
    let sky: WindowBackend
    private var active: UInt32?

    init(_ sky: WindowBackend) { self.sky = sky }

    func apply(window: UInt32, actual: Point, expected: Point) -> Input {
        guard active == nil, window != 0, actual == expected else {
            return .ownerResult(window: window, applying: true, status: -1,
                                rights: "window moved or already active")
        }
        let info = sky.rights(window)
        active = window
        let code = sky.apply(Jelly(origin: actual).testVertices, to: window)
        return .ownerResult(window: window, applying: true, status: code, rights: info)
    }

    func clear() -> Input? {
        guard let id = active else { return nil }
        let code = sky.clear(id)
        if code == 0 { active = nil }
        return .ownerResult(window: id, applying: false, status: code, rights: "")
    }
}
