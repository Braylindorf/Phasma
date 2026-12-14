// OWNER: lead (contract). The public API is what effects and transitions (two workstreams) are written
// against. The Render workstream owns the internals and may optimise them behind the same signatures.
import CoreVideo
import Foundation
import PhasmaCore
@preconcurrency import Metal
import PrismColorMetal

/// Shared Metal state: the device, one command queue, samplers, the pipeline cache and the texture pool.
/// Thread-safe.
public final class RenderDevice: @unchecked Sendable {
    /// The pixel format of every intermediate picture: 16-bit float RGBA, premultiplied alpha,
    /// Rec. 709 primaries with gamma-encoded values (see AGENTS.md "Picture conventions").
    public static let workingFormat: MTLPixelFormat = .rgba16Float

    private static let result = Result { try RenderDevice() }

    /// The process-wide device. Throws when this Mac has no usable Metal device.
    public static func shared() throws -> RenderDevice { try result.get() }

    public let device: any MTLDevice
    public let queue: any MTLCommandQueue
    public let textures: TexturePool
    /// Bilinear, clamped to the edge. Bound at fragment sampler index 0 by `EffectContext`.
    public let linearSampler: any MTLSamplerState
    /// Nearest neighbour, clamped to the edge. Bound at fragment sampler index 1.
    public let nearestSampler: any MTLSamplerState

    private let lock = NSLock()
    private var libraries: [String: any MTLLibrary] = [:]
    private struct PipelineKey: Hashable {
        var vertex: String
        var fragment: String
        var source: String
        var format: MTLPixelFormat
        var sourceOver: Bool
        var additive: Bool

        // Source still participates in equality. Repeated lookups don't hash the entire library.
        func hash(into hasher: inout Hasher) {
            hasher.combine(vertex)
            hasher.combine(fragment)
            hasher.combine(format)
            hasher.combine(sourceOver)
            hasher.combine(additive)
        }
    }

    private var pipelines: [PipelineKey: any MTLRenderPipelineState] = [:]

