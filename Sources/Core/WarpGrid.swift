import Foundation

// Separable Hermite interpolation of destination offsets. Linear source
// coordinates keep the adaptive grid and every original control point exact.
enum WarpGrid {
    static let subdivisions = 4
    static let side = (Jelly.side - 1) * subdivisions + 1

    static func refine(_ control: [Vertex]) -> [Vertex] {
        precondition(control.count == Jelly.side * Jelly.side)
        let rows = expand(control, lines: Jelly.side, axis: 0)
        let grid = expand(rows, lines: side, axis: 1)
        return validated(grid, fallback: control)
    }

    static func validated(_ grid: [Vertex], fallback control: [Vertex]) -> [Vertex] {
        guard grid.count == side * side else { return control }
        // Very small cells near an edge grab can lose precision in Float.
        // Fall back to the solver grid if any new quad would fold.
        for y in 0..<(side - 1) {
            for x in 0..<(side - 1) {
                let i = y * side + x
                let a = grid[i], b = grid[i+1], c = grid[i+side], d = grid[i+side+1]
                guard b.x > a.x, c.y > a.y,
                      positive(b-a, c-a), positive(b-a, d-b),
                      positive(d-c, c-a), positive(d-c, d-b) else { return control }
            }
        }
        return grid
    }

    private static func positive(_ a: Vertex, _ b: Vertex) -> Bool {
        a.z * b.w > a.w * b.z
    }

    private static func expand(_ input: [Vertex], lines: Int, axis: Int) -> [Vertex] {
        var result = Array(repeating: Vertex.zero, count: lines * side)
        for line in 0..<lines {
            func point(_ i: Int) -> Vertex {
                input[axis == 0 ? line * Jelly.side + i : i * lines + line]
            }
            func index(_ i: Int) -> Int { axis == 0 ? line * side + i : i * lines + line }
            func slope(_ i: Int) -> Vertex {
                let a = point(max(0, i-1)), b = point(min(Jelly.side-1, i+1))
                let d = b - a
                return Vertex(0, 0, d.z - d.x, d.w - d.y) / max(0.0001, d[axis])
            }
            for i in 0..<(Jelly.side - 1) {
                let a = point(i), b = point(i+1)
                let delta = b - a
                let shift = Vertex(0, 0, delta.z - delta.x, delta.w - delta.y)
                let left = slope(i) * delta[axis] - shift
                let right = slope(i+1) * delta[axis] - shift
                let base = i * subdivisions
                result[index(base)] = a
                for j in 1..<subdivisions {
                    let t = Float(j) / Float(subdivisions)
                    let curve = (left * (1-t) - right * t) * (t * (1-t))
                    result[index(base+j)] = a + delta * t + curve
                }
            }
            result[index(side-1)] = point(Jelly.side-1)
        }
        return result
    }
}
