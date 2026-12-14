import Metal
import PhasmaCore
import simd

/// A transient shelf-packed page. Tiles keep the isolated renderer's raster grid, including odd
/// dimensions, at every stage. A one-texel transparent guard separates their bilinear footprints.
enum PackedBlur {
    static let side = 1024

    struct Item: Sendable {
        let index: Int
        let grid: RasterGrid
        let sigma: SIMD2<Float>
        let children: [DrawNode]
        let ink: Range<Int>?
    }

    struct Quad {
        var rect: SIMD4<Float>
        var offset: SIMD2<Int32>
    }

    struct Placement {
        let texture: any MTLTexture
        let quad: Quad
    }

    fileprivate struct Tile: Sendable {
        let item: Item
        let origin: SIMD2<Int32>
    }

    fileprivate struct Page: Sendable {
        let size: PixelSize
        let tiles: [Tile]
        let fills: Range<Int>
    }

    struct Layout: Sendable {
        fileprivate let pages: [Page]
        let fills: [PathRasterizer.AtlasFill]
        fileprivate let itemCount: Int
    }

    private struct Shelf {
        var x = 0
        var y = 0
        var row = 0
        var height: Int { y + row }

        mutating func insert(_ size: PixelSize) -> SIMD2<Int32>? {
            let width = size.width + 2, height = size.height + 2
            guard width <= side, height <= side else { return nil }
            if x + width > side {
                y += row
                x = 0
                row = 0
            }
            guard y + height <= side else { return nil }
            let origin = SIMD2(Int32(x + 1), Int32(y + 1))
            x += width
            row = max(row, height)
            return origin
        }
    }

    private enum Operation: UInt32 {
        case reduce, horizontal, vertical, reconstruct
    }

    private struct Filter {
        var origin: SIMD2<Int32>
        var input: SIMD2<Int32>
        var output: SIMD2<Int32>
        var operation: UInt32
        var count: UInt32 = 0
        var weights: InlineArray<17, SIMD2<Float>> = .init(repeating: .zero)
    }

    static func layout(_ items: [Item], fills: consuming [PathRasterizer.AtlasFill]) -> Layout {
        var fills = consume fills
        var shelf = Shelf()
        var tiles: [Tile] = []
        var pages: [Page] = []
        var start = 0, end = 0
        func flush() {
            guard !tiles.isEmpty else { return }
            let size = PixelSize(width: side, height: (shelf.height + 127) / 128 * 128)
            pages.append(Page(size: size, tiles: tiles, fills: start..<end))
            tiles = []
            start = end
            shelf = Shelf()
        }
        for item in items {
            let origin: SIMD2<Int32>
            if let existing = shelf.insert(item.grid.size) {
                origin = existing
            } else {
                flush()
                guard let next = shelf.insert(item.grid.size) else { continue }
                origin = next
            }
            tiles.append(Tile(item: item, origin: origin))
            if let ink = item.ink {
                let offset = SIMD4(Float(origin.x), Float(origin.y), 0, 0)
                for i in ink { fills[i].rect += offset }
                end = ink.upperBound
            }
        }
        flush()
        return Layout(pages: pages, fills: fills, itemCount: items.count)
    }

    static func encode(_ layout: Layout, preparedCoverage: FrameCoverage.PreparedScratch?, into grid: RasterGrid,
                       context: EffectContext, rasterizer: PathRasterizer, coverage: FrameCoverage,
                       countPass: () -> Void,
                       draw: ([DrawNode], RasterGrid) throws -> any MTLTexture) throws -> [Int: Placement] {
        let batch = try coverage.resolve(layout.fills.map(\.request), using: rasterizer, prepared: preparedCoverage)
        var placements: [Int: Placement] = [:]
        placements.reserveCapacity(layout.itemCount)
        var taps: [Float: BlurKernel.Taps] = [:]
        for page in layout.pages {
            let runs = rasterizer.atlasRuns(layout.fills[page.fills], entries: batch.entries[page.fills])
            try encodePage(page.tiles, size: page.size, runs: runs, into: grid, context: context, rasterizer: rasterizer,
                           countPass: countPass, draw: draw, taps: &taps, placements: &placements)
        }
        batch.recycle(in: context)
        return placements
    }

