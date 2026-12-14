import Metal
import PhasmaCore
import simd

extension EffectContext {
    func clear(_ target: any MTLTexture) throws {
        try renderPass(into: target, load: .clear).endEncoding()
    }

    func texture(_ size: PixelSize, format: MTLPixelFormat = RenderDevice.workingFormat) throws -> any MTLTexture {
        guard size.isMetalSize else { throw PhasmaError("A render texture has an invalid size.") }
        return try makeTexture(width: size.width, height: size.height, format: format)
    }

    func pipeline(_ fragment: String, format: MTLPixelFormat = RenderDevice.workingFormat,
                  over: Bool = false, additive: Bool = false) throws -> any MTLRenderPipelineState {
        try device.renderPipeline(fragment: fragment, source: LayerShaders.source, format: format,
                                  sourceOver: over, additive: additive)
    }

    func bind<T>(_ array: [T], to encoder: any MTLRenderCommandEncoder, index: Int) throws {
        try array.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress, bytes.count > 0 else { return }
            if bytes.count <= 4096 {
                encoder.setFragmentBytes(base, length: bytes.count, index: index)
            } else {
                guard let buffer = device.device.makeBuffer(bytes: base, length: bytes.count, options: .storageModeShared) else {
                    throw PhasmaError("Couldn't allocate GPU geometry storage.")
                }
                encoder.setFragmentBuffer(buffer, offset: 0, index: index)
            }
        }
    }
}

/// Metal validates the whole constant argument, including trailing alignment padding. Swift's
/// withUnsafeBytes(of:) exposes only the initialized fields, so pad the upload when needed.
func withMetalUniforms<T>(_ value: T, _ body: (UnsafeRawPointer, Int) -> Void) {
    withUnsafeBytes(of: value) { bytes in
        guard let base = bytes.baseAddress, !bytes.isEmpty else { return }
        let stride = MemoryLayout<T>.stride
        if stride == bytes.count {
            body(base, stride)
        } else {
            withUnsafeTemporaryAllocation(byteCount: stride, alignment: MemoryLayout<T>.alignment) { padded in
                guard let start = padded.baseAddress else { return }
                padded.initializeMemory(as: UInt8.self, repeating: 0)
                padded.copyMemory(from: bytes)
                body(start, stride)
            }
        }
    }
}

extension MTLRenderCommandEncoder {
    func uniforms<T>(_ value: T, index: Int = 0) {
        withMetalUniforms(value) { setFragmentBytes($0, length: $1, index: index) }
    }

    func fullscreen() { drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3) }

    // Use Metal's inline upload space even for long runs, keeping all draws in the same pass.
    func drawQuadInstances<T>(_ values: [T], fragmentBuffer: Int? = nil, timings: RasterTimings? = nil) {
        let stride = MemoryLayout<T>.stride
        let perDraw = 4096 / stride
        values.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            for first in Swift.stride(from: 0, to: values.count, by: perDraw) {
                let count = min(perDraw, values.count - first)
                let data = base.advanced(by: first * stride)
                let upload = timings == nil ? 0 : RasterTimings.now()
                setVertexBytes(data, length: count * stride, index: 1)
                if let fragmentBuffer { setFragmentBytes(data, length: count * stride, index: fragmentBuffer) }
                timings?.add(\.upload, since: upload)
                drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
            }
        }
    }
}

extension EffectContext {
    func drawRaster<Uniforms>(_ pipeline: any MTLRenderPipelineState, inputs: [any MTLTexture],
                              uniforms: Uniforms, into target: any MTLTexture, extent: PixelSize) throws {
        let full = extent.width == target.width && extent.height == target.height
        let encoder = try renderPass(into: target, rasterSize: full ? nil : extent)
        encoder.setRenderPipelineState(pipeline)
        for (index, texture) in inputs.enumerated() { encoder.setFragmentTexture(texture, index: index) }
        encoder.uniforms(uniforms)
        encoder.fullscreen()
        encoder.endEncoding()
    }
}