    private init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw PhasmaError("This Mac has no Metal device.") }
        guard let queue = device.makeCommandQueue() else { throw PhasmaError("Couldn't create a Metal command queue.") }
        self.device = device
        self.queue = queue
        textures = TexturePool(device: device)
        func sampler(_ filter: MTLSamplerMinMagFilter) throws -> any MTLSamplerState {
            let descriptor = MTLSamplerDescriptor()
            descriptor.minFilter = filter
            descriptor.magFilter = filter
            descriptor.sAddressMode = .clampToEdge
            descriptor.tAddressMode = .clampToEdge
            guard let state = device.makeSamplerState(descriptor: descriptor) else { throw PhasmaError("Couldn't create a Metal sampler.") }
            return state
        }
        linearSampler = try sampler(.linear)
        nearestSampler = try sampler(.nearest)
    }

    /// A pipeline that runs one fragment function over the whole target (see `ShaderPrelude`).
    ///
    /// `source` is Metal Shading Language *without* the prelude: this prepends `ShaderPrelude.source`,
    /// compiles the result once and caches both the library and the pipeline. `fragment` is the name of
    /// a fragment function in `source` whose first parameter is `PhasmaVertex in [[stage_in]]`. Blending is off: the function's result
    /// replaces the target.
    public func pipeline(fragment: String, source: String, format: MTLPixelFormat = RenderDevice.workingFormat) throws -> any MTLRenderPipelineState {
        try renderPipeline(fragment: fragment, source: source, format: format, sourceOver: false)
    }

    func renderPipeline(fragment: String, source: String, format: MTLPixelFormat, sourceOver: Bool,
                        additive: Bool = false, vertex: String = "phasma_fullscreen_vertex") throws -> any MTLRenderPipelineState {
        let key = PipelineKey(vertex: vertex, fragment: fragment, source: source, format: format, sourceOver: sourceOver,
                              additive: additive)
        lock.lock()
        defer { lock.unlock() }
        if let cached = pipelines[key] { return cached }
        let library: any MTLLibrary
        if let cached = libraries[source] {
            library = cached
        } else {
            let options = VideoUniforms.compileOptions()
            do {
                library = try device.makeLibrary(source: ShaderPrelude.source + source, options: options)
            } catch {
                throw PhasmaError("Shader “\(fragment)” failed to compile: \(error)")
            }
            libraries[source] = library
        }
        guard let vertexFunction = library.makeFunction(name: vertex),
              let fragmentFunction = library.makeFunction(name: fragment) else {
            throw PhasmaError("Shader function “\(fragment)” is missing.")
        }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFunction
        descriptor.fragmentFunction = fragmentFunction
        let attachment = descriptor.colorAttachments[0]
        attachment?.pixelFormat = format
        if sourceOver || additive {
            attachment?.isBlendingEnabled = true
            attachment?.sourceRGBBlendFactor = .one
            attachment?.sourceAlphaBlendFactor = .one
            attachment?.destinationRGBBlendFactor = additive ? .one : .oneMinusSourceAlpha
            attachment?.destinationAlphaBlendFactor = additive ? .one : .oneMinusSourceAlpha
        }
        do {
            let state = try device.makeRenderPipelineState(descriptor: descriptor)
            pipelines[key] = state
            return state
        } catch {
            throw PhasmaError("Pipeline “\(fragment)” failed: \(error)")
        }
    }

    /// A texture that *is* a pixel buffer's plane (no copy): reading it reads the buffer, drawing into
    /// it fills the buffer. The buffer must be IOSurface-backed. Plane formats: `bgra8` → `.bgra8Unorm`;
    /// `rgba16Float` → `.rgba16Float`; `yuv8` → `.r8Unorm` (plane 0) and `.rg8Unorm` (plane 1);
    /// `yuv10` → `.r16Unorm` and `.rg16Unorm`.
    public func texture(for pixelBuffer: CVPixelBuffer, plane: Int = 0, format: MTLPixelFormat, renderTarget: Bool = false) throws -> any MTLTexture {
        try surfaceTexture(for: pixelBuffer, plane: plane, format: format,
                           usage: renderTarget ? [.shaderRead, .renderTarget] : .shaderRead)
    }

    func surfaceTexture(for pixelBuffer: CVPixelBuffer, plane: Int, format: MTLPixelFormat,
                        usage: MTLTextureUsage) throws -> any MTLTexture {
        guard let surface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() else {
            throw PhasmaError("A picture buffer isn't IOSurface-backed, so the GPU can't use it.")
        }
        let planar = CVPixelBufferIsPlanar(pixelBuffer)
        guard plane >= 0, planar ? plane < CVPixelBufferGetPlaneCount(pixelBuffer) : plane == 0 else {
            throw PhasmaError("The picture has no such plane.")
        }
        let width = planar ? CVPixelBufferGetWidthOfPlane(pixelBuffer, plane) : CVPixelBufferGetWidth(pixelBuffer)
        let height = planar ? CVPixelBufferGetHeightOfPlane(pixelBuffer, plane) : CVPixelBufferGetHeight(pixelBuffer)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = usage
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor, iosurface: surface, plane: plane) else {
            throw PhasmaError("Couldn't make a GPU texture for a \(width)×\(height) picture.")
        }
        return texture
    }

    /// A texture holding a `bgra8` or `rgba16Float` frame's picture, without copying it.
    /// (The Render workstream's compositor has its own path for YUV frames.)
    public func makeTexture(from frame: VideoFrame) throws -> any MTLTexture {
        switch frame.pixelFormat {
        case PixelFormats.bgra8: return try texture(for: frame.pixelBuffer, format: .bgra8Unorm)
        case PixelFormats.rgba16Float: return try texture(for: frame.pixelBuffer, format: .rgba16Float)
        default: throw PhasmaError("makeTexture(from:) takes BGRA or RGBA-float frames.")
        }
    }

    /// Runs `body` with a fresh context and returns what it drew as a new `bgra8` frame, waiting for
    /// the GPU so the frame's pixels are complete on return. The texture `body` returns is copied
    /// inside the same command buffer, while it is still alive.
    ///
    /// For tests, thumbnails and snapshots: "draw these effects on this picture and give me the
    /// pixels". Not for the playback path.
    public func renderFrame(size: PixelSize, renderScale: Double = 1, time: MediaTime = .zero,
                            _ body: (EffectContext) throws -> any MTLTexture) async throws -> VideoFrame {
        guard let commandBuffer = queue.makeCommandBuffer() else { throw PhasmaError("Couldn't start a GPU command buffer.") }
        let context = EffectContext(device: self, commandBuffer: commandBuffer, frameSize: size, renderScale: renderScale, time: time)
        let result = try body(context)
        let buffer = try PixelBuffers.make(size: PixelSize(width: result.width, height: result.height))
        let target = try texture(for: buffer, format: .bgra8Unorm, renderTarget: true)
        try context.draw(pipeline(fragment: "phasma_copy_fragment", source: "", format: .bgra8Unorm), inputs: [result], into: target)
        await context.commitAndWait()
        guard commandBuffer.status == .completed else { throw PhasmaError("The GPU couldn’t finish rendering the picture.") }
        return VideoFrame(pixelBuffer: buffer, time: time)
    }
}

