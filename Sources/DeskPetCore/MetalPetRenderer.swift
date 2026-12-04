import AppKit
import CoreVideo
import Metal
import QuartzCore
import simd

/// Zero-copy GPU video canvas backed by a transparent `CAMetalLayer` and `CVMetalTextureCache`.
/// Binds VideoToolbox `IOSurface`-backed `CVPixelBuffer`s directly as Metal textures with zero CPU locks,
/// zero `memcpy`, and exact `edgeDefringe` + premultiplied alpha output matching `SpriteKit`.
@MainActor
final class MetalPetView: NSView {
    struct Transform: Equatable {
        var panelSize: CGSize
        var canvasRect: CGRect
        var canvasSize: CGSize
        var position: CGPoint
        var xScale: CGFloat
        var yScale: CGFloat
        var rotation: CGFloat
        var alpha: CGFloat = 1.0
        var hydroGlow: CGFloat = 0.0
    }

    private struct Vertex {
        var position: SIMD2<Float>
        var texCoord: SIMD2<Float>
    }

    private struct FragmentUniforms {
        var texelSize: SIMD2<Float>
        var alpha: Float
        var hydroGlow: Float
    }

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState
    private let additivePipelineState: MTLRenderPipelineState
    private let textureCache: CVMetalTextureCache
    private let metalLayer = CAMetalLayer()
    private var drawCount = 0
    private var cachedBackingScale: CGFloat = NSScreen.main?.backingScaleFactor ?? 2.0

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct VertexIn {
        float2 position;
        float2 texCoord;
    };

    struct VertexOut {
        float4 position [[position]];
        float2 texCoord;
    };

    struct FragmentUniforms {
        float2 texelSize;
        float alpha;
        float hydroGlow;
    };

    vertex VertexOut pet_vertex(const device VertexIn *vertices [[buffer(0)]], uint vid [[vertex_id]]) {
        VertexOut out;
        out.position = float4(vertices[vid].position, 0.0, 1.0);
        out.texCoord = vertices[vid].texCoord;
        return out;
    }

    static inline half4 apply_hydro_fade(half4 premul, half glow, half fade) {
        if (glow > 0.001h && premul.a > 0.001h) {
            half3 hydro = half3(0.54h, 0.90h, 1.0h) * premul.a;
            premul.rgb = mix(premul.rgb, hydro, glow);
        }
        return premul * fade;
    }

