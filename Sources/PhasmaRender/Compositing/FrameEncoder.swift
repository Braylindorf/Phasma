import Foundation
import Metal
import PhasmaCore
import simd

/// Admission hints for one source conversion. Neither case changes the picture's content key.
package enum PreviewSourceRetention: Sendable {
    case transient(MediaFrameRequest)
    case nearby(MediaFrameRequest)
}

package struct PreviewRenderResult: Sendable {
    package let frame: VideoFrame
    package let layerCacheAdmissions: Int
    package let layerCacheEvictions: Int
    package let admissionMS: Double
    package let encodeMS: Double
    package let gpuMS: Double
}

/// The compositor's admission is serial, independently of the engine's render gate.
private final class PreviewAdmissionMark: @unchecked Sendable {
    @TaskLocal static var current: PreviewAdmissionMark?
    private let lock = NSLock()
    private let requestedAt: UInt64
    private var delay = 0.0

    init(requestedAt: UInt64) { self.requestedAt = requestedAt }
    var delayMS: Double { lock.withLock { delay } }
    func admitted() {
        lock.withLock { delay = Double(DispatchTime.now().uptimeNanoseconds - requestedAt) / 1e6 }
    }
}

extension Compositor {
    /// Render a preview through the normal compositor with an optional source retention hint.
    /// The hint changes cache admission only; colour conversion, sampling and delivery stay identical.
    package func renderPreview(_ plan: FramePlan, sources: SourceFrames, sourceRetention: PreviewSourceRetention?,
                               requestedAt: UInt64? = nil, isBeforeDeadline: (@Sendable () -> Bool)? = nil) async throws -> PreviewRenderResult {
        let mark = requestedAt.map(PreviewAdmissionMark.init)
        let result = try await PreviewAdmissionMark.$current.withValue(mark) {
            try await FrameEncoder.$isBeforeDeadline.withValue(isBeforeDeadline) {
                try await FrameEncoder.$sourceRetention.withValue(sourceRetention) {
                    try await measuredRender(plan, sources: sources)
                }
            }
        }
        return PreviewRenderResult(frame: result.frame, layerCacheAdmissions: result.counts.cacheAdmissions,
                                   layerCacheEvictions: result.counts.cacheEvictions, admissionMS: mark?.delayMS ?? 0,
                                   encodeMS: result.encodeMilliseconds, gpuMS: result.gpuMilliseconds)
    }
}

/// One command buffer's render transaction. Only valid while encoding on its caller's executor.
final class FrameEncoder {
    @TaskLocal static var isBeforeDeadline: (@Sendable () -> Bool)?
    @TaskLocal static var sourceRetention: PreviewSourceRetention?
    @TaskLocal static var usesPackedBlur = true
    @TaskLocal static var usesPooledVectorBacking = true
    @TaskLocal static var usesShutterPair = true

    struct Counts {
        var layers = 0
        var vectors = 0
        var media = 0
        var effects = 0
        var adjustments = 0
        var cacheHits = 0
        var cacheAdmissions = 0
        var cacheEvictions = 0
        var shutterStacks = 0
        var shutterPairs = 0
        var isolatedShutters = 0
        var glyphBlurPasses = 0
    }

    let root: EffectContext
    let sources: SourceFrames
    let cache: LayerPictureCache
    let coverage: FrameCoverage
    let rasterTimings = RasterTimings.enabled ? RasterTimings() : nil
    let dummy: any MTLTexture
    private(set) var counts = Counts()
    private var staged: [LayerCacheKey: LayerPicture] = [:]
    private var published: [(LayerCacheKey, LayerPicture)] = []
    let epoch: UInt64

    init(context: EffectContext, sources: SourceFrames, cache: LayerPictureCache, atlas: CoverageAtlas) throws {
        if Self.isBeforeDeadline?() == false { throw CancellationError() }
        PreviewAdmissionMark.current?.admitted()
        root = context
        self.sources = sources
        self.cache = cache
        coverage = FrameCoverage(atlas: atlas)
        epoch = cache.epoch
        dummy = try context.makeTexture(width: 1, height: 1)
    }

    func publish() {
        (counts.cacheAdmissions, counts.cacheEvictions) = cache.publish(published, epoch: epoch)
        coverage.publish()
    }

    func encode(_ plan: FramePlan, at shutterIndex: Int? = nil) throws -> any MTLTexture {
        guard plan.request.scale.isFinite, plan.request.scale > 0, plan.request.scale <= 16_384,
              plan.size.isMetalSize, plan.outputSize.isMetalSize else {
            throw PhasmaError("The requested render size is invalid.")
        }
        let grid = RasterGrid(size: plan.outputSize, scale: plan.request.scale)
        let compositor = CompositionEncoder(frame: self, plan: plan, grid: grid)
        return try compositor.encode(at: shutterIndex)
    }

    func lookup(_ key: LayerCacheKey) -> LayerPicture? {
        guard let picture = staged[key] ?? cache.picture(for: key) else { return nil }
        counts.cacheHits += 1
        return picture
    }

    @discardableResult
    func store(_ picture: LayerPicture, for key: LayerCacheKey) -> Bool {
        // Never retain a foreign (IOSurface-backed) decoder texture in the layer ledger.
        guard let texture = picture.texture, texture.storageMode == .private,
              cache.mayStore(cost: Int64(texture.allocatedSize)),
              root.takeTexture(texture) else { return false }
        published.append((key, picture))
        staged[key] = picture
        return true
    }

    func cached(_ key: LayerCacheKey, allowed: Bool = true, persist: Bool = true,
                vectorSlot: LayerPictureCache.VectorSlot? = nil, make: () throws -> LayerPicture) throws -> LayerPicture {
        guard key.content != .empty, allowed else { return try make() }
        if let picture = lookup(key) { return picture }
        let picture = try make()
        let admit = persist && (vectorSlot.map { cache.admitVector(key, in: $0) } ?? true)
        if !admit || !store(picture, for: key) { staged[key] = picture }
        return picture
    }

    func makeContext(grid: RasterGrid, plan: FramePlan, time: MediaTime, layerTime: MediaTime) -> EffectContext {
        let ctx = EffectContext(device: root.device, commandBuffer: root.commandBuffer, frameSize: grid.size,
                                renderScale: grid.scale, time: time)
        ctx.texturePool = root.texturePool
        ctx.layerRect = grid.rect
        ctx.layerTime = layerTime
        ctx.frameRate = plan.frameRate
        ctx.compositionSize = plan.size
        return ctx
    }

    func recordLayer() { counts.layers += 1 }
    func recordVector() { counts.vectors += 1 }
    func recordSource() { counts.media += 1 }
    func recordEffect() { counts.effects += 1 }
    func recordAdjustment() { counts.adjustments += 1 }
    func recordShutterStack() { counts.shutterStacks += 1 }
    func recordShutterPair() { counts.shutterPairs += 1 }
    func recordIsolatedShutter() { counts.isolatedShutters += 1 }
    func recordGlyphBlurPass() { counts.glyphBlurPasses += 1 }
}

private final class CompositionEncoder {
    private enum ShutterDraw: Sendable {
        case unbatched(DrawList)
        case solid(DrawList, PathRasterizer.PreparedSolidRun)
        case packed(DrawList, PackedBlur.Layout, FrameCoverage.PreparedScratch)

        var list: DrawList {
            switch self {
            case .unbatched(let list), .solid(let list, _), .packed(let list, _, _): list
            }
        }
    }

