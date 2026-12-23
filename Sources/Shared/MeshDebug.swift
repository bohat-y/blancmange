import Foundation

// Draw in source coordinates. WindowServer applies the destination positions
// to the entire surface, including these lines, if it accepts the warp.
struct MeshDebug: Codable {
    let source: [Point]
    let displacement: [Double]
    let pin: Int?

    static let idle = MeshDebug(Jelly(origin: .zero).vertices, origin: .zero, pin: nil)

    init(_ vertices: [Vertex], origin: Point, pin: Int?) {
        source = vertices.map { Point(Double($0.x), Double($0.y)) }
        displacement = vertices.map {
            hypot(Double($0.z) - origin.x - Double($0.x),
                  Double($0.w) - origin.y - Double($0.y))
        }
        self.pin = pin
    }

    var summary: String {
        let index = pin.map { String(format: "%02d", $0 + 1) } ?? "–"
        let distance = String(format: "%.1f", displacement.max() ?? 0)
        return "\(Jelly.side)×\(Jelly.side)   \(Jelly.links.count) links   Pin \(index)   Max \(distance) pt"
    }
}