/// Recycles intermediate textures so a frame allocates nothing once playback is under way. Thread-safe.
public final class TexturePool: @unchecked Sendable {
    private struct Key: Hashable {
        var width: Int
        var height: Int
        var format: UInt
    }

    private struct Idle {
        var key: Key
        var texture: any MTLTexture
        var bytes: Int
    }

    private let device: any MTLDevice
    private let lock = NSLock()
    // Oldest return first: all in-flight textures are pinned by their EffectContext.
    private var free: [Idle] = []
    private var freeBytes = 0
    private var made = 0
    private var budget = min(Int(ProcessInfo.processInfo.physicalMemory / 32), 512 << 20)
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))

    /// Idle textures kept beyond this many bytes are released (oldest sizes first).
    public var budgetBytes: Int {
        get { lock.withLock { budget } }
        set {
            lock.withLock {
                budget = max(0, newValue)
                evict(limit: budget)
            }
        }
    }

    var allocations: Int { lock.withLock { made } }
    var idleBytes: Int64 { lock.withLock { Int64(freeBytes) } }

    init(device: any MTLDevice) {
        self.device = device
        pressure.setEventHandler { [weak self] in self?.purge() }
        pressure.resume()
    }

    /// A texture of this size the caller may draw into and read. Its contents are undefined.
    public func borrow(width: Int, height: Int, format: MTLPixelFormat = RenderDevice.workingFormat) throws -> any MTLTexture {
        let key = Key(width: max(width, 1), height: max(height, 1), format: format.rawValue)
        if let texture = lock.withLock({ () -> (any MTLTexture)? in
            guard let index = free.lastIndex(where: { $0.key == key }) else { return nil }
            let entry = free.remove(at: index)
            freeBytes -= entry.bytes
            return entry.texture
        }) { return texture }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: key.width, height: key.height, mipmapped: false)
        descriptor.usage = [.shaderRead, .renderTarget]
        if format == RenderDevice.workingFormat { descriptor.usage.insert(.shaderWrite) }
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw PhasmaError("Couldn't allocate a \(key.width)×\(key.height) GPU texture.")
        }
        lock.withLock { made += 1 }
        return texture
    }

    /// Gives a borrowed texture back. Only when the GPU has finished every command that uses it.
    public func recycle(_ texture: any MTLTexture) {
        let key = Key(width: texture.width, height: texture.height, format: texture.pixelFormat.rawValue)
        let bytes = texture.allocatedSize
        lock.withLock {
            guard bytes <= budget else { return }
            evict(limit: budget - bytes)
            free.append(Idle(key: key, texture: texture, bytes: bytes))
            freeBytes += bytes
        }
    }

    /// Releases every idle texture (memory pressure, or the timeline's size changed).
    public func purge() {
        lock.withLock {
            free.removeAll(keepingCapacity: true)
            freeBytes = 0
        }
    }

    private func evict(limit: Int) {
        var count = 0
        while freeBytes > limit, count < free.count {
            freeBytes -= free[count].bytes
            count += 1
        }
        if count > 0 { free.removeFirst(count) }
    }


}

/// What an effect or transition draws with while one frame is being rendered: the command buffer, the
/// frame's geometry, and full-screen passes into pooled textures.
///
/// One context belongs to one frame on one thread. Textures returned by `run` live until the frame's
/// command buffer completes, then go back to the pool on their own: never keep one past the frame.
public final class EffectContext {
    public let device: RenderDevice
    public let commandBuffer: any MTLCommandBuffer
    var submissionActivity: Activity = .renderSubmission
    /// The size this frame is being rendered at, in pixels (the composition's size times `renderScale`).
    public let frameSize: PixelSize
    /// Rendered pixels per composition (or layer) pixel: 1 at full resolution, 0.5 at half, 0.25 at
    /// quarter. Multiply every pixel-based amount (blur radii, stroke widths, offsets) by it, so a
    /// frame looks the same at every preview resolution.
    public let renderScale: Double
    /// The composition time being rendered.
    public let time: MediaTime

