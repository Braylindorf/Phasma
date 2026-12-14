import Foundation
import PhasmaCore
import simd
import Testing
@testable import PhasmaRender

@Suite(.serialized)
struct AnimatedTextAllocationTests {
    @Test(arguments: [1, 8])
    func allMissesReuseAtlasAndTextureStorage(sampleCount: Int) async throws {
        let device = try RenderDevice.shared()
        let pool = TexturePool(device: device.device)
        let compositor = try Compositor(textures: pool)
        let cold = try Compositor(textures: TexturePool(device: device.device))
        cold.setLayerCacheBudget(bytes: 0)
        let options = RenderOptions(highPrecision: true)
        let layerID = UUID(), compositionID = UUID()
        let glyphCount = 130
        let size = PixelSize(width: 448, height: 384)
        let warmCount = 12
        var previous: [SIMD4<Float>]?
        var allocations = 0, pages = 0
        var last: FramePlan?

        for frame in 0..<72 {
            if frame == warmCount {
                allocations = pool.allocations
                pages = compositor.coverageAtlasPageAllocations
            }
            let samples: [LayerSample] = (0..<sampleCount).map { index in
                let ordinal = frame * 8 + index
                let shift = Double(ordinal + 1) / 4096
                let bounds = Rect(x: 2, y: 4, width: Double(337 + frame % 17), height: Double(278 + frame % 11))
                let nodes = (0..<glyphCount).map { glyph in
                    let rect = Rect(x: Double(41 + glyph % 13 * 20) + shift,
                                    y: Double(43 + glyph / 13 * 21), width: 12 + Double(glyph) / 256, height: 11)
                    let fill = DrawNode.fill(DrawFill(path: .ellipse(in: rect), paint: .solid(.white), opacity: 0.8))
                    return sampleCount == 1 ? fill : .blurred(radius: Vec2(8, 8), children: [fill])
                }
                let key = ContentKey(high: 701, low: UInt64(ordinal))
                let list = DrawList(nodes: nodes, bounds: bounds)
                return LayerSample(content: .vector(VectorContent(key: key, bounds: bounds) { list }),
                                   bounds: bounds, transform: .translation(Vec3(0.375, 0.625, 0)), contentKey: key)
            }
            let time = FrameRate.fps30.time(ofFrame: frame)
            let shutter = (0..<sampleCount).map { time + MediaTime(ticks: Int64($0)) }
            let layer = PlannedLayer(layerID: layerID, samples: samples)
            let plan = FramePlan(compositionID: compositionID, request: RenderRequest(time: time, intent: .final),
                                 size: size, layers: [layer], shutter: shutter)
            last = plan
            let result = try await compositor.measuredRender(plan, sources: .init(), options: options)
            #expect(result.atlasMisses == glyphCount * sampleCount)
            #expect(result.atlasHits == 0)
            if frame >= warmCount {
                #expect(pool.allocations == allocations, "Texture pool grew at frame \(frame)")
                #expect(compositor.coverageAtlasPageAllocations == pages, "Persistent atlas grew at frame \(frame)")
            }
            if [12, 31, 32, 71].contains(frame) {
                cold.purgeCoverageAtlas()
                let reference = try await FrameEncoder.$usesPooledVectorBacking.withValue(false) {
                    try await cold.render(plan, sources: .init(), options: options)
                }
                let pixels = try TextRenderFixture.pixels(result.frame)
                #expect(try pixels == TextRenderFixture.pixels(reference), "Pixels differed at frame \(frame)")
                if let previous { #expect(pixels != previous) }
                previous = pixels
            }
        }

        let held = try #require(last)
        _ = try await compositor.render(held, sources: .init(), options: options)
        let cached = try await compositor.measuredRender(held, sources: .init(), options: options)
        #expect(cached.counts.cacheHits == sampleCount)
        #expect(cached.counts.vectors == 0)
        #expect(try TextRenderFixture.pixels(cached.frame) == previous)
    }
}
