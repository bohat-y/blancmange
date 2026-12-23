import Foundation
import CoreGraphics
import MetalKit

// Burns a finished picture of the window. It draws into a larger transparent
// view, because flames and sparks leave the paper.
final class BurnRenderer {
    struct Margin { let left = 70.0, top = 190.0, right = 70.0, bottom = 40.0 }
    static let margin = Margin()
    // Seconds for the fire to cross a default-size window.
    static let pace = ProcessInfo.processInfo.environment["JELLY_BURN"].flatMap(Double.init).map { min(20, max(0.3, $0)) } ?? 2.2
    static let afterglow = 0.75

    private struct Uniforms {
        var paper: SIMD4<Float>, view: SIMD4<Float>, clock: SIMD4<Float>
    }

    // Building these takes tens of milliseconds, so do it at launch, not on the
    // click that closes the window.
    struct Pipelines {
        let arrival, flames, sheet, motes: MTLRenderPipelineState

        init(library: MTLLibrary, format: MTLPixelFormat = .bgra8Unorm) throws {
            func make(_ vertex: String, _ fragment: String, _ format: MTLPixelFormat, over: Bool) throws -> MTLRenderPipelineState {
                let d = MTLRenderPipelineDescriptor()
                d.vertexFunction = library.makeFunction(name: vertex)
                d.fragmentFunction = library.makeFunction(name: fragment)
                let color = d.colorAttachments[0]!
                color.pixelFormat = format
                color.isBlendingEnabled = over
                color.destinationRGBBlendFactor = .oneMinusSourceAlpha
                color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                return try library.device.makeRenderPipelineState(descriptor: d)
            }
            arrival = try make("burnVertex", "burnArrival", .r32Float, over: false)
            flames = try make("burnVertex", "burnFlames", format, over: false)
            sheet = try make("burnVertex", "burnFragment", format, over: false)
            motes = try make("moteVertex", "moteFragment", format, over: true)
        }
    }

    let paper: CGSize
    let crossing: Double
    var duration: Double { crossing + Self.afterglow }
    private let pipelines: Pipelines
    private let map: MTLTexture
    private let reach: MTLTexture
    private let chrome: MTLTexture
    private var flames: MTLTexture?
    private let first: Float
    private let speed: Float
    private let feature: Float

