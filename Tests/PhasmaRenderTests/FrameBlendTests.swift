import CoreVideo
import Foundation
import PhasmaCore
import Testing
@testable import PhasmaRender

@Suite struct FrameBlendTests {
    private typealias F = RenderFixture
    private let renderer: Compositor
    private let pair = FrameBlendFixture()

    init() throws { renderer = try Compositor() }

    @Test(arguments: [false, true])
    func mixesInThePlanDomain(linear: Bool) async throws {
        let a = try pair.rgba { _, _ in SIMD4(1, 0, 0, 1) }
        let b = try pair.rgba { _, _ in SIMD4(0, 0, 1, 1) }
        var plan = F.plan([pair.layer()])
        plan.blendDomain = linear ? .linear : .display
        let result = try await renderer.render(plan, sources: pair.sources(a, b), options: .init(highPrecision: true))
        let expected = linear ? SIMD4(Self.encode709(0.75), 0, Self.encode709(0.25), 1) : SIMD4(0.75, 0, 0.25, 1)
        #expect(F.close(try F.encoded(result, 15, 7), expected, tolerance: 0.002))
    }

    @Test(arguments: [false, true])
    func mixesPremultipliedBeforeLevelsAndAppliesMaskOnce(linear: Bool) async throws {
        let a = try pair.rgba { _, _ in SIMD4(0.25, 0, 0, 0.25) }
        let b = try pair.rgba { _, _ in SIMD4(0, 0, 0.75, 0.75) }
        let mask = PlannedMask(path: .rectangle(Rect(x: 0, y: 0, width: 16, height: 24)), opacity: 0.5)
        let levels = PlannedEffect(instanceID: UUID(), typeID: "color.levels", params: ["rgbGamma": .number(2)])
        var plan = F.plan([pair.layer(masks: [mask], effects: [levels])])
        plan.blendDomain = linear ? .linear : .display
        let sources = pair.sources(a, b)
        let options = RenderOptions(highPrecision: true)
        let first = try await renderer.measuredRender(plan, sources: sources, options: options)
        // Both channels contribute 0.1875 premultiplied, hence 0.5 straight before Levels.
        let alpha = 0.375 * 0.5
        let graded = sqrt(linear ? Self.encode709(0.5) : 0.5) * alpha
        let pixel = try F.encoded(first.frame, 8, 12)
        #expect(F.close(pixel, SIMD4(graded, 0, graded, alpha), tolerance: 0.002))
        #expect(abs(pixel.x - alpha * 0.5) > 0.03) // Levels applied to each source would leave 0 and 1 untouched.
        #expect(try F.encoded(first.frame, 24, 12) == .zero)
        #expect(first.counts.effects == 1)
        let repeatFrame = try await renderer.measuredRender(plan, sources: sources, options: options)
        #expect(repeatFrame.counts.cacheHits > 0 && repeatFrame.counts.media == 0 && repeatFrame.counts.effects == 0)
        #expect(try F.pixels(repeatFrame.frame) == F.pixels(first.frame))
        renderer.setLayerCacheBudget(bytes: 0)
        let uncached = try await renderer.render(plan, sources: sources, options: options)
        #expect(try F.pixels(repeatFrame.frame) == F.pixels(uncached))
    }

    @Test func missingEitherSourceLeavesTheLayerOutEvenWithAWarmCache() async throws {
        let red = try pair.rgba { _, _ in SIMD4(1, 0, 0, 1) }
        let blue = try pair.rgba { _, _ in SIMD4(0, 0, 1, 1) }
        var stencil = pair.layer()
        stencil.blendMode = .stencilAlpha
        let plan = F.plan([F.solid(F.green), stencil])
        let full = try await renderer.measuredRender(plan, sources: pair.sources(red, blue))
        #expect(full.counts.media == 1)
        let bytes = renderer.cacheUsage.layerCacheBytes
        for partial in [SourceFrames([pair.first: red]), SourceFrames([pair.second: blue])] {
            let result = try await renderer.measuredRender(plan, sources: partial)
            #expect(try F.encoded(result.frame, 5, 8) == SIMD4(0, 1, 0, 1))
            #expect(result.counts.media == 0 && result.counts.cacheHits == 0)
            #expect(renderer.cacheUsage.layerCacheBytes == bytes)
        }
    }

    @Test func interactiveNearbySourcesNeitherReadNorPoisonTheExactCache() async throws {
        let a = try pair.rgba { _, _ in SIMD4(1, 0, 0, 1) }
        let b = try pair.rgba { _, _ in SIMD4(0, 0, 1, 1) }
        let nearby = try pair.rgba { _, _ in SIMD4(0, 1, 0, 1) }
        let exact = F.plan([pair.layer()])
        var draft = exact
        draft.request.intent = .interactive
        let options = RenderOptions(highPrecision: true)
        for _ in 0..<2 {
            let interactive = try await renderer.measuredRender(draft, sources: pair.sources(nearby, b), options: options)
            #expect(F.close(try F.encoded(interactive.frame, 5, 8), SIMD4(0, 0.75, 0.25, 1), tolerance: 0.002))
            let preview = try await renderer.render(exact, sources: pair.sources(a, b), options: options)
            #expect(F.close(try F.encoded(preview, 5, 8), SIMD4(0.75, 0, 0.25, 1), tolerance: 0.002))
        }
    }

