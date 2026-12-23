import MetalKit

// The GPU draws only the animated content. AppKit composites the controls
// above it, then SkyLight warps the owner's entire native window once.
final class MetalWaves: NSObject, MTKViewDelegate {
    let view: MTKView
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let burning: BurnRenderer.Pipelines
    private let slots = DispatchSemaphore(value: 2)
    private let timing = CommandLine.arguments.contains("--pacing") ? PresentationTiming() : nil
    private let name: String
    private var params: SIMD4<Float>
    private var submitted = false
    private let paper: Float
    // The close burn. While it is active the view covers the paper and a
    // transparent margin, and the paper's real content burns away.
    private var burn: BurnRenderer?
    var burnSeconds = 0.0
    private var contentTex: MTLTexture?

    // `chrome` is a snapshot of the AppKit controls, so they burn with the
    // window instead of vanishing. Returns how long the burn takes.
    func ignite(paper: CGSize, chrome: CGImage?) -> Double? {
        burn = BurnRenderer(queue: queue, pipelines: burning, paper: paper, chrome: chrome)
        burnSeconds = 0
        return burn?.duration
    }

    init?(frame: NSRect, peer: Bool) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let url = Bundle.main.url(forResource: "Ribbon", withExtension: "metallib") else { return nil }
        let descriptor = MTLRenderPipelineDescriptor()
        do {
            let library = try device.makeLibrary(URL: url)
            descriptor.vertexFunction = library.makeFunction(name: "ribbonVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "ribbonFragment")
            let color = descriptor.colorAttachments[0]!
            color.pixelFormat = .bgra8Unorm
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .sourceAlpha
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.sourceAlphaBlendFactor = .one
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
            burning = try BurnRenderer.Pipelines(library: library)
        } catch {
            fputs("Metal setup failed: \(error)\n", stderr)
            return nil
        }
        self.queue = queue
        name = peer ? "target" : "local"
        params = SIMD4(0, 1, peer ? 0 : 1, 1)
        paper = Float(peer ? 0.975 : 0.045)
        view = MTKView(frame: frame, device: device)
        super.init()
        view.clearColor = MTLClearColorMake(Double(paper), Double(paper), Double(paper), 1)
        view.colorPixelFormat = .bgra8Unorm
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        // Allow transparent pixels through where the burn eats the window away.
        view.layer?.isOpaque = false
        (view.layer as? CAMetalLayer)?.isOpaque = false
        // Present inside the window's transaction so the warped Metal content
        // and the AppKit controls above it commit on the same frame.
        view.presentsWithTransaction = true
        view.delegate = self
    }

    // Window content size in points, so the ribbon keeps its wave frequency,
    // height and line weight instead of stretching when the window resizes.
    private var dims = SIMD4<Float>(Float(Jelly.size.x), Float(Jelly.size.y), 0, 0)

    func render(time: Double, debug: Bool) -> Bool {
        params.x = Float(time)
        let w = max(1, view.bounds.width)
        params.y = Float(max(1, view.drawableSize.width / w))   // true pixels per point
        params.w = debug ? 0.22 : 1
        let page = burn?.paper ?? view.bounds.size
        dims = SIMD4(Float(max(1, page.width)), Float(max(1, page.height)), 0, 0)
        // Burned pixels must reveal the desktop, so clear transparent while burning.
        view.clearColor = burn != nil ? MTLClearColorMake(0, 0, 0, 0)
                                  : MTLClearColorMake(Double(paper), Double(paper), Double(paper), 1)
        submitted = false
        view.draw()
        return submitted
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    private func drawRibbons(_ encoder: MTLRenderCommandEncoder, _ bytes: Int) {
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&params, length: bytes, index: 0)
        encoder.setVertexBytes(&dims, length: bytes, index: 1)
        encoder.setFragmentBytes(&params, length: bytes, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * 513, instanceCount: 35)
    }

    func draw(in view: MTKView) {
        guard slots.wait(timeout: .now()) == .success else { return }
        guard let buffer = queue.makeCommandBuffer(),
              let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable else {
            slots.signal()
            return
        }
        let bytes = MemoryLayout<SIMD4<Float>>.stride
        if let burn {
            // The waves keep moving on the paper while it burns.
            let scale = Double(params.y)
            let size = MTLSize(width: max(1, Int(burn.paper.width * scale)), height: max(1, Int(burn.paper.height * scale)), depth: 1)
            if contentTex?.width != size.width || contentTex?.height != size.height {
                let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size.width,
                                                                 height: size.height, mipmapped: false)
                d.usage = [.renderTarget, .shaderRead]
                d.storageMode = .private
                contentTex = queue.device.makeTexture(descriptor: d)
            }
            let first = MTLRenderPassDescriptor()
            first.colorAttachments[0].texture = contentTex
            first.colorAttachments[0].loadAction = .clear
            first.colorAttachments[0].storeAction = .store
            first.colorAttachments[0].clearColor = MTLClearColorMake(Double(paper), Double(paper), Double(paper), 1)
            if let encoder = buffer.makeRenderCommandEncoder(descriptor: first) {
                drawRibbons(encoder, bytes)
                encoder.endEncoding()
            }
            if let contentTex {
                burn.draw(into: buffer, pass: pass, content: contentTex, view: view.bounds.size, scale: scale, seconds: burnSeconds)
            }
        } else if let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) {
            drawRibbons(encoder, bytes)
            encoder.endEncoding()
        }
        if let timing {
            drawable.addPresentedHandler { [name] frame in
                guard let b = timing.record(frame.presentedTime) else { return }
                let values = String(format: "median %.2f  p95 %.2f  max %.2f ms  untimed %d",
                                    b.median, b.p95, b.longest, b.missing)
                fputs("[\(name)] Metal presentation gaps  \(values)\n", stderr)
            }
        }
        buffer.addCompletedHandler { [slots] _ in slots.signal() }
        buffer.commit()
        buffer.waitUntilScheduled()
        drawable.present()
        submitted = true
    }
}
