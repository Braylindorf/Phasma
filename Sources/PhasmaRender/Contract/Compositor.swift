// OWNER: lead (contract). The public API and its documented meaning are fixed.
import CoreVideo
import Foundation
import Metal
import PhasmaCore

public struct RenderOptions: Hashable, Sendable {
    /// False = a `bgra8` frame (display, 8-bit export). True = an `rgba16Float` frame, for exports
    /// whose codec keeps more than 8 bits.
    public var highPrecision: Bool
    /// Nil = the frame keeps its transparency (the viewer, alpha exports, nested use). A colour =
    /// the frame is composited over it and comes out fully opaque (exports without alpha).
    public var background: RGBAColor?

    public init(highPrecision: Bool = false, background: RGBAColor? = nil) {
        self.highPrecision = highPrecision
        self.background = background
    }
}

/// How much the compositor is holding, for the Settings window and the memory ledger.
public struct RenderCacheUsage: Hashable, Sendable {
    /// Cached layer pictures and other reusable GPU textures, in bytes.
    public var layerCacheBytes: Int64
    /// Idle pooled textures, in bytes.
    public var poolBytes: Int64

    public init(layerCacheBytes: Int64 = 0, poolBytes: Int64 = 0) {
        self.layerCacheBytes = layerCacheBytes
        self.poolBytes = poolBytes
    }
}

/// Draws frames: turns a `FramePlan` and the decoded pictures it needs into one finished picture.
///
/// One compositor serves the whole app. `render` may be called from any thread and calls may overlap
/// (a viewer scrubbing while the RAM preview fills and an export runs).
///
/// The compositor keeps a **layer cache**: a layer's picture after masks and effects, keyed by its
/// sample's `contentKey` and raster scale, so a layer that only moves, fades or doesn't change at all
/// is not rasterised or filtered again. Content keys are the only thing it trusts for a hit.
public final class Compositor: @unchecked Sendable {
    // Immutable handles to independently synchronized services.
    private let device: RenderDevice
    private let textures: TexturePool
    private let outputs = OutputPools()
    private let cache = LayerPictureCache()
    private let atlas = CoverageAtlas()
    private let admission = RenderAdmission()

    public init() throws {
        device = try RenderDevice.shared()
        textures = device.textures
    }

    // Allocation checks can isolate the idle pool while still sharing the production Metal queue.
    init(textures: TexturePool) throws {
        device = try RenderDevice.shared()
        self.textures = textures
    }

    /// Compiles the built-in render, effect and viewer pipelines off the caller's actor, so the first
    /// frame doesn't wait for shaders.
    public func warmUp() async throws {
        try await Task.detached(priority: .userInitiated) { [device] in
            try Self.preparePipelines(device)
        }.value
    }

    /// Renders `plan`. `sources` holds a decoded frame for each of `plan.mediaRequests`; a layer
    /// whose frame is missing is left out rather than failing the frame.
    ///
    /// The returned frame is new, IOSurface-backed, `plan.outputSize` pixels, premultiplied,
    /// **transparent where no layer draws** unless `options.background` is set (the composition's
    /// background colour is not part of the plan's picture: the viewer shows it behind the frame and
    /// opaque exports pass it as `options.background`), tagged Rec. 709, with
    /// `time == plan.time`. Its pixels are complete when this returns: the call suspends, without
    /// blocking a thread, until the GPU has finished.
    public func render(_ plan: FramePlan, sources: SourceFrames, options: RenderOptions = RenderOptions()) async throws -> VideoFrame {
        try await measuredRender(plan, sources: sources, options: options).frame
    }

    /// What the caches hold right now.
    public var cacheUsage: RenderCacheUsage {
        RenderCacheUsage(layerCacheBytes: cache.usage + atlas.usage, poolBytes: textures.idleBytes)
    }

    /// Caps the layer cache. Nil (the default) = chosen from physical memory. Lowering it evicts at once.
    public func setLayerCacheBudget(bytes: Int64?) { cache.setBudget(bytes) }