struct LayerPlacement {
    struct Uniforms {
        var x, y, w, color, matteRect: SIMD4<Float>
        var rasterSize: SIMD2<Float>
        var opacity: Float
        var solid, filter, matte, mode, preserve: UInt32
    }

    let texture: (any MTLTexture)?
    let matte: (any MTLTexture)?
    var uniforms: Uniforms
    let bounds: Rect

    init?(picture: LayerPicture, transform: PictureTransform, opacity: Double, clippedTo limit: Rect,
          matte: PlannedMatte? = nil, provider: IsolatedPicture? = nil,
          mode: BlendMode = .normal, preservesTransparency: Bool = false, context: EffectContext) throws {
        guard transform.isInvertible, !picture.rect.isEmpty else { return nil }
        bounds = transform.bounds(picture.rect, clippedTo: limit)
        // Stencil modes still affect the backdrop outside their own bounds.
        guard !bounds.isEmpty || mode == .stencilAlpha || mode == .stencilLuma else { return nil }
        let inv = transform.inverseUV(of: picture.rect)
        func row(_ i: Int) -> SIMD4<Float> { SIMD4(Float(inv[0][i]), Float(inv[1][i]), Float(inv[2][i]), 0) }
        let projected = transform.density(in: picture.rect) * Vec2(picture.rect.width, picture.rect.height)
        let raster: (any MTLTexture)?
        var logical = SIMD2<Float>.zero
        if let t = picture.texture {
            let extent = picture.rasterSize ?? PixelSize(width: t.width, height: t.height)
            let desired = PixelSize(width: Int(max(1, min(Double(extent.width), ceil(projected.x)))),
                                    height: Int(max(1, min(Double(extent.height), ceil(projected.y)))))
            raster = try context.reduce(t, toward: desired, limit: 2, rasterSize: picture.rasterSize)
            if raster === t, let size = picture.rasterSize { logical = SIMD2(Float(size.width), Float(size.height)) }
        } else {
            raster = nil
        }
        texture = raster
        self.matte = provider?.texture
        var flags: UInt32 = 0
        if let matte {
            flags = 8 | (matte.channel == .luma ? 1 : 0) | (matte.isInverted ? 2 : 0) | (provider == nil ? 0 : 4)
        }
        let cubic = raster.map {
            projected.x > (logical.x > 0 ? Double(logical.x) : Double($0.width)) * 1.001 ||
            projected.y > (logical.y > 0 ? Double(logical.y) : Double($0.height)) * 1.001
        } ?? false
        uniforms = Uniforms(x: row(0), y: row(1), w: row(2), color: picture.solid,
                            matteRect: provider?.rect.renderVector ?? .zero, rasterSize: logical, opacity: Float(min(1, opacity)),
                            solid: texture == nil ? 1 : 0, filter: transform.isProjective ? 2 : cubic ? 1 : 0, matte: flags,
                            mode: Self.blendIndex[mode] ?? 0, preserve: preservesTransparency ? 1 : 0)
    }

    func bind(to encoder: any MTLRenderCommandEncoder, dummy: any MTLTexture) {
        encoder.setFragmentTexture(texture ?? dummy, index: 0)
        encoder.setFragmentTexture(matte ?? dummy, index: 1)
        encoder.uniforms(uniforms)
    }

    private static let blendIndex = Dictionary(uniqueKeysWithValues: BlendMode.allCases.enumerated().map { ($0.element, UInt32($0.offset)) })
}

struct IsolatedPicture {
    let texture: any MTLTexture
    /// Integer bounds in the current composition raster, expressed as x, y, width, height.
    let rect: Rect
}

/// A fixed-function pass per normal run and two alternating targets for backdrop-reading draws.
/// Foregrounds are prepared before a run opens its render encoder.
final class LayerStack {
    let context: EffectContext
    let grid: RasterGrid
    let dummy: any MTLTexture
    private let storage: PixelSize?
    private var front: (any MTLTexture)?
    private var immutableFront = false
    private var spare: (any MTLTexture)?
    private enum Draw {
        case layer(LayerPlacement)
        case tiles([PackedBlur.Quad], any MTLTexture)
    }
    private var run: [Draw] = []

