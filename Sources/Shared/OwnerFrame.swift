import Foundation

// Keep the warp relative to the moving frame. The owner can receive a new
// mouse event between sending the old origin and receiving this mesh.
struct OwnerFrame: Codable {
    let points: [Vertex]
    let movedAt: Double?

    init(_ vertices: [Vertex], origin: Point, movedAt: Double? = nil) {
        self.movedAt = movedAt
        let translation = Vertex(0, 0, Float(origin.x), Float(origin.y))
        points = vertices.map { $0 - translation }
    }

    func vertices(at origin: Point) -> [Vertex]? {
        guard points.count == Jelly.side * Jelly.side,
              points.allSatisfy({ p in
                  (0...Float(Jelly.size.x)).contains(p.x) && (0...Float(Jelly.size.y)).contains(p.y)
                      && p.z.isFinite && p.w.isFinite
              }) else { return nil }
        let translation = Vertex(0, 0, Float(origin.x), Float(origin.y))
        return points.map { $0 + translation }
    }

    var peak: Float {
        points.reduce(0) { max($0, hypot($1.z - $1.x, $1.w - $1.y)) }
    }
}
