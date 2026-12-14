import Foundation
import Metal
import PhasmaCore
import simd

struct PathRasterizer {
    let context: EffectContext
    var timings: RasterTimings? = nil

    private struct PaintUniforms {
        var grid, geometry, color, ellipse: SIMD4<Float>
        var count, kind, linear: UInt32
        var opacity: Float
    }
    private struct RampStop {
        var color: SIMD4<Float>
        var offset, midpoint: Float
    }
    private struct Expansion {
        var distance: Float
        var edges: UInt32
    }
    private struct Feather {
        var axis: SIMD2<Float>
        var pairs: UInt32
    }
    private struct MaskCombine {
        var offset: SIMD2<Int32>
        var mode, invert, first: UInt32
        var opacity: Float
    }

    static func warmUp(_ device: RenderDevice) throws {
        try PackedBlur.warmUp(device)
        _ = try device.pipeline(fragment: "phasma_clip_rectangle", source: LayerShaders.source)
        _ = try coveragePipeline(device)
        _ = try atlasClearPipeline(device)
        _ = try atlasCoveragePipeline(device)
        for fragment in ["phasma_expand", "phasma_feather", "phasma_combine_mask"] {
            _ = try device.pipeline(fragment: fragment, source: PathShaders.source, format: .r16Float)
        }
        _ = try device.renderPipeline(fragment: "phasma_paint_coverage", source: PathShaders.source,
                                      format: RenderDevice.workingFormat, sourceOver: false, additive: true,
                                      vertex: "phasma_coverage_vertex")
        _ = try device.pipeline(fragment: "phasma_apply_mask", source: PathShaders.source)
        _ = try atlasPipeline(device)
    }

    func coverage(_ path: BezierPath, rule: FillRule, in grid: RasterGrid, expansion: Double = 0) throws -> any MTLTexture {
        let target = try context.texture(grid.size, format: .r16Float)
        let spans = PathTrapezoids.make(path, rule: rule, grid: grid, expansion: expansion, timings: timings)
        guard !spans.isEmpty else {
            try context.clear(target)
            return target
        }

        let start = timings == nil ? 0 : RasterTimings.now()
        defer { timings?.add(\.encode, since: start) }
        if expansion != 0 {
            let edges = PathTrapezoids.boundary(spans)
            let pipeline = try context.device.pipeline(fragment: "phasma_expand", source: PathShaders.source, format: .r16Float)
            let encoder = try context.renderPass(into: target)
            defer { encoder.endEncoding() }
            encoder.setRenderPipelineState(pipeline)
            encoder.uniforms(Expansion(distance: Float(expansion), edges: UInt32(edges.count)))
            try context.bind(edges, to: encoder, index: 1)
            encoder.fullscreen()
        } else {
            let pipeline = try Self.coveragePipeline(context.device)
            let encoder = try context.renderPass(into: target, load: .clear)
            defer { encoder.endEncoding() }
            encoder.setRenderPipelineState(pipeline)
            draw(spans, grid: grid, in: encoder)
        }
        return target
    }

    func paint(_ fill: DrawFill, in grid: RasterGrid, linear: Bool = false, storage: PixelSize? = nil) throws -> LayerPicture {
        let result = try context.texture(storage ?? grid.size)
        let rasterSize = storage == nil ? nil : grid.size
        let spans = PathTrapezoids.make(fill.path, rule: fill.fillRule, grid: grid, timings: timings)
        timings?.count(\.directFillPasses)
        timings?.count(\.spans, spans.count)
        guard !spans.isEmpty else {
            try context.clear(result)
            return LayerPicture(texture: result, rect: grid.rect, rasterSize: rasterSize)
        }
        let start = timings == nil ? 0 : RasterTimings.now()
        defer { timings?.add(\.encode, since: start) }
        let pipeline = try context.device.renderPipeline(fragment: "phasma_paint_coverage", source: PathShaders.source,
                                                         format: RenderDevice.workingFormat, sourceOver: false, additive: true,
                                                         vertex: "phasma_coverage_vertex")
        let encoder = try context.renderPass(into: result, load: .clear, rasterSize: rasterSize)
        defer { encoder.endEncoding() }
        var uniforms = PaintUniforms(grid: SIMD4(Float(grid.rect.x), Float(grid.rect.y), Float(1 / grid.scale), 0),
                                     geometry: .zero, color: .zero, ellipse: .zero, count: 0, kind: 0, linear: linear ? 1 : 0, opacity: Float(fill.opacity))
        var stops: [RampStop] = []
        func gradient(_ gradient: Gradient, kind: UInt32, origin: Vec2, delta: Vec2) {
            uniforms.kind = kind
            uniforms.geometry = SIMD4(Float(origin.x), Float(origin.y), Float(delta.x), Float(delta.y))
            stops = gradient.stops.map { RampStop(color: $0.color.renderVector, offset: Float($0.offset), midpoint: Float($0.midpoint)) }
            uniforms.count = UInt32(stops.count)
        }
        switch fill.paint {
        case .solid(let color): uniforms.color = color.renderVector
        case .linearGradient(let ramp, let start, let end): gradient(ramp, kind: 1, origin: start, delta: end - start)
        case .radialGradient(let ramp, let center, let radius): gradient(ramp, kind: 2, origin: center, delta: Vec2(radius, 0))
        case .ellipticalGradient(let ramp, let center, let xAxis, let yAxis):
            let determinant = xAxis.x * yAxis.y - xAxis.y * yAxis.x
            gradient(ramp, kind: 3, origin: center, delta: .zero)
            if determinant.isFinite, determinant != 0 {
                uniforms.ellipse = SIMD4(Float(yAxis.y / determinant), Float(-yAxis.x / determinant),
                                         Float(-xAxis.y / determinant), Float(xAxis.x / determinant))
            } else {
                // The radial coordinate diverges away from a collapsed basis.
                uniforms.kind = 4
            }
        }
        encoder.setRenderPipelineState(pipeline)
        encoder.uniforms(uniforms)
        if stops.isEmpty { encoder.uniforms(RampStop(color: .zero, offset: 0, midpoint: 0.5), index: 1) }
        else { try context.bind(stops, to: encoder, index: 1) }
        draw(spans, grid: grid, in: encoder)
        return LayerPicture(texture: result, rect: grid.rect, rasterSize: rasterSize)
    }