    @Test(arguments: [BlendMode.normal, .add])
    func shutterSharesMixAcrossDifferentMaskSamplesWithoutALayerCache(mode: BlendMode) async throws {
        renderer.setLayerCacheBudget(bytes: 0)
        let a = try pair.rgba { _, _ in SIMD4(1, 0, 0, 1) }
        let b = try pair.rgba { _, _ in SIMD4(0, 0, 1, 1) }
        let size = PixelSize(width: 8, height: 8)
        let path = BezierPath.rectangle(size.renderRect)
        let l = pair.layer(size: size, masks: [PlannedMask(path: path, opacity: 0.5)])
        let r = pair.layer(size: size, x: 12, masks: [PlannedMask(path: path)])
        var layer = l
        layer.blendMode = mode
        layer.samples = [l.samples[0], r.samples[0]]
        #expect(layer.samples[0].contentKey != layer.samples[1].contentKey)
        let plan = F.plan([layer], shutter: [.zero, MediaTime(seconds: 0.01)])
        let result = try await renderer.measuredRender(plan, sources: pair.sources(a, b), options: .init(highPrecision: true))
        #expect(result.counts.isolatedShutters == (mode == .normal ? 1 : 0))
        #expect(result.counts.shutterStacks == (mode == .normal ? 0 : 2))
        #expect(result.counts.media == 1)
        #expect(F.close(try F.encoded(result.frame, 4, 4), SIMD4(0.75, 0, 0.25, 1) * 0.25, tolerance: 0.002))
        #expect(F.close(try F.encoded(result.frame, 16, 4), SIMD4(0.75, 0, 0.25, 1) * 0.5, tolerance: 0.002))
        #expect(try F.encoded(result.frame, 9, 4) == .zero)
    }

    @Test func mixesEightAndTenBitSourcesWithDifferentTagsAndDeliversYUV() async throws {
        var gradient = try pair.rgba { x, _ in SIMD4(Float(x) / 32, 0, 0, 1) }
        let gradientPlan = F.plan([F.layer(.media(pair.first, size: F.size), bounds: F.size.renderRect)])
        gradient = try await renderer.renderYUV(gradientPlan, sources: SourceFrames([pair.first: gradient]), tenBit: false)
        let blue = try await renderer.renderYUV(F.plan([F.solid(RGBAColor(red: 0, green: 0, blue: 0.5))]),
                                               sources: SourceFrames(), tenBit: true)
        var srgb = blue.color
        srgb.transfer = .srgb
        let taggedBlue = VideoFrame(pixelBuffer: blue.pixelBuffer, time: blue.time, color: srgb)
        let sources = pair.sources(gradient, taggedBlue)
        var plan = F.plan([pair.layer()])
        plan.request.intent = .final
        let options = RenderOptions(highPrecision: true)
        let result = try await renderer.render(plan, sources: sources, options: options)
        for x in [4, 12, 26] {
            let blue = Self.encode709(pow((0.5 + 0.055) / 1.055, 2.4))
            let expected = SIMD4(Double(x) / 32 * 0.75, 0, blue * 0.25, 1)
            #expect(F.close(try F.encoded(result, x, 8), expected, tolerance: 0.006))
        }
        // Reimport the rendered planes and check that the encoded result contains the same blend.
        for tenBit in [false, true] {
            let yuv = try await renderer.renderYUV(plan, sources: sources, tenBit: tenBit)
            #expect(yuv.pixelFormat == (tenBit ? PixelFormats.yuv10 : PixelFormats.yuv8))
            let request = MediaFrameRequest(assetID: UUID(), time: .zero)
            let layer = F.layer(.media(request, size: F.size), bounds: F.size.renderRect)
            let decoded = try await renderer.render(F.plan([layer]), sources: SourceFrames([request: yuv]), options: options)
            #expect(F.close(try F.encoded(decoded, 12, 8), try F.encoded(result, 12, 8), tolerance: 0.012))
        }
    }

    @Test func differingConversionGridsMixAtDraftResolution() async throws {
        let small = PixelSize(width: 12, height: 8)
        let a = try pair.rgba { _, _ in SIMD4(0.5, 0, 0, 0.5) }
        let b = try pair.rgba(size: small) { _, _ in SIMD4(0, 0, 1, 1) }
        var plan = F.plan([pair.layer()], scale: 0.5)
        plan.request.intent = .interactive
        let frame = try await renderer.render(plan, sources: pair.sources(a, b), options: .init(highPrecision: true))
        #expect(frame.size == PixelSize(width: 16, height: 12))
        #expect(F.close(try F.encoded(frame, 7, 4), SIMD4(0.375, 0, 0.25, 0.625), tolerance: 0.002))
    }

    private static func encode709(_ light: Double) -> Double {
        light < 0.018 ? light * 4.5 : 1.099 * pow(light, 0.45) - 0.099
    }
}

struct FrameBlendFixture {
    let first: MediaFrameRequest
    let second: MediaFrameRequest

    init() {
        let asset = UUID()
        first = MediaFrameRequest(assetID: asset, time: .zero)
        second = MediaFrameRequest(assetID: asset, time: MediaTime(seconds: 1 / 30.0))
    }

    func sources(_ a: VideoFrame, _ b: VideoFrame) -> SourceFrames { SourceFrames([first: a, second: b]) }

    func layer(size: PixelSize = RenderFixture.size, x: Double = 0,
               masks: [PlannedMask] = [], effects: [PlannedEffect] = []) -> PlannedLayer {
        RenderFixture.layer(.mediaBlend(first: first, second: second, weight: 0.25, size: size),
                            bounds: size.renderRect, x: x, masks: masks, effects: effects)
    }

    func rgba(size: PixelSize = RenderFixture.size, pixels: (Int, Int) -> SIMD4<Float>) throws -> VideoFrame {
        let buffer = try PixelBuffers.make(size: size, format: PixelFormats.rgba16Float)
        try #require(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        for y in 0..<size.height {
            let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: SIMD4<Float16>.self)
            for x in 0..<size.width { row[x] = SIMD4<Float16>(pixels(x, y)) }
        }
        return VideoFrame(pixelBuffer: buffer, time: .zero)
    }
}