    // Set by the compositor before it runs a layer's effects (see `LayerEffect`):

    /// The part of the layer's pixel space the effect's input texture covers, in layer pixels at
    /// scale 1. Its origin is negative when the picture was padded for effects that draw outside
    /// it. A point parameter `p` (layer pixels) is at `(p − layerRect.origin) / layerRect.size` in
    /// the texture's uv, and one layer pixel is `renderScale` texels.
    public var layerRect: Rect = .zero
    /// The layer's own clock (for effects that change with time).
    public var layerTime: MediaTime = .zero
    public var frameRate: FrameRate = .fps30
    /// Whether the current effect pass receives linear-light pixels.
    public internal(set) var usesLinearInput = false
    /// The size of the composition the layer is in, in composition pixels.
    public var compositionSize: PixelSize = PixelSize(width: 0, height: 0)

    private var borrowed: [any MTLTexture] = []
    private var reusable: [any MTLTexture] = []
    var texturePool: TexturePool
    private let pass = MTLRenderPassDescriptor()

    public init(device: RenderDevice, commandBuffer: any MTLCommandBuffer, frameSize: PixelSize, renderScale: Double, time: MediaTime) {
        self.device = device
        self.commandBuffer = commandBuffer
        self.frameSize = frameSize
        self.renderScale = renderScale
        self.time = time
        texturePool = device.textures
    }

    deinit {
        // An encode can throw before submission. Those textures were never in flight.
        for texture in borrowed + reusable { texturePool.recycle(texture) }
    }

    func inheritTextures(from child: EffectContext) {
        reusable.append(contentsOf: child.reusable)
        child.reusable.removeAll()
        borrowed.append(contentsOf: child.borrowed)
        child.borrowed.removeAll()
    }

    // Transfer ownership from the frame to a cache entry. The cache never returns it to the pool.
    func takeTexture(_ texture: any MTLTexture) -> Bool {
        guard let index = borrowed.firstIndex(where: { $0 === texture }) else { return false }
        borrowed.remove(at: index)
        return true
    }

    // An internal last-use marker. Metal's tracked hazards order reuse in this command buffer.
    func reuseTextureAfterEncoding(_ texture: any MTLTexture) {
        if let index = borrowed.firstIndex(where: { $0 === texture }) {
            reusable.append(borrowed.remove(at: index))
        }
    }

    /// A pooled working-format texture for this frame (contents undefined).
    public func makeTexture(width: Int, height: Int, format: MTLPixelFormat = RenderDevice.workingFormat) throws -> any MTLTexture {
        if let index = reusable.lastIndex(where: { $0.width == width && $0.height == height && $0.pixelFormat == format }) {
            let texture = reusable.remove(at: index)
            borrowed.append(texture)
            return texture
        }
        let texture = try texturePool.borrow(width: width, height: height, format: format)
        borrowed.append(texture)
        return texture
    }

    /// Runs a full-screen pass into a new pooled texture and returns it.
    ///
    /// `inputs` are bound at fragment texture indices 0, 1, …; the linear sampler at sampler index 0 and
    /// the nearest sampler at index 1; `uniforms` (a plain struct matching the shader's) at fragment
    /// buffer index 0. The output has the first input's size unless `width`/`height` say otherwise.
    public func run<Uniforms>(_ pipeline: any MTLRenderPipelineState, inputs: [any MTLTexture], uniforms: Uniforms,
                              width: Int? = nil, height: Int? = nil) throws -> any MTLTexture {
        let target = try makeTexture(width: width ?? inputs.first?.width ?? frameSize.width,
                                     height: height ?? inputs.first?.height ?? frameSize.height)
        try draw(pipeline, inputs: inputs, uniforms: uniforms, into: target)
        return target
    }

    public func run(_ pipeline: any MTLRenderPipelineState, inputs: [any MTLTexture], width: Int? = nil, height: Int? = nil) throws -> any MTLTexture {
        try run(pipeline, inputs: inputs, uniforms: (), width: width, height: height)
    }