    struct AtlasQuad {
        var rect: SIMD4<Float>
        var color: SIMD4<Float>
        var cell: SIMD2<Int32>
    }

    private static func coveragePipeline(_ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.renderPipeline(fragment: "phasma_coverage", source: PathShaders.source, format: .r16Float,
                                  sourceOver: false, additive: true, vertex: "phasma_coverage_vertex")
    }

    private struct AtlasSpan {
        var sides: SIMD4<Float>
        var height: SIMD2<Float>
        var tile: UInt32
    }

    private static func atlasClearPipeline(_ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.renderPipeline(fragment: "phasma_clear_coverage", source: PathShaders.source, format: .r16Float,
                                  sourceOver: false, vertex: "phasma_atlas_clear_vertex")
    }

    private static func atlasCoveragePipeline(_ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.renderPipeline(fragment: "phasma_coverage", source: PathShaders.source, format: .r16Float,
                                  sourceOver: false, additive: true, vertex: "phasma_atlas_coverage_vertex")
    }

    func writeAtlasTiles(_ tiles: [FrameCoverage.Tile], reserveUpload: (Int) -> (any MTLBuffer, Int)?) throws {
        let start = timings == nil ? 0 : RasterTimings.now()
        defer { timings?.add(\.encode, since: start) }
        let clear = try Self.atlasClearPipeline(context.device)
        let coverage = try Self.atlasCoveragePipeline(context.device)
        var rects: [SIMD4<Float>] = []
        var spans: [AtlasSpan] = []
        var current = 0
        while current < tiles.count {
            let texture = tiles[current].entry.texture
            var dimensions = SIMD2(Float(texture.width), Float(texture.height))
            rects.removeAll(keepingCapacity: true)
            spans.removeAll(keepingCapacity: true)
            repeat {
                let tile = tiles[current]
                let index = UInt32(rects.count)
                rects.append(SIMD4(Float(tile.entry.cell.x), Float(tile.entry.cell.y),
                                   Float(tile.size.width), Float(tile.size.height)))
                for span in tile.spans {
                    spans.append(AtlasSpan(sides: span.sides, height: span.height, tile: index))
                }
                current += 1
            } while current < tiles.count && tiles[current].entry.texture === texture

            let encoder = try context.renderPass(into: texture, load: tiles[current - 1].entry.scratch ? .dontCare : .load)
            timings?.count(\.atlasPasses)
            timings?.count(\.spans, spans.count)
            encoder.setVertexBytes(&dimensions, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
            // Other writers can reserve cells on the same page. Initialize only ours.
            encoder.setRenderPipelineState(clear)
            encoder.drawQuadInstances(rects, timings: timings)
            encoder.setRenderPipelineState(coverage)
            rects.withUnsafeBytes { bytes in
                if let base = bytes.baseAddress { encoder.setVertexBytes(base, length: bytes.count, index: 2) }
            }
            let byteCount = spans.count * MemoryLayout<AtlasSpan>.stride
            if let (buffer, offset) = reserveUpload(byteCount) {
                let upload = timings == nil ? 0 : RasterTimings.now()
                spans.withUnsafeBytes { bytes in
                    if let base = bytes.baseAddress { buffer.contents().advanced(by: offset).copyMemory(from: base, byteCount: bytes.count) }
                }
                encoder.setVertexBuffer(buffer, offset: offset, index: 1)
                timings?.add(\.upload, since: upload)
                encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: spans.count)
            } else {
                encoder.drawQuadInstances(spans, timings: timings)
            }
            encoder.endEncoding()
        }
    }

