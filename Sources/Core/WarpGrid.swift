import Foundation

// Separable Hermite interpolation of destination offsets. Linear source
// coordinates keep the adaptive grid and every original control point exact.
//
// WindowServer draws each cell on its own, so neighbors only line up while cells
// stay close to parallelograms. A bent 5 × 5 grid visibly tears. At 17 × 17 the
// steps are hard to see, and 33 × 33 costs WindowServer about five times more.
enum WarpGrid {
    static let subdivisions = 4
    static let side = (Jelly.side - 1) * subdivisions + 1

    static func refine(_ control: [Vertex]) -> [Vertex] {
        precondition(control.count == Jelly.side * Jelly.side)
        // Straighten the curves if they would fold a cell. Straight subdivision
        // stays convex whenever the solver's own cells are.
        for bend in [Float(1), 0.5, 0] {
            let rows = expand(control, lines: Jelly.side, axis: 0, bend: bend)
            let grid = validated(expand(rows, lines: side, axis: 1, bend: bend), fallback: control)
            if grid.count > control.count { return grid }
        }
        return control
    }

    // The same shape for a window that has grown a transparent margin around the
    // meshed content. The margin moves with the nearest edge. One grid line sits
    // on each edge of the content, so the content keeps nearly all the detail.
    static func pad(_ grid: [Vertex], inset: Point, outer: Point) -> [Vertex] {
        let n = grid.count == side * side ? side : Jelly.side
        let content = Point(Double(grid[n * n - 1].x), Double(grid[n * n - 1].y))
        func lines(_ inset: Double, _ content: Double, _ outer: Double) -> [Double] {
            var at = [0.0]
            let step = content / Double(side - 3)
            for i in 0..<(side - 2) { at.append(inset + step * Double(i)) }
            return at + [outer]
        }
        // Which cell of `grid` holds a content coordinate, and how far into it.
        func cell(_ p: Double, _ edges: [Float]) -> (Int, Float) {
            let p = Float(p)
            var i = 0
            while i < n - 2 && p > edges[i + 1] { i += 1 }
            return (i, (p - edges[i]) / (edges[i + 1] - edges[i]))
        }
        let columns = (0..<n).map { grid[$0].x }, rows = (0..<n).map { grid[$0 * n].y }
        let xs = lines(inset.x, content.x, outer.x), ys = lines(inset.y, content.y, outer.y)
        var result: [Vertex] = []
        for y in ys {
            let localY = y - inset.y, py = min(content.y, max(0, localY))
            let (j, v) = cell(py, rows)
            for x in xs {
                let localX = x - inset.x, px = min(content.x, max(0, localX))
                let (i, u) = cell(px, columns)
                let k = j * n + i
                let top: Vertex = grid[k] + (grid[k + 1] - grid[k]) * u
                let bottom: Vertex = grid[k + n] + (grid[k + n + 1] - grid[k + n]) * u
                let shown: Vertex = top + (bottom - top) * v
                result.append(Vertex(Float(x), Float(y), shown.z + Float(localX - px), shown.w + Float(localY - py)))
            }
        }
        return result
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

    private static func expand(_ input: [Vertex], lines: Int, axis: Int, bend: Float) -> [Vertex] {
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
                    let curve = (left * (1-t) - right * t) * (t * (1-t) * bend)
                    result[index(base+j)] = a + delta * t + curve
                }
            }
            result[index(side-1)] = point(Jelly.side-1)
        }
        return result
    }
}