    private struct EffectPass {
        let effect: any LayerEffect
        let params: [String: PropertyValue]
        let inputs: [String: Int]

        static func list(_ planned: [PlannedEffect], layers: [PlannedLayer]) -> [Self] {
            planned.compactMap { pass in
                guard let effect = LayerEffects.effect(for: pass.typeID) else { return nil }
                var params = pass.params
                if let mapped = effect as? any LayerInputEffect {
                    let key = mapped.inputParameterID
                    guard let index = pass.layerInputs[key], layers.indices.contains(index) else { return nil }
                    params[key] = .layer(layers[index].layerID)
                }
                guard !effect.isIdentity(params) else { return nil }
                return Self(effect: effect, params: params, inputs: pass.layerInputs)
            }
        }

        static func padding(_ passes: [Self], bounds: Rect) -> Double {
            passes.reduce(0) {
                let expansion = ($1.effect as? any LayerBoundsEffect)?.expansion($1.params, sourceBounds: bounds)
                    ?? $1.effect.expansion($1.params)
                return $0 + (expansion.isFinite ? max(0, expansion) : 0)
            }
        }
    }

    private let frame: FrameEncoder
    private let plan: FramePlan
    private let grid: RasterGrid
    private let roi: Rect
    private let hasAdjustment: Bool
    private let has3D: Bool
    private let hasLayerInputs: Bool
    // One unmasked source per shuttered layer, scoped to this composition encode. The plan
    // guarantees that the pair and its weight are invariant across the shutter schedule.
    private var shutterMixes: [Int: LayerPicture] = [:]
    private var shutterDraws: [Int: ShutterDraw] = [:]
    private var context: EffectContext { frame.root }

    init(frame: FrameEncoder, plan: FramePlan, grid: RasterGrid) {
        self.frame = frame
        self.plan = plan
        self.grid = grid
        hasAdjustment = plan.layers.contains { $0.drawsInStack && $0.isAdjustment }
        has3D = plan.layers.contains(where: \.is3D)
        hasLayerInputs = plan.layers.contains { layer in
            layer.samples.contains { $0.effects.contains { !$0.layerInputs.isEmpty } }
        }
        // An adjustment's effects can sample outside a requested region. Its input still has the
        // full backdrop. Clip the delivered image after those neighborhood reads have finished.
        roi = hasAdjustment || hasLayerInputs ? grid.size.renderRect : (plan.request.region.map(grid.pixelRect) ?? grid.size.renderRect)
    }

    func encode(at outerIndex: Int?) throws -> any MTLTexture {
        let blur = plan.request.intent != .interactive && plan.request.allowsMotionBlur && plan.shutter.count > 1
        if let outerIndex { return try stack(at: blur ? outerIndex : nil) }
        guard blur, hasMotion(plan) else { return try stack(at: nil) }
        if let isolated = independentLayers() {
            var averaged: [Int: LayerPicture] = [:]
            for (index, rect) in isolated {
                let local = try RasterGrid(covering: rect, scale: 1)
                let hasVector = plan.layers[index].samples.contains {
                    if case .vector = $0.content { return true }
                    return false
                }
                let storage = hasVector && FrameEncoder.usesPooledVectorBacking ? vectorStorageSize(local.size) : local.size
                let logical = storage == local.size ? nil : local.size
                let target = try context.texture(storage)
                prepareShutterDraws(layer: index)
                for i in plan.shutter.indices {
                    let picture = try shutterLayer(index, at: i, rect: rect, size: local.size, storage: storage)
                    try accumulate(picture, into: target, first: i == 0, rasterSize: logical)
                    context.reuseTextureAfterEncoding(picture)
                }
                shutterDraws.removeAll(keepingCapacity: true)
                frame.recordIsolatedShutter()
                averaged[index] = LayerPicture(texture: target, rect: rect, rasterSize: logical)
            }
            return try stack(at: nil, averaged: averaged)
        }
        if FrameEncoder.usesShutterPair, plan.request.shutterSampleLimit != nil, let pair = try pairedShutter() {
            frame.recordShutterPair()
            return pair
        }
        let target = try context.texture(grid.size)
        for i in plan.shutter.indices {
            frame.recordShutterStack()
            let picture = try stack(at: i)
            try accumulate(picture, into: target, first: i == 0)
            context.reuseTextureAfterEncoding(picture)
        }
        return target
    }

    private func pairedShutter() throws -> (any MTLTexture)? {
        guard plan.layers.count == 2, plan.shutter.count <= 16, !hasAdjustment, !has3D, !hasLayerInputs,
              plan.layers.allSatisfy({ $0.drawsInStack && $0.blendMode == .normal && !$0.preservesTransparency && $0.matte == nil &&
                  $0.samples.allSatisfy { $0.transform.isAffine2D } }) else { return nil }
        guard let plate = plan.layers.firstIndex(where: { layer in
            layer.samples.allSatisfy { if case .media = $0.content { return true }; return false }
        }) else { return nil }
        let title = 1 - plate
        guard plan.layers[title].samples.allSatisfy({ s in
            if case .vector = s.content { return s.masks.isEmpty && s.effects.isEmpty }
            return false
        }) else { return nil }
        prepareShutterDraws(layer: title)
        defer { shutterDraws.removeAll(keepingCapacity: true) }
        var swept = Rect.zero
        var poses: [[LayerPlacement?]] = []
        for index in plan.shutter.indices {
            // Visit vector ink first, because prepareShutterDraws is scoped to that layer.
            var pose: [LayerPlacement?] = [nil, nil]
            for i in [title, plate] {
                let s = sample(i, at: index)
                let matrix = PictureTransform(s.transform, grid: grid)
                guard s.isActive, s.opacity > 0, let image = try picture(s, layerIndex: i, transform: matrix, at: index) else { continue }
                let limit = i == plate ? plateSupport(s, picture: image, transform: matrix) : roi
                pose[i] = try LayerPlacement(picture: image, transform: matrix, opacity: s.opacity, clippedTo: limit, context: context)
            }
            if let ink = pose[title] { swept = swept.union(ink.bounds) }
            poses.append(pose)
        }
        guard let interaction = swept.scissor(in: grid.size),
              interaction.width * interaction.height < grid.size.width * grid.size.height / 2 else { return nil }
        return try ShutterPair(context: context, raster: grid.size, dummy: frame.dummy,
                               plate: plate, poses: poses).encode(interaction: interaction)
    }

    private func plateSupport(_ sample: LayerSample, picture: LayerPicture, transform: PictureTransform) -> Rect {
        let m = sample.transform.affine2D
        guard m.b == 0, m.c == 0, abs(m.a * grid.scale) >= 1, abs(m.d * grid.scale) >= 1,
              sample.effects.isEmpty, sample.masks.count == 1, let mask = sample.masks.first,
              mask.mode == .add, !mask.isInverted, mask.feather == .zero, mask.expansion == 0,
              mask.path.contours.count == 1, let contour = mask.path.contours.first, contour.isClosed,
              contour.vertices.count == 4, let texture = picture.texture,
              contour.vertices.allSatisfy({ $0.inTangent == .zero && $0.outTangent == .zero }) else { return roi }
        let points = contour.vertices.map(\.point)
        let x = points.map(\.x), y = points.map(\.y)
        guard let left = x.min(), let right = x.max(), let top = y.min(), let bottom = y.max() else { return roi }
        // The rasterized hard mask has no coverage beyond its ink plus the edge pixel.
        // Keep another two source texels for the cubic reconstruction kernel and one for rounding.
        // Magnification keeps this grid intact through LayerPlacement's optional reduction.
        let padding = 4 * max(picture.rect.width / Double(texture.width), picture.rect.height / Double(texture.height))
        let support = Rect(x: left, y: top, width: right - left, height: bottom - top).expanded(by: padding)
        return transform.bounds(support, clippedTo: roi)
    }

