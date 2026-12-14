// OWNER: Timeline workstream. Encodes one canvas frame: the scene's four instance arrays go into one pooled
// buffer and draw in four instanced calls (shapes under, their text, shapes over, their text). Pipelines
// are compiled once per process on the shared `RenderDevice` (one device, one queue for the app). Adapted
// from Kinema's timeline renderer.
import AppKit
import Metal
import PhasmaRender
import simd

/// Everything one canvas frame draws, in device pixels. Arrays are kept between frames
/// (`removeAll(keepingCapacity:)`) so building a frame allocates nothing once the view has settled.
struct TimelineScene {
    var background = SIMD4<Float>(0, 0, 0, 1)
    var under: [ShapeInstance] = []
    var underText: [SpriteInstance] = []
    var over: [ShapeInstance] = []
    var overText: [SpriteInstance] = []

    mutating func reset(background: SIMD4<Float>) {
        self.background = background
        under.removeAll(keepingCapacity: true)
        underText.removeAll(keepingCapacity: true)
        over.removeAll(keepingCapacity: true)
        overText.removeAll(keepingCapacity: true)
    }

    var instanceCount: Int { under.count + underText.count + over.count + overText.count }
}

@MainActor
final class TimelineRenderer {
    static let pixelFormat: MTLPixelFormat = .bgra8Unorm

    let device: RenderDevice
    private let shapePipeline: any MTLRenderPipelineState
    private let labelPipeline: any MTLRenderPipelineState
    let labels: LabelAtlas
    private let buffers: BufferPool
    private var pressureSource: (any DispatchSourceMemoryPressure)?

    private static var sharedRenderer: TimelineRenderer?
    private static var failure: String?

    /// The process-wide renderer every timeline canvas draws with (one atlas, one set of pipelines).
    static func shared() -> TimelineRenderer? {
        if let sharedRenderer { return sharedRenderer }
        guard failure == nil else { return nil }
        do {
            let made = try TimelineRenderer(device: RenderDevice.shared())
            sharedRenderer = made
            return made
        } catch {
            failure = "\(error)"
            return nil
        }
    }