    func renderPass(into texture: any MTLTexture, load: MTLLoadAction = .dontCare,
                    rasterSize: PixelSize? = nil) throws -> any MTLRenderCommandEncoder {
        let attachment = pass.colorAttachments[0]
        attachment?.texture = texture
        attachment?.loadAction = load
        attachment?.storeAction = .store
        if load == .clear { attachment?.clearColor = MTLClearColorMake(0, 0, 0, 0) }
        if let rasterSize {
            pass.renderTargetWidth = rasterSize.width
            pass.renderTargetHeight = rasterSize.height
        }
        defer {
            attachment?.texture = nil
            if rasterSize != nil {
                pass.renderTargetWidth = 0
                pass.renderTargetHeight = 0
            }
        }
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            throw PhasmaError("Couldn't start a GPU render pass.")
        }
        if let rasterSize {
            encoder.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(rasterSize.width),
                                            height: Double(rasterSize.height), znear: 0, zfar: 1))
        }
        encoder.setFragmentSamplerState(device.linearSampler, index: 0)
        return encoder
    }

    /// Runs a full-screen pass into `target`, replacing its contents. The pipeline's format must match.
    public func draw<Uniforms>(_ pipeline: any MTLRenderPipelineState, inputs: [any MTLTexture], uniforms: Uniforms,
                               into target: any MTLTexture) throws {
        let encoder = try renderPass(into: target)
        encoder.setRenderPipelineState(pipeline)
        for (index, texture) in inputs.enumerated() { encoder.setFragmentTexture(texture, index: index) }
        encoder.setFragmentSamplerState(device.nearestSampler, index: 1)
        encoder.uniforms(uniforms)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
    }

    public func draw(_ pipeline: any MTLRenderPipelineState, inputs: [any MTLTexture], into target: any MTLTexture) throws {
        try draw(pipeline, inputs: inputs, uniforms: (), into: target)
    }

    /// Commits the frame's command buffer. Pooled textures return to the pool when the GPU finishes.
    public func commit() {
        let pool = texturePool
        let textures = borrowed + reusable
        borrowed = []
        reusable = []
        commandBuffer.addCompletedHandler { _ in
            for texture in textures { pool.recycle(texture) }
        }
        ActivityCounters.record(submissionActivity)
        commandBuffer.commit()
    }

    /// Commits and suspends until the GPU has finished the frame, without blocking a thread.
    public func commitAndWait() async {
        let pool = texturePool
        let textures = borrowed + reusable
        borrowed = []
        reusable = []
        let commandBuffer = self.commandBuffer
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            commandBuffer.addCompletedHandler { _ in
                for texture in textures { pool.recycle(texture) }
                continuation.resume()
            }
            ActivityCounters.record(submissionActivity)
            commandBuffer.commit()
        }
    }
}

/// Metal source every effect and transition shader is compiled with (`RenderDevice.pipeline` prepends it).
public enum ShaderPrelude {
    public static let source = """
    #include <metal_stdlib>
    using namespace metal;

    // What every full-screen fragment function receives. uv (0,0) is the picture's top-left corner
    // and (1,1) its bottom-right, matching texture coordinates.
    struct PhasmaVertex {
        float4 position [[position]];
        float2 uv;
    };

    // One triangle that covers the whole target.
    vertex PhasmaVertex phasma_fullscreen_vertex(uint vid [[vertex_id]]) {
        float2 p = float2((vid << 1) & 2, vid & 2);
        PhasmaVertex out;
        out.position = float4(p * 2.0 - 1.0, 0.0, 1.0);
        out.uv = float2(p.x, 1.0 - p.y);
        return out;
    }

    // Pictures are premultiplied. Colour math wants straight values: unpremultiply, work, premultiply.
    static inline float4 phasma_unpremultiply(float4 c) { return c.a > 0.0 ? float4(c.rgb / c.a, c.a) : float4(0.0); }
    static inline float4 phasma_premultiply(float4 c) { return float4(c.rgb * c.a, c.a); }

    \(PrismSignalShader.source)
    static inline float3 phasma_expose(float3 c, float stops) {
        return phasma_from_linear(phasma_to_linear(c) * exp2(stops));
    }

    fragment float4 phasma_copy_fragment(PhasmaVertex in [[stage_in]], texture2d<float> source [[texture(0)]], sampler s [[sampler(0)]]) {
        return source.sample(s, in.uv);
    }

    """
}