    /// Prepare the independent sample outlines together. No Metal state crosses the workers;
    /// coverage uploads and compositing stay in the original shutter and painter order.
    private func prepareShutterDraws(layer: Int) {
        guard frame.coverage.prefersScratch, frame.rasterTimings == nil, plan.shutter.count >= 4 else { return }
        let packBlur = FrameEncoder.usesPackedBlur
        var jobs: [(index: Int, vector: VectorContent, scale: Double)] = []
        var keys: Set<LayerCacheKey> = []
        for index in plan.shutter.indices {
            let sample = sample(layer, at: index)
            guard sample.isActive, sample.opacity > 0, sample.effects.isEmpty, sample.masks.isEmpty,
                  case .vector(let vector) = sample.content, vector.key != .empty, !sample.bounds.isEmpty else { continue }
            let transform = PictureTransform(sample.transform, grid: grid)
            let density = transform.density(in: sample.bounds)
            let scale = rasterScale(for: sample.bounds, density: max(density.x, density.y))
            guard transform.isInvertible, scale <= 1,
                  !transform.bounds(sample.bounds.expanded(by: 1 / scale), clippedTo: roi).isEmpty else { continue }
            let key = vectorKey(vector, domain: plan.blendDomain, scale: scale)
            if !frame.cache.contains(key), keys.insert(key).inserted { jobs.append((index, vector, scale)) }
        }
        guard jobs.count >= 4 else { return }
        let ready: [ShutterDraw?] = FrameCoverage.map(jobs, minimumChunk: 1) { job in
            guard let grid = try? RasterGrid(covering: job.vector.bounds, scale: job.scale) else { return nil }
            let list = job.vector.drawList()
            if list.nodes.count >= CoverageAtlas.capacity, FrameCoverage.canFitRun(list.nodes.count),
               let fills = try? PathRasterizer.atlasFills(list.nodes, in: grid), fills.count >= CoverageAtlas.capacity {
                return .solid(list, .init(fills: fills, coverage: .init(fills.map(\.request))))
            }
            if packBlur, let layout = try? VectorBlurGeometry.layout(in: list.nodes, grid: grid), layout.fills.count >= CoverageAtlas.capacity {
                return .packed(list, layout, .init(layout.fills.map(\.request)))
            }
            return .unbatched(list)
        }
        for (job, draw) in zip(jobs, ready) {
            if let draw {
                shutterDraws[job.index] = draw
                frame.recordVector()
            }
        }
    }

    private func accumulate(_ sample: any MTLTexture, into target: any MTLTexture, first: Bool,
                            rasterSize: PixelSize? = nil) throws {
        let pipeline = try context.pipeline("phasma_weighted", additive: !first)
        let encoder = try context.renderPass(into: target, load: first ? .dontCare : .load, rasterSize: rasterSize)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(sample, index: 0)
        encoder.uniforms(1 / Float(plan.shutter.count))
        encoder.fullscreen()
        encoder.endEncoding()
    }

    private func hasMotion(_ plan: FramePlan) -> Bool {
        plan.layers.contains { layer in
            layer.isMotionBlurred || layer.samples.contains { sample in
                if case .composition(let child) = sample.content { return child.shutter.count > 1 && hasMotion(child) }
                return false
            }
        }
    }

    /// Normal source-over is affine in an isolated moving layer's premultiplied color and alpha.
    /// Disjoint moving layers have no products between their coverages. In every other case keep
    /// the whole stack as the oracle, including dependencies through nested plans and mattes.
    private func independentLayers() -> [(Int, Rect)]? {
        guard !hasAdjustment, !has3D, !hasLayerInputs,
              plan.layers.allSatisfy({ $0.blendMode == .normal && !$0.preservesTransparency && $0.matte == nil }) else { return nil }
        var independent: [(Int, Rect)] = []
        for (index, layer) in plan.layers.enumerated() where layer.drawsInStack {
            if layer.samples.contains(where: {
                if case .composition(let child) = $0.content { return child.shutter.count > 1 && hasMotion(child) }
                return false
            }) { return nil }
            guard layer.isMotionBlurred else { continue }
            var bounds = Rect.zero
            for sample in layer.samples where sample.isActive && sample.opacity > 0 {
                let padding = EffectPass.padding(EffectPass.list(sample.effects, layers: plan.layers), bounds: sample.bounds)
                let transform = PictureTransform(sample.transform, grid: grid)
                var expanded = sample.bounds.expanded(by: padding)
                if case .vector(let vector) = sample.content {
                    let density = transform.density(in: expanded)
                    let scale = rasterScale(for: expanded, density: max(density.x, density.y))
                    if scale > 1 {
                        let overhang = VectorBlurGeometry.overhang(vector.drawList().nodes, scale: scale)
                        if !overhang.isEmpty { expanded = sample.bounds.union(overhang).expanded(by: padding) }
                    }
                }
                bounds = bounds.union(transform.bounds(expanded, clippedTo: roi))
            }
            guard let scissor = bounds.scissor(in: grid.size) else { continue }
            let rect = Rect(x: Double(scissor.x), y: Double(scissor.y), width: Double(scissor.width), height: Double(scissor.height))
            guard independent.allSatisfy({ $0.1.intersection(rect).isEmpty }) else { return nil }
            independent.append((index, rect))
        }
        return independent.isEmpty ? nil : independent
    }

    private func shutterLayer(_ index: Int, at time: Int, rect: Rect, size: PixelSize, storage: PixelSize) throws -> any MTLTexture {
        let s = sample(index, at: time)
        let local = RasterGrid(size: size, scale: grid.scale, pixelOrigin: Vec2(rect.x, rect.y))
        let target = try context.texture(storage)
        let transform = PictureTransform(s.transform, grid: local)
        if s.isActive && s.opacity > 0, let p = try picture(s, layerIndex: index, transform: PictureTransform(s.transform, grid: grid), at: time),
           let placement = try LayerPlacement(picture: p, transform: transform, opacity: s.opacity,
                                              clippedTo: size.renderRect, context: context) {
            try isolate(placement, into: target, rasterSize: size == storage ? nil : size)
        } else {
            try context.clear(target)
        }
        return target
    }