    init(context: EffectContext, grid: RasterGrid, dummy: any MTLTexture, storage: PixelSize? = nil) {
        self.context = context
        self.grid = grid
        self.dummy = dummy
        self.storage = storage
    }

    func append(_ placement: LayerPlacement) throws {
        if placement.uniforms.mode == 0 && placement.uniforms.preserve == 0 {
            run.append(.layer(placement))
        } else {
            let backdrop = try picture()
            let destination = try nextTarget()
            let pipeline = try context.pipeline("phasma_place_blend")
            let encoder = try context.renderPass(into: destination, rasterSize: storage == nil ? nil : grid.size)
            placement.bind(to: encoder, dummy: dummy)
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentTexture(backdrop, index: 2)
            encoder.fullscreen()
            encoder.endEncoding()
        }
    }

    func append(_ quads: [PackedBlur.Quad], from page: any MTLTexture) {
        run.append(.tiles(quads, page))
    }

    func adjust(_ placement: LayerPlacement, filtered: any MTLTexture, padding: SIMD2<Int32>) throws {
        let backdrop = try picture()
        let destination = try nextTarget()
        let pipeline = try context.pipeline("phasma_adjustment")
        let encoder = try context.renderPass(into: destination)
        placement.bind(to: encoder, dummy: dummy)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(backdrop, index: 2)
        encoder.setFragmentTexture(filtered, index: 3)
        encoder.uniforms(padding, index: 1)
        encoder.fullscreen()
        encoder.endEncoding()
    }

    func seed(_ texture: any MTLTexture) {
        front = texture
        immutableFront = true
    }

    func freezeFront() { immutableFront = true }

    /// Flushes the current batch. The texture is valid until the next stack mutation.
    func picture() throws -> any MTLTexture {
        let original = front
        let originalIsImmutable = immutableFront
        let needsCopy = originalIsImmutable && !run.isEmpty
        let load: MTLLoadAction = original == nil ? .clear : needsCopy ? .dontCare : .load
        if front == nil || needsCopy { _ = try nextTarget() }
        guard let target = front else { throw PhasmaError("Couldn't allocate a composition texture.") }
        if !run.isEmpty {
            let pipeline = try context.pipeline("phasma_place_over", over: true)
            let copy = try needsCopy ? context.device.pipeline(fragment: "phasma_copy_fragment", source: "") : nil
            let encoder = try context.renderPass(into: target, load: load, rasterSize: storage == nil ? nil : grid.size)
            if let copy, let original {
                encoder.setRenderPipelineState(copy)
                encoder.setFragmentTexture(original, index: 0)
                encoder.fullscreen()
            }
            let full = MTLScissorRect(x: 0, y: 0, width: grid.size.width, height: grid.size.height)
            var usingPlacementPipeline = false
            for draw in run {
                switch draw {
                case .layer(let placement):
                    guard let scissor = placement.bounds.scissor(in: grid.size) else { continue }
                    if !usingPlacementPipeline { encoder.setRenderPipelineState(pipeline) }
                    usingPlacementPipeline = true
                    encoder.setScissorRect(scissor)
                    placement.bind(to: encoder, dummy: dummy)
                    encoder.fullscreen()
                case .tiles(let quads, let page):
                    encoder.setScissorRect(full)
                    try PackedBlur.place(quads, texture: page, into: encoder, size: grid.size, device: context.device)
                    usingPlacementPipeline = false
                }
            }
            encoder.endEncoding()
            run.removeAll(keepingCapacity: true)
        } else if load == .clear {
            try context.clear(target)
        }
        return target
    }

    func releaseSpare() {
        if let spare {
            context.reuseTextureAfterEncoding(spare)
            self.spare = nil
        }
    }

    private func nextTarget() throws -> any MTLTexture {
        let target = try spare ?? context.texture(storage ?? grid.size)
        spare = immutableFront ? nil : front
        front = target
        immutableFront = false
        return target
    }
}