    /// Empties the layer cache and the texture pool (memory pressure, or the person asked).
    public func purgeCaches() {
        PrismInput.purge()
        cache.purge()
        atlas.purge()
        textures.purge()
    }

    func purgeCoverageAtlas() { atlas.purge() }

    var coverageAtlasPageAllocations: Int { atlas.allocations }

    /// Draws directly into IOSurface-backed, video-range 4:2:0 planes for the movie writer.
    /// The caller can pass a compatible buffer from the encoder's pool, or use the compositor pool.
    package func renderYUV(_ plan: FramePlan, sources: SourceFrames, tenBit: Bool,
                           background: RGBAColor = .black, into buffer: CVPixelBuffer? = nil) async throws -> VideoFrame {
        try await measuredRender(plan, sources: sources, options: RenderOptions(background: background),
                                 format: tenBit ? PixelFormats.yuv10 : PixelFormats.yuv8,
                                 destination: buffer.map(DeliveryBuffer.init)).frame
    }

    // Core Video buffers are immutable across threads except for the destination explicitly leased
    // to this draw. The only writer is this call's Metal command buffer, completed before return.
    private struct DeliveryBuffer: @unchecked Sendable { let buffer: CVPixelBuffer }

    struct Measurement {
        var frame: VideoFrame
        var encodeMilliseconds: Double
        var gpuMilliseconds: Double
        var counts: FrameEncoder.Counts
        var raster: RasterTimings.Totals
        var atlasHits: Int
        var atlasMisses: Int
    }

    @concurrent
    func measuredRender(_ plan: FramePlan, sources: SourceFrames, options: RenderOptions = RenderOptions()) async throws -> Measurement {
        try await measuredRender(plan, sources: sources, options: options,
                                 format: options.highPrecision ? PixelFormats.rgba16Float : PixelFormats.bgra8, destination: nil)
    }

    @concurrent
    private func measuredRender(_ plan: FramePlan, sources: SourceFrames, options: RenderOptions,
                                format: OSType, destination: DeliveryBuffer?) async throws -> Measurement {
        try Task.checkCancellation()
        await admission.enter(urgent: plan.request.intent == .interactive)
        do {
            try Task.checkCancellation()
            let result = try await renderAdmitted(plan, sources: sources, options: options, format: format, destination: destination)
            await admission.leave()
            return result
        } catch {
            await admission.leave()
            throw error
        }
    }

