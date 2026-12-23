import Foundation

// Same fixed-step collision on every run. Only time the mesh work, excluding
// window movement, IPC, waiting for the clock and the native compositor call.
func trajectory() -> [[Vertex]] {
    let origin = Point(-480, 64)
    let neighbor = WindowPose(origin: origin + Point(528, 0), dragging: false)
    var model = Jelly(origin: origin, grab: DemoMotion.grab)
    return (0...384).map { frame in
        let p = origin + DemoMotion.collision(Double(frame) / 384)
        let contact = Contact(WindowPose(origin: p, dragging: true), neighbor)
        model.step(to: p, contact: contact)
        return model.vertices
    }
}

func measure(_ name: String, frames: [[Vertex]], rounds: Int, run: ([Vertex]) throws -> [Vertex]) rethrows {
    var times = [Double]()
    var checksum: Float = 0
    times.reserveCapacity(frames.count * rounds)
    for round in 0...rounds {
        for input in frames {
            let start = DispatchTime.now().uptimeNanoseconds
            let result = try run(input)
            let ns = DispatchTime.now().uptimeNanoseconds - start
            if round > 0 { times.append(Double(ns) / 1000) }
            checksum += result[result.count/2].z
        }
    }
    precondition(checksum.isFinite && checksum != 0)
    times.sort()
    print(name, String(format: "median %.2f µs   p95 %.2f µs   (%d frames)",
                       times[times.count/2], times[times.count*95/100], times.count))
}

let frames = trajectory()
measure("CPU refine + validate", frames: frames, rounds: 60, run: WarpGrid.refine)

// SkyLight takes a CPU pointer. Include dispatch, synchronization, copying
// the result into the app's vertex array and the same fold checks in timing.
// This synchronous experiment is never linked into the drag loop.
import Metal

guard let device = MTLCreateSystemDefaultDevice() else {
    print("No Metal device available. Skipping GPU comparison.")
    exit(0)
}
let url = URL(fileURLWithPath: ".build/Refine.metallib")
let library = try device.makeLibrary(URL: url)
let count = WarpGrid.side * WarpGrid.side
guard let kernel = library.makeFunction(name: "refineMesh"),
      let queue = device.makeCommandQueue(),
      let output = device.makeBuffer(length: count * MemoryLayout<Vertex>.stride, options: .storageModeShared)
else { fatalError("Missing Metal kernel, command queue or shared buffer") }
let pipeline = try device.makeComputePipelineState(function: kernel)
precondition(Jelly.side == 5 && WarpGrid.side == 17 && pipeline.maxTotalThreadsPerThreadgroup >= 128)
func metalGrid(_ input: [Vertex]) -> [Vertex] {
    autoreleasepool {
        guard let command = queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else { fatalError("Cannot create Metal command") }
        encoder.setComputePipelineState(pipeline)
        input.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 0) }
        encoder.setBuffer(output, offset: 0, index: 1)
        encoder.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 128, height: 1, depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        precondition(command.status == .completed, command.error?.localizedDescription ?? "GPU failure")
        let vertices = output.contents().bindMemory(to: Vertex.self, capacity: count)
        let grid = Array(UnsafeBufferPointer(start: vertices, count: count))
        return WarpGrid.validated(grid, fallback: input)
    }
}

for input in frames {
    let a = WarpGrid.refine(input), b = metalGrid(input)
    precondition(a.count == b.count)
    for (u, v) in zip(a,b) {
        for component in 0..<4 {
            precondition(abs(u[component] - v[component]) < 0.001, "GPU and CPU geometry disagree")
        }
    }
}
print("Verified \(frames.count) grids on \(device.name) within 0.001 pt")
measure("Metal round trip + validate", frames: frames, rounds: 4, run: metalGrid)