    private func stack(at index: Int?, averaged: [Int: LayerPicture] = [:]) throws -> any MTLTexture {
        let stack = LayerStack(context: context, grid: grid, dummy: frame.dummy)
        var providers: [Int: IsolatedPicture] = [:]
        var resolved = Set<Int>()
        var resolving = Set<Int>()

        var resolvedKeys: [Int: ContentKey] = [:]
        var keyPath = Set<Int>()

        func providerKey(_ id: Int) -> ContentKey? {
            if let key = resolvedKeys[id] { return key }
            guard plan.layers.indices.contains(id), keyPath.insert(id).inserted else { return nil }
            defer { keyPath.remove(id) }
            let s = sample(id, at: index)
            var hash = ContentHasher()
            hash.combine(s.isActive && s.opacity > 0)
            if s.isActive && s.opacity > 0 {
                guard s.placedKey != .empty, safeToCache(s.content) else { return nil }
                hash.combine(s.placedKey)
                hash.combine(projected(s, layer: plan.layers[id], at: index))
                hash.combine(s.opacity)
                if let matte = plan.layers[id].matte {
                    guard let key = providerKey(matte.providerIndex) else { return nil }
                    hash.combine(key)
                    hash.combine(matte.channel.rawValue)
                    hash.combine(matte.isInverted)
                }
                for effect in s.effects {
                    for parameter in effect.layerInputs.keys.sorted() {
                        guard let index = effect.layerInputs[parameter], let key = providerKey(index) else { return nil }
                        hash.combine(parameter)
                        hash.combine(key)
                    }
                }
            }
            let key = hash.finalize()
            resolvedKeys[id] = key
            return key
        }

        func provider(_ id: Int) throws -> IsolatedPicture? {
            if resolved.contains(id) { return providers[id] }
            guard plan.layers.indices.contains(id), resolving.insert(id).inserted else { return nil }
            defer {
                resolving.remove(id)
                resolved.insert(id)
            }
            let layer = plan.layers[id]
            let s = sample(id, at: index)
            guard s.isActive, s.opacity > 0 else { return nil }
            let projection = projected(s, layer: layer, at: index)
            let transform = PictureTransform(projection, grid: grid)
            guard let p = try picture(s, layerIndex: id, transform: transform, at: index, adjustment: layer.isAdjustment,
                                      provider: provider, providerKey: providerKey),
                  let scissor = transform.bounds(p.rect, clippedTo: roi).scissor(in: grid.size) else { return nil }
            let rect = Rect(x: Double(scissor.x), y: Double(scissor.y), width: Double(scissor.width), height: Double(scissor.height))
            let size = PixelSize(width: scissor.width, height: scissor.height)
            let local = RasterGrid(size: size, scale: grid.scale, pixelOrigin: Vec2(rect.x, rect.y))
            var matte = try layer.matte.flatMap { try provider($0.providerIndex) }
            if let m = matte {
                matte = IsolatedPicture(texture: m.texture, rect: Rect(x: m.rect.x - rect.x, y: m.rect.y - rect.y,
                                                                          width: m.rect.width, height: m.rect.height))
            }
            guard let placement = try LayerPlacement(picture: p, transform: PictureTransform(projection, grid: local),
                                                     opacity: s.opacity, clippedTo: local.size.renderRect, matte: layer.matte,
                                                     provider: matte, context: context) else { return nil }
            let target = try context.texture(size)
            try isolate(placement, into: target)
            let result = IsolatedPicture(texture: target, rect: rect)
            providers[id] = result
            return result
        }

        var start = has3D ? 0 : opaqueStart(at: index, averaged: averaged)
        let adjustmentKeys = hasAdjustment && !has3D && !hasLayerInputs ? adjustmentKeys(start: start, at: index) : [:]
        for i in adjustmentKeys.keys.sorted(by: >) {
            if let key = adjustmentKeys[i], let picture = frame.lookup(key)?.texture {
                stack.seed(picture)
                start = i + 1
                break
            }
        }
        let order = has3D ? paintingOrder(at: index) : Array(start..<plan.layers.count)
        for i in order where plan.layers[i].drawsInStack {
            let layer = plan.layers[i]
            if let picture = averaged[i] {
                let pixels = RasterGrid(size: grid.size, scale: 1)
                if let placed = try LayerPlacement(picture: picture, transform: PictureTransform(.identity, grid: pixels),
                                                   opacity: 1, clippedTo: roi, context: context) {
                    try stack.append(placed)
                }
                continue
            }
            let s = sample(i, at: index)
            guard s.isActive, s.opacity > 0 else { continue }
            let transform = PictureTransform(projected(s, layer: layer, at: index), grid: grid)
            // Resolve maps and mattes against original plan indices even when the 3D stack reorders.
            resolving.insert(i)
            let p = try picture(s, layerIndex: i, transform: transform, at: index, adjustment: layer.isAdjustment,
                                provider: provider, providerKey: providerKey)
            let stencil = layer.blendMode == .stencilAlpha || layer.blendMode == .stencilLuma
            // An active stencil with an empty or fully offscreen picture clips everything below.
            // A missing footage frame leaves the layer out.
            resolving.remove(i)
            let emptyStencil = stencil && !isMissing(s.content) ? LayerPicture(rect: grid.rect) : nil
            guard let p = p ?? emptyStencil else { continue }
            let matte = try layer.matte.flatMap { try provider($0.providerIndex) }
            guard let placed = try LayerPlacement(picture: p, transform: transform, opacity: s.opacity, clippedTo: roi,
                                                  matte: layer.matte, provider: matte, mode: layer.blendMode,
                                                  preservesTransparency: layer.preservesTransparency, context: context) else { continue }
            if layer.isAdjustment {
                if try adjustment(s, placement: placed, stack: stack, index: index, provider: provider), let key = adjustmentKeys[i] {
                    let prefix = try stack.picture()
                    if frame.store(LayerPicture(texture: prefix, rect: grid.rect), for: key) { stack.freezeFront() }
                }
            } else {
                try stack.append(placed)
            }
        }
        let result = try stack.picture()
        stack.releaseSpare()
        for provider in providers.values { context.reuseTextureAfterEncoding(provider.texture) }
        for picture in averaged.values {
            if let texture = picture.texture { context.reuseTextureAfterEncoding(texture) }
        }
        return result
    }

    /// An adjustment is itself an expensive reusable backdrop. Its cache key includes every
    /// preceding contributor and the isolated keys of any matte providers, wherever they sit.
    private func adjustmentKeys(start: Int, at index: Int?) -> [Int: LayerCacheKey] {
        var hasher = ContentHasher()
        hasher.combine(plan.blendDomain.rawValue)
        hasher.combine(plan.frameRate.numerator)
        hasher.combine(plan.frameRate.denominator)
        var result: [Int: LayerCacheKey] = [:]
        var visiting = Set<Int>()
        func isolatedKey(_ id: Int) -> ContentKey? {
            guard plan.layers.indices.contains(id), visiting.insert(id).inserted else { return nil }
            defer { visiting.remove(id) }
            let s = sample(id, at: index)
            var key = ContentHasher()
            key.combine(s.isActive)
            guard s.isActive else { return key.finalize() }
            guard s.placedKey != .empty, safeToCache(s.content) else { return nil }
            key.combine(s.placedKey)
            key.combine(plan.layers[id].isAdjustment)
            if let matte = plan.layers[id].matte {
                guard let provider = isolatedKey(matte.providerIndex) else { return nil }
                key.combine(provider)
                key.combine(matte.channel.rawValue)
                key.combine(matte.isInverted)
            }
            return key.finalize()
        }
        for i in start..<plan.layers.count {
            let layer = plan.layers[i]
            guard layer.drawsInStack else { continue }
            guard let key = isolatedKey(i) else { break }
            hasher.combine(key)
            hasher.combine(layer.preservesTransparency)
            hasher.combine(layer.blendMode.rawValue)
            if layer.isAdjustment {
                result[i] = LayerCacheKey(content: hasher.finalize(), stage: .adjustment(index), scale: grid.scale, size: grid.size)
            }
        }
        return result
    }

    private func isolate(_ placement: LayerPlacement, into target: any MTLTexture, rasterSize: PixelSize? = nil) throws {
        let pipeline = try context.pipeline("phasma_place_over")
        let encoder = try context.renderPass(into: target, rasterSize: rasterSize)
        placement.bind(to: encoder, dummy: frame.dummy)
        encoder.setRenderPipelineState(pipeline)
        encoder.fullscreen()
        encoder.endEncoding()
    }

