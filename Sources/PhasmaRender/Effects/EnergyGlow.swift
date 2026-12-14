import Foundation
import Metal
import PhasmaCore
import simd

/// The raster and glow use single-channel surfaces. A lobe pads at its own level so a wide
/// glow never expands the fine-resolution raster or runs a wide kernel on empty texels.
struct EnergyGlow {
    struct Lobe {
        var radius: Double
        var gain: Float

        /// A unit-area Gaussian reduces a stripe of diameter w to a peak of
        /// integral(-w/2...w/2, Gσ) = erf(w / (2√2 σ)). Use the exact integral so
        /// the gain approaches one for thick cores. Below one texel, the core's
        /// raster footprint sets the lower bound on sigma, including a size-zero lobe.
        /// See the Gaussian integral in NIST DLMF §7.2.1.
        static func lineGain(diameter: Double, sigma: Double, scale: Double) -> Float {
            let effectiveSigma = max(sigma, 0.4 / scale)
            return Float(1 / max(erf(diameter / (2 * sqrt(2) * effectiveSigma)), 1e-6))
        }
    }

    fileprivate struct Region {
        var origin, size: SIMD2<Int32>

        var end: SIMD2<Int32> { origin &+ size }
        var pixels: PixelSize { PixelSize(width: Int(size.x), height: Int(size.y)) }

        func reduced() -> Region {
            let lo = origin &>> 1
            let hi = (end &+ SIMD2(repeating: 1)) &>> 1
            return Region(origin: lo, size: hi &- lo)
        }
    }

    struct Image {
        fileprivate let texture: any MTLTexture
        fileprivate let region: Region
    }

    private struct Reduction {
        var offset, sourceSize, targetSize: SIMD2<Int32>
    }

    private struct Warp {
        var origin, size: SIMD2<Int32>
        var amplitude, wavelength, phase: Float
        var seed, noiseType: UInt32
        var direction: SIMD2<Float>
    }

    private struct Gaussian {
        var offset, sourceSize, targetSize: SIMD2<Int32>
        var direction: SIMD2<Float>
        var count: UInt32
        var weights: InlineArray<17, SIMD2<Float>>
    }

    private struct Mapping {
        var offset: SIMD2<Int32> = .zero
        var size: SIMD2<Int32> = .zero
        var factor: Float = 1
        var gain: Float = 0
    }

    private struct Composite {
        var coreColor, glowColor: SIMD4<Float>
        var core: Mapping
        var lobes: InlineArray<4, Mapping> = .init(repeating: Mapping())
        var flicker, coreCoverageScale: Float
        var mode: UInt32
        var lightRect: SIMD4<Int32> = .zero
    }

    private let context: EffectContext
    private let input: any MTLTexture
    private let grid: RasterGrid
    private let output: Region
    private let trace: EnergyStageTrace?

    init(context: EffectContext, input: any MTLTexture) throws {
        self.context = context
        self.input = input
        trace = EnergyStageTrace(context)
        let rect = context.layerRect
        let scale = context.renderScale
        let size = PixelSize(width: input.width, height: input.height)
        let origin = Vec2((rect.x * scale).rounded(), (rect.y * scale).rounded())
        guard origin.x.isFinite, origin.y.isFinite else { throw PhasmaError("The Energy effect has an invalid raster origin.") }
        grid = RasterGrid(size: size, scale: scale, pixelOrigin: origin)
        // The period exceeds every supported pyramid level; modulo is only to bound GPU integers.
        output = Region(origin: SIMD2(Int32(origin.x.truncatingRemainder(dividingBy: 0x1p24)),
                                     Int32(origin.y.truncatingRemainder(dividingBy: 0x1p24))),
                        size: SIMD2(Int32(size.width), Int32(size.height)))
    }