    private static func atlasPipeline(_ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.renderPipeline(fragment: "phasma_atlas_ink", source: PathShaders.source,
                                  format: RenderDevice.workingFormat, sourceOver: true,
                                  vertex: "phasma_atlas_quad")
    }

    func paintSolidRun(_ nodes: [DrawNode], in grid: RasterGrid, coverage: FrameCoverage,
                       allowSingle: Bool = false, prepared: PreparedSolidRun? = nil, storage: PixelSize? = nil) throws -> LayerPicture? {
        guard nodes.count > (allowSingle ? 0 : 1), FrameCoverage.canFitRun(nodes.count) else { return nil }
        guard let fills = try prepared?.fills ?? Self.atlasFills(nodes, in: grid) else { return nil }
        let batch = try coverage.resolve(fills.map(\.request), using: self, prepared: prepared?.coverage)
        let runs = atlasRuns(fills[...], entries: batch.entries[...])
        let target = try context.texture(storage ?? grid.size)
        let rasterSize = storage == nil ? nil : grid.size
        try paintAtlasRuns(runs, into: target, rasterSize: rasterSize)
        batch.recycle(in: context)
        return LayerPicture(texture: target, rect: grid.rect, rasterSize: rasterSize)
    }

    struct PreparedSolidRun: Sendable {
        let fills: [AtlasFill]
        let coverage: FrameCoverage.PreparedScratch
    }

    struct AtlasFill: Sendable {
        let request: FrameCoverage.Request
        var rect: SIMD4<Float>
        let color: SIMD4<Float>
    }

    typealias AtlasRuns = [(texture: any MTLTexture, quads: [AtlasQuad])]

    static func atlasFills(_ nodes: [DrawNode], in grid: RasterGrid) throws -> [AtlasFill]? {
        var fills: [AtlasFill] = []
        fills.reserveCapacity(nodes.count)
        return try appendAtlasFills(nodes, in: grid, to: &fills) == nil ? nil : fills
    }

    static func appendAtlasFills(_ nodes: [DrawNode], in grid: RasterGrid, singleBounds: Rect? = nil,
                                 to fills: inout [AtlasFill]) throws -> Range<Int>? {
        let start = fills.count
        var eligible = false
        defer { if !eligible { fills.removeSubrange(start..<fills.count) } }
        for node in nodes {
            guard case .fill(let fill) = node, fill.blendMode == .normal, case .solid(let color) = fill.paint else { return nil }
            let bounds = (singleBounds ?? fill.path.controlBounds).intersection(grid.rect)
            guard !bounds.isEmpty, fill.opacity > 0, color.alpha > 0 else { continue }
            let local = try RasterGrid(covering: bounds, scale: grid.scale)
            guard local.size.width <= CoverageAtlas.cell, local.size.height <= CoverageAtlas.cell else { return nil }
            fills.append(AtlasFill(request: .init(path: fill.path, rule: fill.fillRule, grid: local),
                                   rect: grid.pixelRect(local.rect).renderVector.rounded(.toNearestOrEven),
                                   color: color.renderVector * SIMD4(1, 1, 1, Float(fill.opacity))))
        }
        eligible = true
        return start..<fills.count
    }

    func atlasRuns(_ fills: ArraySlice<AtlasFill>, entries: ArraySlice<CoverageAtlas.Entry>) -> AtlasRuns {
        var runs = AtlasRuns()
        for (fill, entry) in zip(fills, entries) {
            let quad = AtlasQuad(rect: fill.rect, color: fill.color, cell: entry.cell)
            if let end = runs.indices.last, runs[end].texture === entry.texture {
                runs[end].quads.append(quad)
            } else {
                runs.append((entry.texture, [quad]))
            }
        }
        return runs
    }