    private static func encodePage(_ tiles: [Tile], size: PixelSize, runs: PathRasterizer.AtlasRuns, into grid: RasterGrid,
                                   context: EffectContext, rasterizer: PathRasterizer,
                                   countPass: () -> Void, draw: ([DrawNode], RasterGrid) throws -> any MTLTexture,
                                   taps: inout [Float: BlurKernel.Taps], placements: inout [Int: Placement]) throws {
        // Shelf heights change with ink. Keep the same backing class and restrict every write
        // to the occupied rows. All filter reads use tile-local integer or pixel coordinates.
        let backing = PixelSize(width: side, height: side)
        let rasterSize = backing == size ? nil : size
        let page = try context.texture(backing)
        var copies: [(Tile, any MTLTexture)] = []
        for tile in tiles where tile.item.ink == nil {
            copies.append((tile, try draw(tile.item.children, tile.item.grid)))
        }
        try rasterizer.paintAtlasRuns(runs, into: page, rasterSize: rasterSize)
        if !copies.isEmpty {
            guard let blit = context.commandBuffer.makeBlitCommandEncoder() else {
                throw PhasmaError("Couldn't copy a picture into the blur page.")
            }
            for (tile, texture) in copies {
                blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                          sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1),
                          to: page, destinationSlice: 0, destinationLevel: 0,
                          destinationOrigin: MTLOrigin(x: Int(tile.origin.x), y: Int(tile.origin.y), z: 0))
            }
            blit.endEncoding()
            for (_, texture) in copies { context.reuseTextureAfterEncoding(texture) }
        }

        // Tiles that finish early are copied forward so placement has one source page.
        // The filter passes use separate tile coordinates even when they share the encoder.
        let passes = schedule(tiles, taps: &taps)
        let pipeline = try filterPipeline(context.device)
        var dimensions = SIMD2(Float(size.width), Float(size.height))
        var input = page
        for filters in passes {
            let output = try context.texture(backing)
            let encoder = try context.renderPass(into: output, load: .clear, rasterSize: rasterSize)
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentTexture(input, index: 0)
            encoder.setVertexBytes(&dimensions, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
            encoder.drawQuadInstances(filters, fragmentBuffer: 0)
            encoder.endEncoding()
            countPass()
            context.reuseTextureAfterEncoding(input)
            input = output
        }
        for tile in tiles {
            let dest = grid.pixelRect(tile.item.grid.rect).renderVector.rounded(.toNearestOrEven)
            let quad = Quad(rect: dest, offset: tile.origin &- SIMD2(Int32(dest.x), Int32(dest.y)))
            placements[tile.item.index] = Placement(texture: input, quad: quad)
        }
    }

    private static func resolution(_ size: PixelSize) -> SIMD2<Int32> {
        SIMD2(Int32(size.width), Int32(size.height))
    }

    private static func schedule(_ tiles: [Tile], taps: inout [Float: BlurKernel.Taps]) -> [[Filter]] {
        var passes: [[Filter]] = []
        var copies: [Filter] = []
        copies.reserveCapacity(tiles.count)
        for tile in tiles {
            var step = 0
            schedule(tile, taps: &taps) { filter in
                if step == passes.count {
                    var pass: [Filter] = []
                    pass.reserveCapacity(tiles.count)
                    pass.append(contentsOf: copies)
                    passes.append(pass)
                }
                passes[step].append(filter)
                step += 1
            }
            let original = resolution(tile.item.grid.size)
            let copy = Filter(origin: tile.origin, input: original, output: original, operation: Operation.reconstruct.rawValue)
            for pass in step..<passes.count { passes[pass].append(copy) }
            copies.append(copy)
        }
        return passes
    }

    private static func schedule(_ tile: Tile, taps: inout [Float: BlurKernel.Taps], emit: (Filter) -> Void) {
        let original = resolution(tile.item.grid.size)
        let sigma = tile.item.sigma
        func append(_ radius: Float, horizontal: Bool, vertical: Bool) {
            guard radius > 0 else { return }
            var size = original
            var factor = SIMD2<Float>(repeating: 1)
            while radius / min(horizontal ? factor.x : .infinity, vertical ? factor.y : .infinity) > 6 {
                let next = (size &+ SIMD2(horizontal ? 1 : 0, vertical ? 1 : 0)) / SIMD2(horizontal ? 2 : 1, vertical ? 2 : 1)
                guard next != size else { break }
                emit(Filter(origin: tile.origin, input: size, output: next, operation: Operation.reduce.rawValue))
                size = next
                factor = SIMD2<Float>(original) / SIMD2<Float>(size)
            }
            for axis in [Operation.horizontal, .vertical] where axis == .horizontal ? horizontal : vertical {
                let coarse = radius / (axis == .horizontal ? factor.x : factor.y)
                let kernel: BlurKernel.Taps
                if let found = taps[coarse] {
                    kernel = found
                } else {
                    kernel = BlurKernel.taps(coarse, step: .zero, box: false, repeatEdge: false, edge: BlurKernel.fullBounds)
                    taps[coarse] = kernel
                }
                emit(Filter(origin: tile.origin, input: size, output: size, operation: axis.rawValue,
                            count: kernel.count, weights: kernel.weights))
            }
            if size != original {
                emit(Filter(origin: tile.origin, input: size, output: original, operation: Operation.reconstruct.rawValue))
            }
        }
        if sigma.x == sigma.y {
            append(sigma.x, horizontal: true, vertical: true)
        } else {
            append(sigma.x, horizontal: true, vertical: false)
            append(sigma.y, horizontal: false, vertical: true)
        }
    }

    static func place(_ quads: [Quad], texture: any MTLTexture, into encoder: any MTLRenderCommandEncoder,
                      size: PixelSize, device: RenderDevice) throws {
        encoder.setRenderPipelineState(try placePipeline(device))
        encoder.setFragmentTexture(texture, index: 0)
        var dimensions = SIMD2(Float(size.width), Float(size.height))
        encoder.setVertexBytes(&dimensions, length: MemoryLayout<SIMD2<Float>>.size, index: 0)
        encoder.drawQuadInstances(quads)
    }

    static func warmUp(_ device: RenderDevice) throws {
        _ = try filterPipeline(device)
        _ = try placePipeline(device)
    }

    private static func filterPipeline(_ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.renderPipeline(fragment: "phasma_tile_filter", source: shader, format: RenderDevice.workingFormat,
                                  sourceOver: false, vertex: "phasma_tile_filter_quad")
    }

    private static func placePipeline(_ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.renderPipeline(fragment: "phasma_tile_place", source: shader, format: RenderDevice.workingFormat,
                                  sourceOver: true, vertex: "phasma_tile_place_quad")
    }

    private static let shader = """
    struct TileFilter {
        int2 origin, inputSize, outputSize;
        uint operation, count;
        float2 weights[17];
    };
    struct TileQuad { float4 rect; int2 offset; };
    struct TileVertex { float4 position [[position]]; uint instance [[flat]]; int2 offset [[flat]]; };
    static inline float4 tile_position(float2 point, float2 size) {
        float2 p = point / size * 2.0 - 1.0;
        return float4(p.x, -p.y, 0.0, 1.0);
    }
    vertex TileVertex phasma_tile_filter_quad(uint v [[vertex_id]], uint i [[instance_id]],
        constant float2 &dimensions [[buffer(0)]], constant TileFilter *items [[buffer(1)]]) {
        float2 p = float2(items[i].origin) + float2(items[i].outputSize) * float2(v & 1, v >> 1);
        return {tile_position(p, dimensions), i, int2(0)};
    }
    vertex TileVertex phasma_tile_place_quad(uint v [[vertex_id]], uint i [[instance_id]],
        constant float2 &dimensions [[buffer(0)]], constant TileQuad *items [[buffer(1)]]) {
        TileQuad q = items[i];
        return {tile_position(q.rect.xy + q.rect.zw * float2(v & 1, v >> 1), dimensions), i, q.offset};
    }
    fragment float4 phasma_tile_place(TileVertex in [[stage_in]], texture2d<float> src [[texture(0)]]) {
        return src.read(uint2(int2(in.position.xy) + in.offset));
    }
    constexpr sampler tile_linear(coord::pixel, address::clamp_to_edge, filter::linear);
    fragment float4 phasma_tile_filter(TileVertex in [[stage_in]], texture2d<half> src [[texture(0)]],
        constant TileFilter *items [[buffer(0)]]) {
        constant TileFilter &u = items[in.instance];
        float2 origin = float2(u.origin), size = float2(u.inputSize);
        float2 p = in.position.xy - origin;
        if (u.operation == 0) {
            float2 center = p / float2(u.outputSize) * size;
            float2 delta = select(float2(0), float2(0.5), u.inputSize != u.outputSize);
            float2 lo = origin + 0.5, hi = origin + size - 0.5;
            center += origin;
            // The reference's reduction clamps to the tile edge, including odd dimensions.
            // Float samples here retain the reference reduction's precision.
            return 0.25 * (float4(src.sample(tile_linear, clamp(center - delta, lo, hi)))
                        + float4(src.sample(tile_linear, clamp(center + delta, lo, hi)))
                        + float4(src.sample(tile_linear, clamp(center + float2(delta.x,-delta.y), lo, hi)))
                        + float4(src.sample(tile_linear, clamp(center + float2(-delta.x,delta.y), lo, hi))));
        }
        if (u.operation == 3) {
            if (all(u.inputSize == u.outputSize)) return float4(src.read(uint2(in.position.xy)));
            float2 q = clamp(p / float2(u.outputSize) * size, 0.5, size - 0.5);
            return float4(src.sample(tile_linear, origin + q));
        }
        float4 sum = float4(src.read(uint2(in.position.xy))) * u.weights[0].y;
        float2 direction = u.operation == 1 ? float2(1,0) : float2(0,1);
        for (uint i = 1; i < u.count; ++i) {
            float2 d = direction * u.weights[i].x;
            // The outer texels are zero. Clamp to their centers to prevent cross-tile reads.
            half4 a = src.sample(tile_linear, origin + max(p - d, -0.5));
            half4 b = src.sample(tile_linear, origin + min(p + d, size + 0.5));
            sum += (float4(a) + float4(b)) * u.weights[i].y;
        }
        return sum;
    }
    """
}