    /// Cheap proof of full opacity for unfiltered, axis-aligned solids. Their hidden providers can
    /// still be pulled through the recursive matte lookup.
    private func opaqueStart(at index: Int?, averaged: [Int: LayerPicture]) -> Int {
        let m: (LayerSample) -> (a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) = { $0.transform.affine2D }
        for i in plan.layers.indices.reversed() {
            let layer = plan.layers[i]
            guard averaged[i] == nil, layer.drawsInStack, !layer.isAdjustment, layer.blendMode == .normal,
                  layer.matte == nil, !layer.preservesTransparency else { continue }
            let s = sample(i, at: index)
            guard s.isActive, s.opacity >= 1, s.masks.isEmpty, s.effects.isEmpty, s.transform.isAffine2D,
                  case .solid(let color, _) = s.content, color.alpha >= 1 else { continue }
            let a = m(s)
            guard a.b == 0, a.c == 0, a.a != 0, a.d != 0 else { continue }
            let cover = grid.pixelRect(s.transform.boundingBox(of: s.bounds))
            if cover.minX <= roi.minX, cover.minY <= roi.minY, cover.maxX >= roi.maxX, cover.maxY >= roi.maxY { return i }
        }
        return 0
    }

    private func projected(_ sample: LayerSample, layer: PlannedLayer, at index: Int?) -> Matrix4 {
        guard layer.is3D, let camera = plan.camera(for: layer, shutterIndex: index) else { return sample.transform }
        return camera.viewProjection * sample.transform
    }

    private func paintingOrder(at index: Int?) -> [Int] {
        var result: [Int] = []
        result.reserveCapacity(plan.layers.count)
        var start = 0
        while start < plan.layers.count {
            guard plan.layers[start].is3D else {
                result.append(start)
                start += 1
                continue
            }
            var end = start + 1
            while end < plan.layers.count && plan.layers[end].is3D { end += 1 }
            let run = (start..<end).map { i in
                // Depth is measured at the layer's anchor point, as After Effects sorts.
                let s = sample(i, at: index)
                let anchor = projected(s, layer: plan.layers[i], at: index).simd * SIMD4(s.anchor.x, s.anchor.y, s.anchor.z, 1)
                let depth = anchor.z / anchor.w
                return (index: i, depth: anchor.w > 0 && depth.isFinite ? depth : -Double.infinity)
            }
            result += run.sorted { a, b in a.depth == b.depth ? a.index < b.index : a.depth > b.depth }.map(\.index)
            start = end
        }
        return result
    }

    private func sample(_ layer: Int, at index: Int?) -> LayerSample {
        let samples = plan.layers[layer].samples
        if let index, samples.count > 1, samples.indices.contains(index) { return samples[index] }
        return samples.isEmpty ? LayerSample(isActive: false, content: .none, bounds: .zero) : samples[samples.count / 2]
    }

    private func time(at index: Int?) -> MediaTime {
        index.flatMap { plan.shutter.indices.contains($0) ? plan.shutter[$0] : nil } ?? plan.time
    }

    private func isMissing(_ content: PlannedContent) -> Bool {
        switch content {
        case .media(let request, _): return frame.sources[request] == nil
        case .mediaBlend(let first, let second, _, _): return frame.sources[first] == nil || frame.sources[second] == nil
        default: return false
        }
    }

    private typealias Provider = (Int) throws -> IsolatedPicture?

    private func picture(_ sample: LayerSample, layerIndex: Int, transform: PictureTransform, at index: Int?, adjustment: Bool = false,
                         provider: Provider = { _ in nil },
                         providerKey: (Int) -> ContentKey? = { _ in nil }) throws -> LayerPicture? {
        guard transform.isInvertible, !sample.bounds.isEmpty, !isMissing(sample.content) else { return nil }
        if case .none = sample.content { return nil }
        let passes = adjustment ? [] : EffectPass.list(sample.effects, layers: plan.layers)
        let hasMask = sample.masks.contains { $0.mode != .none }
        let padding = EffectPass.padding(passes, bounds: sample.bounds)
        var padded = sample.bounds.expanded(by: padding)
        let density = transform.density(in: padded)
        let idealScale: Double
        if case .vector = sample.content { idealScale = max(density.x, density.y) }
        else { idealScale = min(1, max(density.x, density.y)) }
        var scale = rasterScale(for: padded, density: idealScale)
        var vectorBounds: Rect?
        var vectorList: DrawList?
        if scale > 1, case .vector(let vector) = sample.content {
            if !hasMask, passes.isEmpty, vector.key != .empty,
               let cached = frame.lookup(vectorKey(vector, domain: plan.blendDomain, scale: scale)) {
                return transform.bounds(cached.rect.expanded(by: 1 / scale), clippedTo: roi).isEmpty ? nil : cached
            }
            frame.recordVector()
            let list = vector.drawList()
            vectorList = list
            var overhang = VectorBlurGeometry.overhang(list.nodes, scale: scale)
            if !overhang.isEmpty {
                padded = sample.bounds.union(overhang).expanded(by: padding)
                let limitedScale = rasterScale(for: padded, density: idealScale)
                if limitedScale < scale {
                    scale = limitedScale
                    overhang = VectorBlurGeometry.overhang(list.nodes, scale: scale)
                    padded = sample.bounds.union(overhang).expanded(by: padding)
                }
                vectorBounds = vector.bounds.union(overhang)
            }
        }
        guard !transform.bounds(padded.expanded(by: 1 / scale), clippedTo: roi).isEmpty else { return nil }

        let sourceDomain: BlendDomain = passes.first.map { $0.effect.prefersLinearInput ? .linear : .display } ?? plan.blendDomain
        if !hasMask && passes.isEmpty {
            return try content(sample, layerIndex: layerIndex, scale: scale, at: index, domain: sourceDomain,
                               vectorBounds: vectorBounds, vectorList: vectorList,
                               poolVectorBacking: FrameEncoder.usesPooledVectorBacking && sourceDomain == .display)
        }
        let hasMap = passes.contains { !$0.inputs.isEmpty }
        var contentKey = sample.contentKey
        var mapsCacheable = !hasMap || plan.request.intent != .interactive
        let hasTimecode = passes.contains { $0.effect.descriptor.id == "text.timecode" }
        if contentKey != .empty && (hasMap || hasTimecode || plan.blendDomain == .linear) {
            var hash = ContentHasher()
            hash.combine(contentKey)
            hash.combine(plan.blendDomain.rawValue)
            if hasTimecode {
                hash.combine(plan.frameRate.numerator)
                hash.combine(plan.frameRate.denominator)
            }
            if hasMap {
                // The map is sampled in composition space, so moving the consumer changes its ink.
                hash.combine(sample.transform)
                hash.combine(grid.scale)
                if let camera = plan.camera { hash.combine(camera.viewProjection) }
                if let index, let cameras = plan.cameraSamples, cameras.indices.contains(index) {
                    hash.combine(cameras[index].viewProjection)
                }
                hash.combine(plan.frameRate.numerator)
                hash.combine(plan.frameRate.denominator)
                for pass in passes {
                    for parameter in pass.inputs.keys.sorted() {
                        if let layer = pass.inputs[parameter], let key = providerKey(layer) {
                            hash.combine(key)
                        } else {
                            mapsCacheable = false
                        }
                    }
                }
            }
            contentKey = hash.finalize()
        }
        let key = LayerCacheKey(content: contentKey, stage: .picture, scale: scale)
        let useKey = !adjustment && mapsCacheable && safeToCache(sample.content) && nestedSampleIndex(sample.content, at: index) == nil
        let vectorSlot: LayerPictureCache.VectorSlot?
        if case .vector = sample.content {
            vectorSlot = .init(layer: plan.layers[layerIndex].layerID, stage: key.stage, shutterIndex: index)
        } else {
            vectorSlot = nil
        }
        return try frame.cached(key, allowed: useKey, vectorSlot: vectorSlot) {
            frame.recordLayer()
            let layerGrid = try RasterGrid(covering: padded, scale: scale)
            let local = frame.makeContext(grid: layerGrid, plan: plan, time: time(at: index), layerTime: sample.layerTime)
            defer { context.inheritTextures(from: local) }
            let pooledHalo: EnergyHaloEffect?
            if FrameEncoder.usesPooledVectorBacking, vectorSlot != nil, !hasMask, passes.count == 1 {
                pooledHalo = passes[0].effect as? EnergyHaloEffect
            } else {
                pooledHalo = nil
            }
            let source = try content(sample, layerIndex: layerIndex, scale: scale, at: index, domain: sourceDomain,
                                     vectorBounds: vectorBounds, vectorList: vectorList, poolVectorBacking: pooledHalo != nil)
            if let pooledHalo {
                return try renderPooledHalo(pooledHalo, params: passes[0].params, source: source, grid: layerGrid, in: local)
            }
            let mask = hasMask ? try PathRasterizer(context: local, timings: frame.rasterTimings).opacity(sample.masks, in: layerGrid) : nil
            var input = try fit(source, into: layerGrid, context: local)
            if let mask {
                let pipeline = try local.device.pipeline(fragment: "phasma_apply_mask", source: PathShaders.source)
                input = try local.run(pipeline, inputs: [input, mask])
            }
            let mapToLayer = hasMap ? providerPlacement(consumer: transform, in: layerGrid) : nil
            return LayerPicture(texture: try apply(passes, to: input, domain: sourceDomain, bounds: sample.bounds,
                                                  context: local, mapToLayer: mapToLayer, provider: provider), rect: layerGrid.rect)
        }
    }