    // Waits for one small GPU pass, so the fire starts exactly at the first
    // point of paper it reaches and stops at the last.
    init?(queue: MTLCommandQueue, pipelines: Pipelines, paper: CGSize, chrome image: CGImage?) {
        guard paper.width >= 1, paper.height >= 1 else { return nil }
        let device = queue.device
        // Grow the details with the window, but slower than the window itself.
        let feature = Float(pow(min(3.5, max(1, paper.height / 300)), 0.6))
        let shrink = min(1, 1024 / max(paper.width, paper.height))
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r32Float, width: max(2, Int(paper.width * shrink)), height: max(2, Int(paper.height * shrink)),
            mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        let blank = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
        let coarse = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg32Float, width: 48, height: 48, mipmapped: false)
        guard let map = device.makeTexture(descriptor: d), let empty = device.makeTexture(descriptor: blank),
              let reach = device.makeTexture(descriptor: coarse),
              let buffer = queue.makeCommandBuffer() else { return nil }
        var clear: UInt32 = 0
        empty.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &clear, bytesPerRow: 4)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = map
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        var uniforms = Uniforms(paper: SIMD4(Float(paper.width), Float(paper.height), 0, 0),
                                view: SIMD4(Float(paper.width), Float(paper.height), 1, feature), clock: .zero)
        encoder.setRenderPipelineState(pipelines.arrival)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        buffer.commit()
        buffer.waitUntilCompleted()
        var times = [Float](repeating: 0, count: map.width * map.height)
        map.getBytes(&times, bytesPerRow: map.width * 4, from: MTLRegionMake2D(0, 0, map.width, map.height), mipmapLevel: 0)
        guard let low = times.min(), let high = times.max(), low.isFinite, high > low else { return nil }

        // A flame stands up to 140 features tall and sways, so look that far below
        // each cell and a little to each side.
        let spans = Self.reach(times, width: map.width, height: map.height, cells: 48,
                               aside: Double(36 * feature) / paper.width, below: Double(165 * feature) / paper.height)
        spans.withUnsafeBytes {
            reach.replace(region: MTLRegionMake2D(0, 0, 48, 48), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 48 * 8)
        }

        self.paper = paper
        self.pipelines = pipelines
        self.map = map
        self.reach = reach
        self.feature = feature
        chrome = image.flatMap { try? MTKTextureLoader(device: device).newTexture(cgImage: $0, options: [.SRGB: false]) } ?? empty
        crossing = Self.pace * Double(pow(feature, 0.55))
        // The rough fibers reach a little past the map on both sides.
        first = low - 6 * feature
        speed = (high - low + 12 * feature) / Float(crossing)
    }

    // The lowest and highest value around each cell of a coarse grid. `aside` and
    // `below` are fractions of the map.
    static func reach(_ values: [Float], width: Int, height: Int, cells n: Int, aside: Double, below: Double) -> [SIMD2<Float>] {
        var cells = [SIMD2<Float>](repeating: SIMD2(.infinity, -.infinity), count: n * n)
        for y in 0..<height {
            let row = y * n / height * n
            for x in 0..<width {
                let value = values[y * width + x], i = row + x * n / width
                cells[i] = SIMD2(min(cells[i].x, value), max(cells[i].y, value))
            }
        }
        // One more cell each way covers filtering between texels.
        let across = Int((aside * Double(n)).rounded(.up)) + 1, down = Int((below * Double(n)).rounded(.up)) + 1
        func widen(_ from: [SIMD2<Float>], _ index: (Int, Int) -> Int, _ before: Int, _ after: Int) -> [SIMD2<Float>] {
            var out = from
            for line in 0..<n {
                for i in 0..<n {
                    var span = SIMD2<Float>(.infinity, -.infinity)
                    for j in max(0, i - before)...min(n - 1, i + after) {
                        let other = from[index(line, j)]
                        span = SIMD2(min(span.x, other.x), max(span.y, other.y))
                    }
                    out[index(line, i)] = span
                }
            }
            return out
        }
        return widen(widen(cells, { $0 * n + $1 }, across, across), { $1 * n + $0 }, 1, down)
    }

    // `content` is the paper alone. The target of `pass` covers the paper and its margin.
    func draw(into buffer: MTLCommandBuffer, pass: MTLRenderPassDescriptor, content: MTLTexture,
              view: CGSize, scale: Double, seconds: Double) {
        let t = Float(max(0, seconds))
        var uniforms = Uniforms(
            paper: SIMD4(Float(paper.width), Float(paper.height), Float(Self.margin.left), Float(Self.margin.top)),
            view: SIMD4(Float(view.width), Float(view.height), Float(scale), feature),
            clock: SIMD4(t, first + speed * t, speed, 20))
        let length = MemoryLayout<Uniforms>.stride

        // A flame gets as many pixels here as it has on a default-size window.
        let density = scale / Double(feature)
        let width = max(1, Int(view.width * density)), height = max(1, Int(view.height * density))
        if flames?.width != width || flames?.height != height {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            flames = buffer.device.makeTexture(descriptor: d)
        }
        let fire = MTLRenderPassDescriptor()
        fire.colorAttachments[0].texture = flames
        fire.colorAttachments[0].loadAction = .dontCare
        fire.colorAttachments[0].storeAction = .store
        guard let flames, let hot = buffer.makeRenderCommandEncoder(descriptor: fire) else { return }
        hot.setRenderPipelineState(pipelines.flames)
        hot.setFragmentBytes(&uniforms, length: length, index: 0)
        hot.setFragmentTextures([map, reach], range: 2..<4)
        hot.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        hot.endEncoding()

        guard let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipelines.sheet)
        encoder.setFragmentBytes(&uniforms, length: length, index: 0)
        encoder.setFragmentTextures([content, chrome, map, reach, flames], range: 0..<5)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.setRenderPipelineState(pipelines.motes)
        encoder.setVertexBytes(&uniforms, length: length, index: 0)
        encoder.setVertexTexture(map, index: 2)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 420)
        encoder.endEncoding()
    }
}