    func paintAtlasRuns(_ runs: AtlasRuns, into target: any MTLTexture, rasterSize: PixelSize? = nil) throws {
        let start = timings == nil ? 0 : RasterTimings.now()
        defer { timings?.add(\.encode, since: start) }
        let pipeline = try Self.atlasPipeline(context.device)
        let encoder = try context.renderPass(into: target, load: .clear, rasterSize: rasterSize)
        timings?.count(\.atlasPasses)
        defer { encoder.endEncoding() }
        encoder.setRenderPipelineState(pipeline)
        var size = SIMD2(Float(rasterSize?.width ?? target.width), Float(rasterSize?.height ?? target.height))
        encoder.setVertexBytes(&size, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
        for run in runs {
            encoder.setFragmentTexture(run.texture, index: 0)
            encoder.drawQuadInstances(run.quads, timings: timings)
        }
    }

    private func draw(_ spans: [PathTrapezoids.Span], grid: RasterGrid, in encoder: any MTLRenderCommandEncoder) {
        var size = SIMD2(Float(grid.size.width), Float(grid.size.height))
        encoder.setVertexBytes(&size, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
        encoder.drawQuadInstances(spans, timings: timings)
    }

    func opacity(_ masks: [PlannedMask], in grid: RasterGrid) throws -> (any MTLTexture)? {
        var combined: (any MTLTexture)?
        var spare: (any MTLTexture)?
        for mask in masks where mask.mode != .none {
            let sx = max(0, mask.feather.x * grid.scale / 2), sy = max(0, mask.feather.y * grid.scale / 2)
            let rx = Int(min(16_384, ceil(3 * sx))), ry = Int(min(16_384, ceil(3 * sy)))
            let margin = Vec2(Double(rx), Double(ry)) / grid.scale
            let expanded = Rect(x: grid.rect.x - margin.x, y: grid.rect.y - margin.y,
                                width: grid.rect.width + 2 * margin.x, height: grid.rect.height + 2 * margin.y)
            // Build the feather halo on both sides of the content so clamping a texture edge
            // cannot smear a white mask into pixels that would have received transparent samples.
            let featherGrid = rx == 0 && ry == 0 ? grid : try RasterGrid(covering: expanded, scale: grid.scale)
            let raw = try coverage(mask.path, rule: .nonZero, in: featherGrid, expansion: mask.expansion * grid.scale)
            let x = try feather(raw, sigma: sx, radius: rx, horizontally: true)
            if raw !== x { context.reuseTextureAfterEncoding(raw) }
            let y = try feather(x, sigma: sy, radius: ry, horizontally: false)
            if x !== y { context.reuseTextureAfterEncoding(x) }
            let target = try spare ?? context.texture(grid.size, format: .r16Float)
            let pipeline = try context.device.pipeline(fragment: "phasma_combine_mask", source: PathShaders.source, format: .r16Float)
            let offset = featherGrid.pointInRaster(Vec2(grid.rect.x, grid.rect.y))
            let uniforms = MaskCombine(offset: SIMD2(Int32(offset.x.rounded()), Int32(offset.y.rounded())),
                                       mode: Self.maskMode[mask.mode] ?? 0, invert: mask.isInverted ? 1 : 0,
                                       first: combined == nil ? 1 : 0, opacity: Float(mask.opacity))
            try context.draw(pipeline, inputs: [combined ?? y, y], uniforms: uniforms, into: target)
            context.reuseTextureAfterEncoding(y)
            spare = combined
            combined = target
        }
        if let spare { context.reuseTextureAfterEncoding(spare) }
        return combined
    }

    private func feather(_ input: any MTLTexture, sigma: Double, radius: Int, horizontally: Bool) throws -> any MTLTexture {
        guard sigma > 0.01, radius > 0 else { return input }
        let width = input.width, height = input.height
        let target = try context.texture(PixelSize(width: width, height: height), format: .r16Float)
        let pipeline = try context.device.pipeline(fragment: "phasma_feather", source: PathShaders.source, format: .r16Float)
        var taps: [SIMD2<Float>] = [SIMD2(0, 1)]
        var total = 1.0
        // Pair neighbors into a single hardware-linear read. Each axis uses the same normalized
        // sampled Gaussian exp(-x² / (2σ²)), truncated at three standard deviations.
        for i in stride(from: 1, through: radius, by: 2) {
            let a = exp(-0.5 * pow(Double(i) / sigma, 2))
            let b = i < radius ? exp(-0.5 * pow(Double(i + 1) / sigma, 2)) : 0
            if a + b == 0 { break }
            taps.append(SIMD2(Float(Double(i) + b / (a + b)), Float(a + b)))
            total += 2 * (a + b)
        }
        for i in taps.indices { taps[i].y /= Float(total) }
        let axis = horizontally ? SIMD2<Float>(1 / Float(width), 0) : SIMD2<Float>(0, 1 / Float(height))
        let encoder = try context.renderPass(into: target)
        defer { encoder.endEncoding() }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(input, index: 0)
        encoder.uniforms(Feather(axis: axis, pairs: UInt32(taps.count)))
        try context.bind(taps, to: encoder, index: 1)
        encoder.fullscreen()
        return target
    }

    private static let maskMode = Dictionary(uniqueKeysWithValues: MaskMode.allCases.enumerated().map { ($0.element, UInt32($0.offset)) })
}