    func coverage(_ path: BezierPath, bounds: Rect, style: EnergyStroke.Style, noise: EnergyNoise) throws -> Image? {
        let cropped = bounds.intersection(grid.rect)
        guard !cropped.isEmpty else { return nil }
        let crop = try RasterGrid(covering: cropped, scale: grid.scale)
        let size = SIMD2(Int32(crop.size.width), Int32(crop.size.height))
        let relative = grid.pointInRaster(Vec2(crop.rect.x, crop.rect.y))
        let origin = output.origin &+ SIMD2(Int32(relative.x.rounded()), Int32(relative.y.rounded()))
        let region = Region(origin: origin, size: size)

        let cache = EnergyMesh.Cache.shared
        var key = ContentHasher()
        key.combine(path)
        key.combine(grid.scale)
        if noise.amount > 0 {
            let step = noise.sampleStep(scale: grid.scale)
            key.combine(true)
            key.combine(step)
            // Use an origin derived from the path alone. The crop, width and warp can change
            // independently of the centerline buffer and must not rephase deformation.
            let pathBounds = path.controlBounds
            let pathPivot = Vec2((pathBounds.x * grid.scale).rounded(), (pathBounds.y * grid.scale).rounded())
            guard let mesh = try cache.mesh(for: key.finalize(), device: context.device, build: {
                EnergyStroke(path: path, scale: grid.scale, style: style).segments(step: step, origin: pathPivot)
            }) else { return nil }
            let target = try scratch(region)
            let extent = EnergyHaloEffect.samplingExtent(crop.size, in: target)
            let cropOrigin = Vec2(crop.rect.x, crop.rect.y) * grid.scale
            let uniforms = EnergyCoreRaster.Uniforms(origin: SIMD2<Float>(cropOrigin.rounded(.toNearestOrAwayFromZero) - pathPivot),
                           viewport: SIMD2(Float(extent.width), Float(extent.height)), trim: SIMD4<Float>(style.trim),
                           radius: Float(style.radius * grid.scale), amplitude: context.texels(noise.amount),
                           wavelength: Float(noise.wavelength), phase: Float(noise.phase.truncatingRemainder(dividingBy: 0x1p20)),
                           seed: UInt32(truncatingIfNeeded: noise.seed), kind: UInt32(noise.kind.rawValue),
                           sequential: style.sequential ? 1 : 0)
            try EnergyCoreRaster.encode(mesh: mesh, uniforms: uniforms, into: target, size: crop.size, extent: extent, context: context, trace: trace)
            return Image(texture: target, region: region)
        }

        key.combine(false)
        key.combine(style.radius)
        for i in 0..<4 { key.combine(style.trim[i]) }
        key.combine(style.sequential)
        key.combine(crop.rect.x)
        key.combine(crop.rect.y)
        key.combine(crop.size)
        guard let mesh = try cache.mesh(for: key.finalize(), device: context.device, build: {
            let shapes = EnergyStroke(path: path, scale: grid.scale, style: style).geometry()
            return Self.groupedCoverage(shapes, grid: crop)
        }) else { return nil }

        // Accumulate exact trapezoid area in Float32 before storing filterable R16Float.
        let accumulation = try context.texture(vectorStorageSize(crop.size), format: .r32Float)
        let pipeline = try Self.coveragePipeline(context.device)
        let encoder = try trace?.encoder(in: context, name: "Exact core", target: accumulation, size: crop.size, load: .clear)
            ?? context.renderPass(into: accumulation, load: .clear, rasterSize: crop.size)
        encoder.setRenderPipelineState(pipeline)
        var viewport = SIMD2(Float(crop.size.width), Float(crop.size.height))
        encoder.setVertexBytes(&viewport, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
        encoder.setVertexBuffer(mesh.buffer, offset: 0, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: mesh.count)
        encoder.endEncoding()

        let target = try scratch(region)
        let resolve = try Self.pipeline("phasma_path_energy_coverage", on: context.device)
        try draw("Resolve core", pipeline: resolve, inputs: [accumulation], uniforms: region.size, into: target,
                               extent: EnergyHaloEffect.samplingExtent(crop.size, in: target))
        context.reuseTextureAfterEncoding(accumulation)
        return Image(texture: target, region: region)
    }

    private static func groupedCoverage(_ shapes: [EnergyStroke.Geometry], grid: RasterGrid) -> [PathTrapezoids.Span] {
        // Disconnected shapes can add their area even when they occupy the same texel.
        // Sweep intersecting bounding boxes together so overlapping strokes resolve by union.
        var groups: [EnergyStroke.Geometry] = []
        for shape in shapes {
            var group = shape
            var i = 0
            while i < groups.count {
                if !groups[i].bounds.intersection(group.bounds).isEmpty {
                    let match = groups.remove(at: i)
                    group.bounds = group.bounds.union(match.bounds)
                    group.path.contours.append(contentsOf: match.path.contours)
                    i = 0
                } else {
                    i += 1
                }
            }
            groups.append(group)
        }
        return FrameCoverage.map(groups, minimumChunk: 16) {
            PathTrapezoids.make($0.path, rule: .nonZero, grid: grid)
        }.flatMap { $0 }
    }

    func warp(_ source: Image, noise: EnergyNoise, angle: Double) throws -> Image {
        let target = try scratch(source.region)
        let radians = angle * .pi / 180
        let parameters = Warp(origin: source.region.origin, size: source.region.size,
                              amplitude: context.texels(noise.amount), wavelength: context.texels(noise.wavelength),
                              phase: Float(noise.phase.truncatingRemainder(dividingBy: 0x1p20)),
                              seed: UInt32(truncatingIfNeeded: noise.seed), noiseType: UInt32(noise.kind.rawValue),
                              direction: SIMD2(Float(cos(radians)), Float(sin(radians))))
        let pipeline = try Self.pipeline("phasma_path_energy_warp", on: context.device)
        try draw("Warp", pipeline: pipeline, inputs: [source.texture], uniforms: parameters, into: target,
                               extent: EnergyHaloEffect.samplingExtent(source.region.pixels, in: target))
        return Image(texture: target, region: source.region)
    }

    func combine(core: Image, emission: Image, lobes: [Lobe], coreColor: SIMD4<Float>,
                 glowColor: SIMD4<Float>, intensity: Float, coreRadius: Double, composite mode: UInt32) throws -> any MTLTexture {
        // A subpixel core can distribute its diameter across two texels. Normalize its
        // tint by the attainable center coverage while keeping its actual fractional alpha.
        let coreCoverage = Float(min(1, max(0.05, coreRadius * grid.scale)))
        var strengths = Composite(coreColor: coreColor, glowColor: glowColor, core: mapping(for: core),
                                  flicker: intensity, coreCoverageScale: coreCoverage, mode: mode)
        var lightLo = core.region.origin, lightHi = core.region.end
        var pyramid = emission, factor: Int32 = 1
        var textures: [any MTLTexture] = [input, core.texture]
        for (index, lobe) in lobes.sorted(by: { $0.radius < $1.radius }).enumerated() {
            let sigma = Float(lobe.radius * grid.scale)
            // Burt and Adelson, The Laplacian Pyramid as a Compact Image Code (1983).
            // Use aligned two-by-two box reduction and subtract the box and linear
            // reconstruction variances from the Gaussian variance at the chosen level.
            while sigma / Float(factor) >= 6 {
                let reduced = try reduce(pyramid)
                if pyramid.texture !== emission.texture { context.reuseTextureAfterEncoding(pyramid.texture) }
                pyramid = reduced
                factor *= 2
            }
            let radius = sigma / Float(factor)
            let footprint: Float = factor == 1 ? 0 : (1 - 1 / pow(Float(factor), 2)) / 12 + 1 / 6.0
            let residual = sqrt(max(0, radius * radius - footprint))
            let image = residual >= 0.18 ? try gaussian(pyramid, sigma: residual, factor: factor) : pyramid
            // A lobe that points at a pyramid level does not own it. Only the factor-one
            // level can be used without convolution; keep it alive until the combine.
            let guardPixels = SIMD2(repeating: factor)
            lightLo = simd_min(lightLo, (image.region.origin &* factor) &- guardPixels)
            lightHi = simd_max(lightHi, (image.region.end &* factor) &+ guardPixels)
            let gain = lobe.gain * Lobe.lineGain(diameter: coreRadius * 2, sigma: lobe.radius, scale: grid.scale)
            strengths.lobes[index] = mapping(for: image, factor: factor, gain: gain)
            textures.append(image.texture)
        }
        if pyramid.texture !== emission.texture, !textures.contains(where: { $0 === pyramid.texture }) {
            context.reuseTextureAfterEncoding(pyramid.texture)
        }
        while textures.count < 6 { textures.append(core.texture) }
        let lo = lightLo &- output.origin, hi = lightHi &- output.origin
        strengths.lightRect = SIMD4(lo.x, lo.y, hi.x, hi.y)
        let pipeline = try Self.pipeline("phasma_path_energy_combine", format: RenderDevice.workingFormat, on: context.device)
        let result = try context.texture(output.pixels)
        try draw("Combine", pipeline: pipeline, inputs: textures, uniforms: strengths, into: result, extent: output.pixels)
        trace?.report(on: context.commandBuffer)
        context.reuseTextureAfterEncoding(core.texture)
        if emission.texture !== core.texture { context.reuseTextureAfterEncoding(emission.texture) }
        for texture in textures.dropFirst(2) where texture !== core.texture && texture !== emission.texture {
            context.reuseTextureAfterEncoding(texture)
        }
        return result
    }

    private func mapping(for image: Image, factor: Int32 = 1, gain: Float = 1) -> Mapping {
        // Offset is in full-resolution integer texels. Divide only after subtracting, so
        // extrapolating the same pixel from a different render region gives the same phase.
        Mapping(offset: output.origin &- (image.region.origin &* factor), size: image.region.size,
                factor: 1 / Float(factor), gain: gain)
    }

    private func scratch(_ region: Region) throws -> any MTLTexture {
        let size = region.pixels
        guard size.isMetalSize else { throw PhasmaError("The Energy effect's glow exceeds the GPU texture limit.") }
        return try context.texture(vectorStorageSize(size), format: .r16Float)
    }

    private func reduce(_ source: Image) throws -> Image {
        let region = source.region.reduced()
        let target = try scratch(region)
        let uniforms = Reduction(offset: (region.origin &* 2) &- source.region.origin,
                                 sourceSize: source.region.size, targetSize: region.size)
        let pipeline = try Self.pipeline("phasma_path_energy_reduce", on: context.device)
        try draw("Reduce", pipeline: pipeline, inputs: [source.texture], uniforms: uniforms, into: target,
                               extent: EnergyHaloEffect.samplingExtent(region.pixels, in: target))
        return Image(texture: target, region: region)
    }

    private func gaussian(_ source: Image, sigma: Float, factor: Int32) throws -> Image {
        let pipeline = try Self.pipeline("phasma_path_energy_filter", on: context.device)
        let taps = BlurKernel.taps(sigma, step: .zero, box: false, repeatEdge: false, edge: BlurKernel.fullBounds)
        let extent = Int32(ceil(3 * sigma))
        // The convolution only needs output cells that can reconstruct into the destination.
        // Clip each axis after filtering along it. The extra cell is for bilinear reconstruction.
        let shift = Int32(factor.trailingZeroBitCount)
        let firstCell = (output.origin &>> shift) &- SIMD2(repeating: 1)
        let lastCell = ((output.end &+ SIMD2(repeating: factor - 1)) &>> shift) &+ SIMD2(repeating: 1)
        let limit = Region(origin: firstCell, size: lastCell &- firstCell)
        func pass(_ image: Image, horizontal: Bool) throws -> Image {
            let axis: SIMD2<Int32> = horizontal ? SIMD2(1, 0) : SIMD2(0, 1)
            let reach = axis &* extent
            let lo = simd_max(image.region.origin &- reach, limit.origin)
            let hi = simd_min(image.region.end &+ reach, limit.end)
            let origin = horizontal ? SIMD2(lo.x, image.region.origin.y) : SIMD2(image.region.origin.x, lo.y)
            let end = horizontal ? SIMD2(hi.x, image.region.end.y) : SIMD2(image.region.end.x, hi.y)
            let region = Region(origin: origin, size: end &- origin)
            let target = try scratch(region)
            let uniforms = Gaussian(offset: origin &- image.region.origin, sourceSize: image.region.size,
                                    targetSize: region.size, direction: SIMD2<Float>(axis),
                                    count: taps.count, weights: taps.weights)
            try draw(horizontal ? "Gaussian X" : "Gaussian Y", pipeline: pipeline, inputs: [image.texture], uniforms: uniforms, into: target,
                                   extent: EnergyHaloEffect.samplingExtent(region.pixels, in: target))
            return Image(texture: target, region: region)
        }
        let horizontal = try pass(source, horizontal: true)
        let result = try pass(horizontal, horizontal: false)
        context.reuseTextureAfterEncoding(horizontal.texture)
        return result
    }

    private func draw<T>(_ name: String, pipeline: any MTLRenderPipelineState, inputs: [any MTLTexture],
                         uniforms: T, into texture: any MTLTexture, extent: PixelSize) throws {
        guard let trace else {
            try context.drawRaster(pipeline, inputs: inputs, uniforms: uniforms, into: texture, extent: extent)
            return
        }
        let encoder = try trace.encoder(in: context, name: name, target: texture, size: extent, load: .dontCare)
        encoder.setRenderPipelineState(pipeline)
        for (i, input) in inputs.enumerated() { encoder.setFragmentTexture(input, index: i) }
        encoder.uniforms(uniforms)
        encoder.fullscreen()
        encoder.endEncoding()
    }

    private static let fragments = ["phasma_path_energy_coverage", "phasma_path_energy_warp",
                                    "phasma_path_energy_reduce", "phasma_path_energy_filter"]

    private static func pipeline(_ name: String, format: MTLPixelFormat = .r16Float,
                                 on device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.pipeline(fragment: name, source: EnergyShaders.source, format: format)
    }

    private static func coveragePipeline(_ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.renderPipeline(fragment: "phasma_coverage", source: PathShaders.source, format: .r32Float,
                                  sourceOver: false, additive: true, vertex: "phasma_coverage_vertex")
    }

    static func warmUp(_ device: RenderDevice) throws -> Int {
        _ = try coveragePipeline(device)
        try EnergyCoreRaster.warmUp()
        for fragment in fragments { _ = try pipeline(fragment, on: device) }
        _ = try pipeline("phasma_path_energy_combine", format: RenderDevice.workingFormat, on: device)
        return fragments.count + 3
    }
}