    fragment half4 pet_fragment(
        VertexOut in [[stage_in]],
        texture2d<half> tex [[texture(0)]],
        constant FragmentUniforms &u [[buffer(0)]]
    ) {
        constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
        float2 uv = in.texCoord;
        half4 c = tex.sample(s, uv);
        half a = c.a;
        half fade = half(u.alpha);
        half glow = half(u.hydroGlow);
        if (fade <= 0.001h) {
            return half4(0.0h);
        }
        if (a >= 0.99h) {
            return apply_hydro_fade(half4(c.rgb, 1.0h), glow, fade);
        }
        if (a >= 0.96h) {
            return apply_hydro_fade(half4(min(c.rgb, half3(a)), a), glow, fade);
        }
        if (a <= 0.06h) {
            return half4(0.0h);
        }

        half3 sumRGB = half3(0.0h);
        half sumW = 0.0h;
        float2 t = u.texelSize;
        half4 n;

        // Ring 1 cardinal
        n = tex.sample(s, uv + float2( t.x,  0.0)); if (n.a >= 0.90h) { sumRGB += (n.rgb / n.a) * 0.6667h; sumW += 0.6667h; }
        n = tex.sample(s, uv + float2(-t.x,  0.0)); if (n.a >= 0.90h) { sumRGB += (n.rgb / n.a) * 0.6667h; sumW += 0.6667h; }
        n = tex.sample(s, uv + float2( 0.0,  t.y)); if (n.a >= 0.90h) { sumRGB += (n.rgb / n.a) * 0.6667h; sumW += 0.6667h; }
        n = tex.sample(s, uv + float2( 0.0, -t.y)); if (n.a >= 0.90h) { sumRGB += (n.rgb / n.a) * 0.6667h; sumW += 0.6667h; }
        // Ring 1 diagonal
        n = tex.sample(s, uv + float2( t.x,  t.y)); if (n.a >= 0.90h) { sumRGB += (n.rgb / n.a) * 0.4000h; sumW += 0.4000h; }
        n = tex.sample(s, uv + float2(-t.x,  t.y)); if (n.a >= 0.90h) { sumRGB += (n.rgb / n.a) * 0.4000h; sumW += 0.4000h; }
        n = tex.sample(s, uv + float2( t.x, -t.y)); if (n.a >= 0.90h) { sumRGB += (n.rgb / n.a) * 0.4000h; sumW += 0.4000h; }
        n = tex.sample(s, uv + float2(-t.x, -t.y)); if (n.a >= 0.90h) { sumRGB += (n.rgb / n.a) * 0.4000h; sumW += 0.4000h; }
        // Ring 2 cardinal
        n = tex.sample(s, uv + float2( 2.0 * t.x,  0.0)); if (n.a >= 0.90h) { sumRGB += (n.rgb / n.a) * 0.2222h; sumW += 0.2222h; }
        n = tex.sample(s, uv + float2(-2.0 * t.x,  0.0)); if (n.a >= 0.90h) { sumRGB += (n.rgb / n.a) * 0.2222h; sumW += 0.2222h; }
        n = tex.sample(s, uv + float2( 0.0,  2.0 * t.y)); if (n.a >= 0.90h) { sumRGB += (n.rgb / n.a) * 0.2222h; sumW += 0.2222h; }
        n = tex.sample(s, uv + float2( 0.0, -2.0 * t.y)); if (n.a >= 0.90h) { sumRGB += (n.rgb / n.a) * 0.2222h; sumW += 0.2222h; }

        half cleanA = clamp((a - 0.04h) / 0.94h, 0.0h, 1.0h);
        half3 origRGB = clamp(c.rgb / max(a, 0.01h), 0.0h, 1.0h);
        if (sumW > 0.0h) {
            half3 neighborRGB = sumRGB / sumW;
            half trust = 1.0h - smoothstep(0.15h, 0.85h, cleanA);
            half3 finalRGB = mix(origRGB, neighborRGB, trust) * cleanA;
            return apply_hydro_fade(half4(finalRGB, cleanA), glow, fade);
        } else if (a > 0.095h) {
            return apply_hydro_fade(half4(origRGB * cleanA, cleanA), glow, fade);
        }
        return half4(0.0h);
    }
    """

    static func make() -> MetalPetView? {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache) == kCVReturnSuccess,
              let cache else { return nil }
        guard let library = try? device.makeLibrary(source: Self.shaderSource, options: nil),
              let vfn = library.makeFunction(name: "pet_vertex"),
              let ffn = library.makeFunction(name: "pet_fragment") else { return nil }

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vfn
        desc.fragmentFunction = ffn
        desc.colorAttachments[0].pixelFormat = .bgra8Unorm
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].rgbBlendOperation = .add
        desc.colorAttachments[0].alphaBlendOperation = .add
        desc.colorAttachments[0].sourceRGBBlendFactor = .one
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        desc.colorAttachments[0].sourceAlphaBlendFactor = .one
        desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        guard let pipeline = try? device.makeRenderPipelineState(descriptor: desc) else { return nil }

        let addDesc = MTLRenderPipelineDescriptor()
        addDesc.vertexFunction = vfn
        addDesc.fragmentFunction = ffn
        addDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        addDesc.colorAttachments[0].isBlendingEnabled = true
        addDesc.colorAttachments[0].rgbBlendOperation = .add
        addDesc.colorAttachments[0].alphaBlendOperation = .add
        addDesc.colorAttachments[0].sourceRGBBlendFactor = .one
        addDesc.colorAttachments[0].destinationRGBBlendFactor = .one
        addDesc.colorAttachments[0].sourceAlphaBlendFactor = .one
        addDesc.colorAttachments[0].destinationAlphaBlendFactor = .one
        guard let addPipeline = try? device.makeRenderPipelineState(descriptor: addDesc) else { return nil }

        return MetalPetView(device: device, commandQueue: queue, pipelineState: pipeline, additivePipelineState: addPipeline, textureCache: cache)
    }

    private init(
        device: MTLDevice,
        commandQueue: MTLCommandQueue,
        pipelineState: MTLRenderPipelineState,
        additivePipelineState: MTLRenderPipelineState,
        textureCache: CVMetalTextureCache
    ) {
        self.device = device
        self.commandQueue = commandQueue
        self.pipelineState = pipelineState
        self.additivePipelineState = additivePipelineState
        self.textureCache = textureCache
        super.init(frame: .zero)

        metalLayer.device = device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.isOpaque = false
        metalLayer.backgroundColor = NSColor.clear.cgColor
        metalLayer.framebufferOnly = true
        // Three drawables (the system default): with only two, `nextDrawable()` blocked the main thread until the
        // compositor released the previous frame — ~75% of each display-link callback — which delayed the next tick
        // and dropped frames. The third drawable costs ~0.7 MB.
        metalLayer.maximumDrawableCount = 3
        metalLayer.presentsWithTransaction = false
        metalLayer.displaySyncEnabled = false
        layer = metalLayer
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshBackingScale()
        syncDrawableSize()
    }

    override func layout() {
        super.layout()
        syncDrawableSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        refreshBackingScale()
        syncDrawableSize()
    }

    private func refreshBackingScale() {
        cachedBackingScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
    }

    private func syncDrawableSize() {
        let scale = cachedBackingScale
        if metalLayer.contentsScale != scale {
            metalLayer.contentsScale = scale
        }
        let target = CGSize(width: max(1, (bounds.width * scale).rounded()),
                            height: max(1, (bounds.height * scale).rounded()))
        if metalLayer.drawableSize != target {
            metalLayer.drawableSize = target
        }
    }

    func flushCache() {
        CVMetalTextureCacheFlush(textureCache, 0)
    }

    private func encodeQuad(
        _ enc: MTLRenderCommandEncoder,
        texture: MTLTexture,
        width: Int,
        height: Int,
        transform: Transform,
        alphaScale: Double,
        pipeline: MTLRenderPipelineState
    ) {
        let pw = Double(transform.panelSize.width)
        let ph = Double(transform.panelSize.height)
        let cw = Double(transform.canvasSize.width)
        let ch = Double(transform.canvasSize.height)
        let rect = transform.canvasRect
        let x0 = (Double(rect.minX) - cw * 0.5) * (pw / cw)
        let x1 = (Double(rect.maxX) - cw * 0.5) * (pw / cw)
        let y0 = (Double(rect.minY) - ch * 0.5) * (ph / ch)
        let y1 = (Double(rect.maxY) - ch * 0.5) * (ph / ch)

        let sx = Double(transform.xScale)
        let sy = Double(transform.yScale)
        let c = cos(Double(transform.rotation))
        let s = sin(Double(transform.rotation))
        let px = Double(transform.position.x)
        let py = Double(transform.position.y)

        func ndc(_ lx: Double, _ ly: Double) -> SIMD2<Float> {
            let scaledX = lx * sx
            let scaledY = ly * sy
            let rx = scaledX * c - scaledY * s + px
            let ry = scaledX * s + scaledY * c + py
            return SIMD2<Float>(Float((rx / pw) * 2.0 - 1.0), Float((ry / ph) * 2.0 - 1.0))
        }

        var vertices = (
            Vertex(position: ndc(x0, y0), texCoord: SIMD2<Float>(0, 1)),
            Vertex(position: ndc(x1, y0), texCoord: SIMD2<Float>(1, 1)),
            Vertex(position: ndc(x0, y1), texCoord: SIMD2<Float>(0, 0)),
            Vertex(position: ndc(x1, y1), texCoord: SIMD2<Float>(1, 0))
        )
        var uniforms = FragmentUniforms(
            texelSize: SIMD2<Float>(1.0 / Float(width), 1.0 / Float(height)),
            alpha: Float(max(0, min(1, Double(transform.alpha) * alphaScale))),
            hydroGlow: Float(max(0, min(1, transform.hydroGlow)))
        )

        enc.setRenderPipelineState(pipeline)
        withUnsafeBytes(of: &vertices) { raw in
            if let base = raw.baseAddress {
                enc.setVertexBytes(base, length: raw.count, index: 0)
            }
        }
        enc.setFragmentTexture(texture, index: 0)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<FragmentUniforms>.stride, index: 0)
        enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }

    @discardableResult
    func draw(
        pixelBuffer: CVPixelBuffer,
        transform: Transform,
        blendFrom: (pixelBuffer: CVPixelBuffer, transform: Transform, weight: Float)? = nil
    ) -> Bool {
        syncDrawableSize()
        let w = CVPixelBufferGetWidth(pixelBuffer)
        let h = CVPixelBufferGetHeight(pixelBuffer)
        guard w > 0, h > 0, transform.panelSize.width > 0, transform.panelSize.height > 0 else { return false }

        drawCount += 1
        if drawCount >= 60 {
            drawCount = 0
            CVMetalTextureCacheFlush(textureCache, 0)
        }
        var cvTex: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            textureCache,
            pixelBuffer,
            nil,
            .bgra8Unorm,
            w,
            h,
            0,
            &cvTex
        )
        guard status == kCVReturnSuccess,
              let cvTex,
              let mtlTex = CVMetalTextureGetTexture(cvTex),
              let drawable = metalLayer.nextDrawable(),
              let cmdBuf = commandQueue.makeCommandBuffer() else {
            return false
        }

        var fromCvTex: CVMetalTexture?
        var fromMtlTex: MTLTexture?
        var fromW = 0, fromH = 0
        var fromWeight = 0.0
        if let blendFrom, blendFrom.weight > 0.001 {
            let fw = CVPixelBufferGetWidth(blendFrom.pixelBuffer)
            let fh = CVPixelBufferGetHeight(blendFrom.pixelBuffer)
            if fw > 0, fh > 0,
               CVMetalTextureCacheCreateTextureFromImage(
                   kCFAllocatorDefault, textureCache, blendFrom.pixelBuffer, nil, .bgra8Unorm, fw, fh, 0, &fromCvTex
               ) == kCVReturnSuccess,
               let tex = fromCvTex.flatMap(CVMetalTextureGetTexture) {
                fromMtlTex = tex
                fromW = fw
                fromH = fh
                fromWeight = min(1.0, max(0.0, Double(blendFrom.weight)))
            }
        }

        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = drawable.texture
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rpd.colorAttachments[0].storeAction = .store

        guard let enc = cmdBuf.makeRenderCommandEncoder(descriptor: rpd) else { return false }

        if let fromMtlTex, let blendFrom {
            // Exact premultiplied crossfade: w * from + (1 - w) * to via additive blend (zero alpha dip where opaque).
            encodeQuad(enc, texture: fromMtlTex, width: fromW, height: fromH, transform: blendFrom.transform, alphaScale: fromWeight, pipeline: pipelineState)
            encodeQuad(enc, texture: mtlTex, width: w, height: h, transform: transform, alphaScale: 1.0 - fromWeight, pipeline: additivePipelineState)
        } else {
            encodeQuad(enc, texture: mtlTex, width: w, height: h, transform: transform, alphaScale: 1.0, pipeline: pipelineState)
        }
        enc.endEncoding()

        // The CVMetalTexture (and the IOSurface-backed pixel buffer behind it) must outlive the GPU's use of it.
        // Hold all sampled textures and pixel buffers until this command buffer has completed.
        let inFlight = InFlightFrame(
            texture: cvTex,
            pixelBuffer: pixelBuffer,
            extraTexture: fromCvTex,
            extraPixelBuffer: fromMtlTex != nil ? blendFrom?.pixelBuffer : nil
        )
        cmdBuf.addCompletedHandler { _ in inFlight.release() }
        cmdBuf.present(drawable)
        cmdBuf.commit()
        return true
    }
}

/// Keeps a frame's GPU resources alive until the command buffer that samples them completes.
/// Only touched from `addCompletedHandler` (one call) after creation, so the lock-free handoff is safe.
private final class InFlightFrame: @unchecked Sendable {
    private var texture: CVMetalTexture?
    private var pixelBuffer: CVPixelBuffer?
    private var extraTexture: CVMetalTexture?
    private var extraPixelBuffer: CVPixelBuffer?

    init(texture: CVMetalTexture, pixelBuffer: CVPixelBuffer, extraTexture: CVMetalTexture?, extraPixelBuffer: CVPixelBuffer?) {
        self.texture = texture
        self.pixelBuffer = pixelBuffer
        self.extraTexture = extraTexture
        self.extraPixelBuffer = extraPixelBuffer
    }

    func release() {
        texture = nil
        pixelBuffer = nil
        extraTexture = nil
        extraPixelBuffer = nil
    }
}