    private func renderAdmitted(_ plan: FramePlan, sources: SourceFrames, options: RenderOptions,
                                format: OSType, destination: DeliveryBuffer?) async throws -> Measurement {
        let start = DispatchTime.now().uptimeNanoseconds
        guard plan.request.scale.isFinite, plan.request.scale > 0, plan.request.scale <= 16_384,
              plan.size.isMetalSize, plan.outputSize.isMetalSize else {
            throw PhasmaError("The requested render size is invalid.")
        }
        let size = plan.outputSize
        let planar = format == PixelFormats.yuv8 || format == PixelFormats.yuv10
        if planar && (!size.width.isMultiple(of: 2) || !size.height.isMultiple(of: 2)) {
            throw PhasmaError("Video-range 4:2:0 output needs even picture dimensions.")
        }
        let buffer = try destination?.buffer ?? outputs.make(size: size, format: format)
        guard CVPixelBufferGetWidth(buffer) == size.width, CVPixelBufferGetHeight(buffer) == size.height,
              CVPixelBufferGetPixelFormatType(buffer) == format else {
            throw PhasmaError("The encoder buffer does not match the requested picture.")
        }
        guard let command = device.queue.makeCommandBuffer() else { throw PhasmaError("Couldn't start a GPU command buffer.") }
        command.label = "Phasma frame"
        let context = EffectContext(device: device, commandBuffer: command, frameSize: size,
                                    renderScale: plan.request.scale, time: plan.time)
        context.texturePool = textures
        let encoder = try FrameEncoder(context: context, sources: sources, cache: cache, atlas: atlas)
        let picture = try encoder.encode(plan)
        var background = options.background?.renderVector ?? .zero
        background.w = options.background == nil ? 0 : 1
        if plan.blendDomain == .linear { background = WorkingColor.light(background) }
        let grid = RasterGrid(size: size, scale: plan.request.scale)
        let region = plan.request.region.map(grid.pixelRect) ?? size.renderRect
        let delivery = DeliveryUniforms(background: background, region: region.renderEdges,
                                        dither: format == PixelFormats.bgra8 ? 1 : 0, linear: plan.blendDomain == .linear ? 1 : 0)
        if planar {
            try DeliveryPlanes.encode(picture, into: buffer, tenBit: format == PixelFormats.yuv10, delivery: delivery, in: context)
        } else {
            let targetFormat: MTLPixelFormat = format == PixelFormats.bgra8 ? .bgra8Unorm : .rgba16Float
            let target = try device.texture(for: buffer, format: targetFormat, renderTarget: true)
            try context.draw(context.pipeline("phasma_deliver", format: targetFormat),
                             inputs: [picture], uniforms: delivery, into: target)
        }
        let encodeEnd = DispatchTime.now().uptimeNanoseconds
        await context.commitAndWait()
        guard command.status == .completed else {
            let detail = command.error.map { " \($0.localizedDescription)" } ?? ""
            throw PhasmaError("The GPU couldn’t finish rendering the picture.\(detail)")
        }
        encoder.publish()
        if destination != nil { try OutputPools.tagRec709(buffer) }
        return Measurement(frame: VideoFrame(pixelBuffer: buffer, time: plan.time),
                           encodeMilliseconds: Double(encodeEnd - start) / 1e6,
                           gpuMilliseconds: (command.gpuEndTime - command.gpuStartTime) * 1e3,
                           counts: encoder.counts, raster: encoder.rasterTimings?.totals ?? .init(),
                           atlasHits: encoder.coverage.hits, atlasMisses: encoder.coverage.misses)
    }

    private static func preparePipelines(_ device: RenderDevice) throws {
        try ViewerDrawing.warmUp(device)
        try ViewerPixel.warmUp(device)
        _ = try device.pipeline(fragment: "phasma_copy_fragment", source: "")
        try PathRasterizer.warmUp(device)
        try DeliveryPlanes.warmUp()
        _ = try LayerEffects.warmUp(on: device)
        let format = RenderDevice.workingFormat
        for fragment in ["phasma_source", "phasma_source_mix", "phasma_picture_mix", "phasma_area", "phasma_place_over", "phasma_place_blend",
                         "phasma_adjustment", "phasma_transfer", "phasma_deliver", "phasma_weighted", "phasma_insert"] {
            _ = try device.pipeline(fragment: fragment, source: LayerShaders.source)
        }
        _ = try device.renderPipeline(fragment: "phasma_place_over", source: LayerShaders.source, format: format, sourceOver: true)
        _ = try device.renderPipeline(fragment: "phasma_weighted", source: LayerShaders.source, format: format, sourceOver: false, additive: true)
        _ = try device.pipeline(fragment: "phasma_deliver", source: LayerShaders.source, format: .bgra8Unorm)

        // Effects compile pipelines lazily in render(). Encode their descriptor defaults into
        // an unsubmitted scratch command buffer so no picture or GPU work survives warm-up.
        guard let command = device.queue.makeCommandBuffer() else { throw PhasmaError("Couldn't start an effect warm-up buffer.") }
        let size = PixelSize(width: 32, height: 32)
        let context = EffectContext(device: device, commandBuffer: command, frameSize: size, renderScale: 1, time: .zero)
        context.layerRect = size.renderRect
        context.compositionSize = size
        let picture = try context.texture(size)
        for effect in LayerEffects.all {
            let params = Dictionary(uniqueKeysWithValues: effect.descriptor.parameters.map { ($0.id, $0.defaultValue) })
            _ = try effect.render(picture, params: params, in: context)
        }
    }
}