    private func nestedSampleIndex(_ content: PlannedContent, at index: Int?) -> Int? {
        if case .composition(let child) = content, child.shutter.count > 1 { return index }
        return nil
    }

    private func safeToCache(_ content: PlannedContent) -> Bool {
        switch content {
        case .media, .mediaBlend: return plan.request.intent != .interactive && !isMissing(content)
        case .composition(let child):
            return child.mediaRequests.allSatisfy { frame.sources[$0] != nil } &&
                (child.request.intent != .interactive || child.mediaRequests.isEmpty)
        default: return true
        }
    }

    private func vectorKey(_ vector: VectorContent, domain: BlendDomain, scale: Double) -> LayerCacheKey {
        LayerCacheKey(content: vector.key, stage: domain == .linear ? .linearVector : .vector, scale: scale)
    }

    private func content(_ sample: LayerSample, layerIndex: Int, scale: Double, at index: Int?,
                         domain: BlendDomain, vectorBounds: Rect?, vectorList: DrawList?,
                         poolVectorBacking: Bool) throws -> LayerPicture? {
        switch sample.content {
        case .none: return nil
        case .solid(let color, _):
            let c = domain == .linear ? WorkingColor.light(color.renderVector) : color.renderVector
            return LayerPicture(rect: sample.bounds, solid: SIMD4(c.x * c.w, c.y * c.w, c.z * c.w, c.w))
        case .mediaBlend(let first, let second, let weight, _):
            guard let a = frame.sources[first], let b = frame.sources[second] else { return nil }
            // Mix on the native grid, then reduce the premultiplied result. A shutter sample
            // can change raster density, masks or effects and still share that same source.
            let layer = plan.layers[layerIndex]
            let shuttered = index != nil && layer.isMotionBlurred
            let key = LayerCacheKey(content: sample.contentKey, stage: .source(plan.blendDomain), scale: scale)
            let mixed = try frame.cached(key, allowed: safeToCache(sample.content)) {
                func mix() throws -> LayerPicture {
                    frame.recordSource()
                    let first = try SourceConversion(a, device: context.device)
                    let second = try SourceConversion(b, device: context.device)
                    let texture = try first.mixed(with: second, weight: Float(weight),
                                                  linear: plan.blendDomain == .linear, in: context)
                    return LayerPicture(texture: texture, rect: sample.bounds)
                }
                let native: LayerPicture
                if shuttered {
                    if let previous = shutterMixes[layerIndex] {
                        native = previous
                    } else {
                        let sourceKey = self.sample(layerIndex, at: nil).contentKey
                        let nativeKey = LayerCacheKey(content: sourceKey, stage: .nativeMix(plan.blendDomain), scale: 1)
                        native = try frame.cached(nativeKey, make: mix)
                        shutterMixes[layerIndex] = native
                    }
                } else {
                    native = try mix()
                }
                guard let texture = native.texture else { return native }
                let desired = try RasterGrid(covering: sample.bounds, scale: scale).size
                let reduced = try context.reduce(texture, toward: desired)
                if !shuttered && reduced !== texture { context.reuseTextureAfterEncoding(texture) }
                return LayerPicture(texture: reduced, rect: sample.bounds)
            }
            guard let filtered = mixed.texture else { return mixed }
            let texture = try WorkingColor.convert(filtered, from: plan.blendDomain, to: domain, in: context)
            return LayerPicture(texture: texture, rect: sample.bounds)
        case .media(let request, _):
            guard let source = frame.sources[request] else { return nil }
            let stage: LayerCacheKey.Stage
            let persist: Bool
            switch FrameEncoder.sourceRetention {
            case .nearby(let hinted) where hinted == request:
                stage = .nearbySource(domain)
                persist = true
            case .transient(let hinted) where hinted == request:
                stage = .source(domain)
                persist = false
            default:
                stage = .source(domain)
                persist = true
            }
            let key = LayerCacheKey(content: sample.contentKey, stage: stage, scale: scale)
            return try frame.cached(key, allowed: safeToCache(sample.content), persist: persist) {
                frame.recordSource()
                let native = try SourceConversion(source, device: context.device)
                let desired = try RasterGrid(covering: sample.bounds, scale: scale).size
                let texture = try native.texture(at: desired, linear: domain == .linear, in: context)
                return LayerPicture(texture: texture, rect: sample.bounds)
            }
        case .vector(let vector):
            let key = vectorKey(vector, domain: domain, scale: scale)
            let slot = LayerPictureCache.VectorSlot(layer: plan.layers[layerIndex].layerID, stage: key.stage, shutterIndex: index)
            return try frame.cached(key, vectorSlot: slot) {
                let prepared = index.flatMap { shutterDraws.removeValue(forKey: $0) }
                if vectorList == nil && prepared == nil { frame.recordVector() }
                let list = prepared?.list ?? vectorList ?? vector.drawList()
                let local = try RasterGrid(covering: vectorBounds ?? vector.bounds, scale: scale)
                if domain == .linear, list.nodes.count == 1,
                   case .fill(let fill) = list.nodes[0], fill.blendMode == .normal {
                    let rasterizer = PathRasterizer(context: context, timings: frame.rasterTimings)
                    let backing = poolVectorBacking ? vectorStorageSize(local.size) : local.size
                    return try rasterizer.paint(fill, in: local, linear: true, storage: backing == local.size ? nil : backing)
                }
                let raster = try draw(list.nodes, grid: local, prepared: prepared, poolBacking: poolVectorBacking)
                guard let texture = raster.texture, domain == .linear else { return raster }
                let converted = try WorkingColor.convert(texture, from: .display, to: .linear, in: context, rasterSize: raster.rasterSize)
                context.reuseTextureAfterEncoding(texture)
                return LayerPicture(texture: converted, rect: raster.rect, rasterSize: raster.rasterSize)
            }
        case .composition(let child):
            let childIndex = nestedSampleIndex(sample.content, at: index)
            let key = LayerCacheKey(content: child.key, stage: .composition(childIndex, domain), scale: child.request.scale, size: child.size)
            return try frame.cached(key, allowed: safeToCache(sample.content)) {
                var picture = try frame.encode(child, at: childIndex)
                if let region = child.request.region {
                    let local = RasterGrid(size: child.outputSize, scale: child.request.scale)
                    let u = DeliveryUniforms(background: .zero, region: local.pixelRect(region).renderEdges, dither: 0)
                    picture = try context.run(context.pipeline("phasma_deliver"), inputs: [picture], uniforms: u)
                }
                let converted = try WorkingColor.convert(picture, from: child.blendDomain, to: domain, in: context)
                return LayerPicture(texture: converted, rect: child.size.renderRect)
            }
        }
    }