    init(device: RenderDevice) throws {
        self.device = device
        let mtl = device.device
        let library: any MTLLibrary
        do { library = try mtl.makeLibrary(source: TimelineShaders.source, options: nil) }
        catch { throw PhasmaErrorDescription("The timeline's shaders didn't compile: \(error.localizedDescription)") }
        func pipeline(_ vertex: String, _ fragment: String) throws -> any MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            guard let attachment = descriptor.colorAttachments[0] else { throw PhasmaErrorDescription("No colour attachment.") }
            attachment.pixelFormat = Self.pixelFormat
            attachment.isBlendingEnabled = true
            attachment.rgbBlendOperation = .add
            attachment.alphaBlendOperation = .add
            attachment.sourceRGBBlendFactor = .one
            attachment.sourceAlphaBlendFactor = .one
            attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
            attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try mtl.makeRenderPipelineState(descriptor: descriptor)
        }
        shapePipeline = try pipeline("timeline_shape_vertex", "timeline_shape_fragment")
        labelPipeline = try pipeline("timeline_sprite_vertex", "timeline_label_fragment")
        labels = LabelAtlas(device: mtl)
        buffers = BufferPool(device: mtl)
        // The atlas empties on memory pressure (AGENTS.md: every cache empties under pressure).
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.labels.reset() } }
        source.resume()
        pressureSource = source
    }

    /// Encodes `scene` into `target`. The pass overwrites every pixel (clear), so nothing is loaded.
    func encode(_ scene: TimelineScene, target: any MTLTexture, commandBuffer: any MTLCommandBuffer) {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let bg = scene.background
        pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(bg.x), green: Double(bg.y), blue: Double(bg.z), alpha: Double(bg.w))
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer { encoder.endEncoding() }

        var layout = BufferLayout()
        let underOffset = layout.reserve(ShapeInstance.self, scene.under.count)
        let underTextOffset = layout.reserve(SpriteInstance.self, scene.underText.count)
        let overOffset = layout.reserve(ShapeInstance.self, scene.over.count)
        let overTextOffset = layout.reserve(SpriteInstance.self, scene.overText.count)
        guard layout.length > 0, let buffer = buffers.take(minimumLength: layout.length) else { return }
        BufferLayout.write(scene.under, to: buffer, at: underOffset)
        BufferLayout.write(scene.underText, to: buffer, at: underTextOffset)
        BufferLayout.write(scene.over, to: buffer, at: overOffset)
        BufferLayout.write(scene.overText, to: buffer, at: overTextOffset)
        let pool = buffers
        nonisolated(unsafe) let used = buffer
        commandBuffer.addCompletedHandler { _ in pool.recycle(used) }

        var uniforms = TimelineUniforms(size: SIMD2(Float(target.width), Float(target.height)))
        let uniformLength = MemoryLayout<TimelineUniforms>.stride
        func shapes(_ count: Int, _ offset: Int) {
            guard count > 0 else { return }
            encoder.setRenderPipelineState(shapePipeline)
            encoder.setVertexBuffer(buffer, offset: offset, index: 0)
            encoder.setVertexBytes(&uniforms, length: uniformLength, index: 1)
            encoder.setFragmentBuffer(buffer, offset: offset, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        }
        func sprites(_ count: Int, _ offset: Int) {
            guard count > 0, let texture = labels.texture else { return }
            encoder.setRenderPipelineState(labelPipeline)
            encoder.setVertexBuffer(buffer, offset: offset, index: 0)
            encoder.setVertexBytes(&uniforms, length: uniformLength, index: 1)
            encoder.setFragmentBuffer(buffer, offset: offset, index: 0)
            encoder.setFragmentTexture(texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        }
        shapes(scene.under.count, underOffset)
        sprites(scene.underText.count, underTextOffset)
        shapes(scene.over.count, overOffset)
        sprites(scene.overText.count, overTextOffset)
    }

    /// A private render target for offscreen frames (tests, snapshots), readable from the CPU.
    func makeOffscreenTarget(width: Int, height: Int) -> (any MTLTexture)? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.pixelFormat, width: width, height: height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        return device.device.makeTexture(descriptor: descriptor)
    }

    /// The pixels of a finished `.bgra8Unorm` shared texture as an sRGB image.
    static func image(from texture: any MTLTexture) -> CGImage? {
        let width = texture.width, height = texture.height
        let bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        bytes.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            texture.getBytes(base, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

struct PhasmaErrorDescription: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// Offsets of each array in the frame's one buffer (256-byte aligned, as Metal wants for buffer offsets).
struct BufferLayout {
    private(set) var length = 0

    mutating func reserve<T>(_ type: T.Type, _ count: Int) -> Int {
        let offset = (length + 255) & ~255
        length = offset + MemoryLayout<T>.stride * count
        return offset
    }

    static func write<T>(_ values: [T], to buffer: any MTLBuffer, at offset: Int) {
        guard !values.isEmpty else { return }
        values.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            (buffer.contents() + offset).copyMemory(from: base, byteCount: bytes.count)
        }
    }
}

/// Reuses shared-storage buffers between frames; a buffer returns when the GPU finishes with it.
/// `@unchecked Sendable`: `idle` is guarded by `lock` (`recycle` runs on Metal's completion thread).
nonisolated final class BufferPool: @unchecked Sendable {
    private let lock = NSLock()
    private var idle: [any MTLBuffer] = []
    private let device: any MTLDevice

    init(device: any MTLDevice) { self.device = device }

    func take(minimumLength: Int) -> (any MTLBuffer)? {
        let reused: (any MTLBuffer)? = lock.withLock {
            guard let index = idle.firstIndex(where: { $0.length >= minimumLength }) else { return nil }
            return idle.remove(at: index)
        }
        if let reused { return reused }
        // Round up so a slowly growing scene doesn't allocate every frame.
        let length = max(64 << 10, Int(1) << (Int.bitWidth - (minimumLength - 1).leadingZeroBitCount))
        return device.makeBuffer(length: length, options: [.storageModeShared, .cpuCacheModeWriteCombined])
    }

    func recycle(_ buffer: any MTLBuffer) {
        lock.withLock { if idle.count < 6 { idle.append(buffer) } }
    }
}