    private func draw(_ nodes: [DrawNode], grid: RasterGrid, allowSingleAtlas: Bool = false,
                      prepared: ShutterDraw? = nil, poolBacking: Bool = false) throws -> LayerPicture {
        let rasterizer = PathRasterizer(context: context, timings: frame.rasterTimings)
        let backing = poolBacking ? vectorStorageSize(grid.size) : grid.size
        let storage = backing == grid.size ? nil : backing
        if !allowSingleAtlas, nodes.count == 1, case .fill(let fill) = nodes[0], fill.blendMode == .normal {
            return try rasterizer.paint(fill, in: grid, storage: storage)
        }
        let solid: PathRasterizer.PreparedSolidRun?
        if case .solid(_, let run) = prepared { solid = run } else { solid = nil }
        if let picture = try rasterizer.paintSolidRun(nodes, in: grid, coverage: frame.coverage,
                                                      allowSingle: allowSingleAtlas, prepared: solid, storage: storage) {
            return picture
        }
        let stack = LayerStack(context: context, grid: grid, dummy: frame.dummy, storage: storage)
        let transform = PictureTransform(.identity, grid: grid)
        var temporary: [any MTLTexture] = []
        func append(_ nodes: [DrawNode], prepared: ShutterDraw? = nil) throws {
            let layout: PackedBlur.Layout?
            let scratch: FrameCoverage.PreparedScratch?
            if case .packed(_, let preplanned, let coverage) = prepared {
                layout = preplanned
                scratch = coverage
            } else {
                layout = try FrameEncoder.usesPackedBlur ? VectorBlurGeometry.layout(in: nodes, grid: grid) : nil
                scratch = nil
            }
            let packed: [Int: PackedBlur.Placement]
            if let layout {
                packed = try PackedBlur.encode(layout, preparedCoverage: scratch, into: grid, context: context,
                                               rasterizer: rasterizer, coverage: frame.coverage,
                                               countPass: frame.recordGlyphBlurPass) { children, local in
                    try fit(draw(children, grid: local, allowSingleAtlas: true), into: local, context: context)
                }
            } else {
                packed = [:]
            }
            var page: (any MTLTexture)?
            var quads: [PackedBlur.Quad] = []
            func flush() {
                if let page { stack.append(quads, from: page) }
                page = nil
                quads = []
            }
            for (index, node) in nodes.enumerated() {
                if let tile = packed[index] {
                    if page !== tile.texture { flush() }
                    page = tile.texture
                    quads.append(tile.quad)
                    continue
                }
                flush()
                let p: LayerPicture
                let opacity: Double
                let blend: BlendMode
                var placementTransform = transform
                switch node {
                case .fill(let fill):
                    let bounds = fill.path.controlBounds.intersection(grid.rect)
                    guard !bounds.isEmpty, fill.opacity > 0 else { continue }
                    let local = try RasterGrid(covering: bounds, scale: grid.scale)
                    let glyphBacking = poolBacking ? vectorStorageSize(local.size) : local.size
                    let glyphStorage = glyphBacking == local.size ? nil : glyphBacking
                    p = try rasterizer.paintSolidRun([node], in: local, coverage: frame.coverage,
                                                    allowSingle: true, storage: glyphStorage)
                        ?? rasterizer.paint(fill, in: local, storage: glyphStorage)
                    opacity = 1
                    blend = fill.blendMode
                case .group(let alpha, let mode, let children):
                    guard alpha > 0, !children.isEmpty else { continue }
                    if alpha == 1 && mode == .normal {
                        try append(children)
                        continue
                    }
                    frame.rasterTimings?.count(\.isolatedGroups)
                    p = try draw(children, grid: grid, allowSingleAtlas: true)
                    opacity = alpha
                    blend = mode
                case .blurred(let radius, let children):
                    let sigma = VectorBlurGeometry.sigma(radius)
                    let bounds = VectorBlurGeometry.bounds(children, scale: grid.scale)
                    guard !bounds.isEmpty else { continue }
                    let local = try RasterGrid(covering: VectorBlurGeometry.padded(bounds, sigma: sigma, scale: grid.scale), scale: grid.scale)
                    let child = try draw(children, grid: local, allowSingleAtlas: true)
                    guard let texture = child.texture else { continue }
                    let x = Float(sigma.x * grid.scale), y = Float(sigma.y * grid.scale)
                    let result: any MTLTexture
                    if x == y {
                        result = try BlurKernel.apply(texture, radius: x, in: context, countPass: frame.recordGlyphBlurPass)
                    } else {
                        let horizontal = try BlurKernel.apply(texture, radius: x, axis: 1, in: context, countPass: frame.recordGlyphBlurPass)
                        result = try BlurKernel.apply(horizontal, radius: y, axis: 2, in: context, countPass: frame.recordGlyphBlurPass)
                        if horizontal !== texture && horizontal !== result { context.reuseTextureAfterEncoding(horizontal) }
                    }
                    if result !== texture { context.reuseTextureAfterEncoding(texture) }
                    p = LayerPicture(texture: result, rect: local.rect)
                    opacity = 1
                    blend = .normal
                case .clipped(let rect, let children):
                    let bounds = VectorBlurGeometry.bounds(children, scale: grid.scale).intersection(rect).intersection(grid.rect)
                    guard !bounds.isEmpty else { continue }
                    let local = try RasterGrid(covering: bounds, scale: grid.scale)
                    let child = try draw(children, grid: local, allowSingleAtlas: true)
                    guard let texture = child.texture else { continue }
                    let fitted = try fit(child, into: local, context: context)
                    let pipeline = try context.pipeline("phasma_clip_rectangle")
                    let result = try context.run(pipeline, inputs: [fitted], uniforms: local.pixelRect(rect).renderEdges)
                    if fitted !== texture { context.reuseTextureAfterEncoding(fitted) }
                    context.reuseTextureAfterEncoding(texture)
                    p = LayerPicture(texture: result, rect: local.rect)
                    opacity = 1
                    blend = .normal
                case .image(let image):
                    guard image.opacity > 0, !image.rect.isEmpty else { continue }
                    placementTransform = PictureTransform(image.transform, grid: grid)
                    guard placementTransform.isInvertible,
                          !placementTransform.bounds(image.rect, clippedTo: grid.size.renderRect).isEmpty else { continue }
                    let buffer = try PixelBuffers.make(from: image.image)
                    let source = try SourceConversion(VideoFrame(pixelBuffer: buffer, time: .zero, color: .sRGB), device: context.device)
                    let density = placementTransform.density(in: image.rect)
                    let desired = PixelSize(width: max(1, Int(min(Double(source.size.width), ceil(density.x * image.rect.width)))),
                                            height: max(1, Int(min(Double(source.size.height), ceil(density.y * image.rect.height)))))
                    p = LayerPicture(texture: try source.texture(at: desired, in: context), rect: image.rect)
                    opacity = image.opacity
                    blend = .normal
                }
                if let t = p.texture { temporary.append(t) }
                if let placement = try LayerPlacement(picture: p, transform: placementTransform, opacity: opacity, clippedTo: grid.size.renderRect,
                                                      mode: blend, context: context) { try stack.append(placement) }
            }
            flush()
            var pages = Set<ObjectIdentifier>()
            for tile in packed.values where pages.insert(ObjectIdentifier(tile.texture)).inserted {
                temporary.append(tile.texture)
            }
        }
        try append(nodes, prepared: prepared)
        let result = try stack.picture()
        stack.releaseSpare()
        for texture in temporary { context.reuseTextureAfterEncoding(texture) }
        return LayerPicture(texture: result, rect: grid.rect, rasterSize: storage == nil ? nil : grid.size)
    }

    private func fit(_ picture: LayerPicture?, into grid: RasterGrid, context: EffectContext) throws -> any MTLTexture {
        if let texture = picture?.texture, picture?.rect == grid.rect, texture.width == grid.size.width,
           texture.height == grid.size.height, texture.pixelFormat == RenderDevice.workingFormat {
            return texture
        }
        let target = try context.texture(grid.size)
        if let picture, let placement = try LayerPlacement(picture: picture, transform: PictureTransform(.identity, grid: grid),
                                                           opacity: 1, clippedTo: grid.size.renderRect, context: context) {
            try isolate(placement, into: target)
        } else {
            try context.clear(target)
        }
        return target
    }

    private func renderPooledHalo(_ effect: EnergyHaloEffect, params: EffectValues, source: LayerPicture?,
                                  grid: RasterGrid, in local: EffectContext) throws -> LayerPicture {
        let backing = vectorStorageSize(grid.size)
        let input = try local.texture(backing)
        let extent = EnergyHaloEffect.samplingExtent(grid.size, in: input)
        if let source, let placement = try LayerPlacement(picture: source, transform: PictureTransform(.identity, grid: grid),
                                                          opacity: 1, clippedTo: grid.size.renderRect, context: local) {
            try isolate(placement, into: input, rasterSize: extent == backing ? nil : extent)
        } else {
            try local.clear(input)
        }
        let filtered = try effect.render(input, size: grid.size, params: params, in: local, pooled: true)
        local.reuseTextureAfterEncoding(input)
        let rasterSize = backing == grid.size ? nil : grid.size
        let converted = try WorkingColor.convert(filtered, from: .linear, to: plan.blendDomain, in: local, rasterSize: rasterSize)
        if converted !== filtered { local.reuseTextureAfterEncoding(filtered) }
        frame.recordEffect()
        return LayerPicture(texture: converted, rect: grid.rect, rasterSize: rasterSize)
    }

    private func providerPlacement(consumer: PictureTransform, in local: RasterGrid) -> PictureTransform {
        let toLocal = PictureTransform(.identity, grid: local)
        return PictureTransform(matrix: toLocal.matrix * consumer.matrix.inverse)
    }

    private func apply(_ passes: [EffectPass], to picture: any MTLTexture, domain: BlendDomain, bounds: Rect,
                       context: EffectContext, mapToLayer: PictureTransform?, provider: Provider) throws -> any MTLTexture {
        var result = picture
        var current = domain
        for pass in passes {
            let preferred: BlendDomain = pass.effect.prefersLinearInput ? .linear : .display
            let converted = try WorkingColor.convert(result, from: current, to: preferred, in: context)
            if converted !== result { context.reuseTextureAfterEncoding(result) }
            result = converted
            current = preferred
            context.usesLinearInput = preferred == .linear
            let texture: any MTLTexture
            if let mapped = pass.effect as? any LayerInputEffect {
                let aligned: (any MTLTexture)?
                if let index = pass.inputs[mapped.inputParameterID], plan.layers.indices.contains(index), let mapToLayer {
                    let map = try provider(index)
                    let target = try context.texture(context.frameSize)
                    if let map, let placement = try LayerPlacement(picture: LayerPicture(texture: map.texture, rect: map.rect),
                                                                    transform: mapToLayer, opacity: 1,
                                                                    clippedTo: context.frameSize.renderRect, context: context) {
                        try isolate(placement, into: target)
                    } else {
                        try context.clear(target)
                    }
                    aligned = try WorkingColor.convert(target, from: plan.blendDomain, to: preferred, in: context)
                    if aligned !== target { context.reuseTextureAfterEncoding(target) }
                } else {
                    aligned = nil
                }
                texture = try mapped.render(result, layerInput: aligned, params: pass.params, in: context)
                if let aligned, aligned !== texture { context.reuseTextureAfterEncoding(aligned) }
            } else if let bounded = pass.effect as? any LayerBoundsEffect {
                texture = try bounded.render(result, params: pass.params, sourceBounds: bounds, in: context)
            } else {
                texture = try pass.effect.render(result, params: pass.params, in: context)
            }
            guard texture.width == picture.width, texture.height == picture.height,
                  texture.pixelFormat == RenderDevice.workingFormat else {
                throw PhasmaError("The effect “\(pass.effect.descriptor.name)” returned an incompatible picture.")
            }
            if texture !== result { context.reuseTextureAfterEncoding(result) }
            result = texture
            frame.recordEffect()
        }
        let converted = try WorkingColor.convert(result, from: current, to: plan.blendDomain, in: context)
        if converted !== result { context.reuseTextureAfterEncoding(result) }
        return converted
    }

    private func adjustment(_ sample: LayerSample, placement: LayerPlacement, stack: LayerStack, index: Int?, provider: Provider) throws -> Bool {
        let passes = EffectPass.list(sample.effects, layers: plan.layers)
        guard !passes.isEmpty else { return false }
        let backdrop = try stack.picture()
        let p = ceil(EffectPass.padding(passes, bounds: grid.rect) * grid.scale)
        let padded = try RasterGrid(covering: grid.rect.expanded(by: p / grid.scale), scale: grid.scale)
        let local = frame.makeContext(grid: padded, plan: plan, time: time(at: index), layerTime: sample.layerTime)
        defer { context.inheritTextures(from: local) }
        let input: any MTLTexture
        if p > 0 {
            input = try local.run(local.pipeline("phasma_insert"), inputs: [backdrop],
                                  uniforms: padded.pixelRect(grid.rect).renderVector,
                                  width: padded.size.width, height: padded.size.height)
        } else {
            input = backdrop
        }
        let mapToLayer = providerPlacement(consumer: PictureTransform(.identity, grid: grid), in: padded)
        let filtered = try apply(passes, to: input, domain: plan.blendDomain, bounds: grid.rect, context: local,
                                 mapToLayer: mapToLayer, provider: provider)
        try stack.adjust(placement, filtered: filtered, padding: SIMD2(repeating: Int32(p)))
        frame.recordAdjustment()
        return true
    }
}

struct DeliveryUniforms {
    var background, region: SIMD4<Float>
    var dither: UInt32
    var linear: UInt32 = 0
}
