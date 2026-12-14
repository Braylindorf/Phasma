import CoreGraphics
import CoreVideo
import Foundation
import Testing
import PhasmaCore
import PhasmaTestSupport
@testable import PhasmaRender

enum RenderFixture {
    static let size = PixelSize(width: 32, height: 24)
    static let red = RGBAColor(red: 1, green: 0, blue: 0)
    static let green = RGBAColor(red: 0, green: 1, blue: 0)
    static let blue = RGBAColor(red: 0, green: 0, blue: 1)

    static func layer(_ content: PlannedContent, bounds: Rect, x: Double = 0, y: Double = 0,
                      opacity: Double = 1, masks: [PlannedMask] = [], effects: [PlannedEffect] = []) -> PlannedLayer {
        var contentHasher = ContentHasher()
        contentHasher.combine(bounds)
        switch content {
        case .none: contentHasher.combine("none")
        case .solid(let color, _): contentHasher.combine(color)
        case .vector(let vector): contentHasher.combine(vector.key)
        case .media(let request, _): contentHasher.combine(request.assetID.uuidString); contentHasher.combine(request.time.ticks)
        case .mediaBlend(let first, let second, let weight, _):
            contentHasher.combine(first.assetID.uuidString); contentHasher.combine(first.time.ticks)
            contentHasher.combine(second.time.ticks); contentHasher.combine(weight)
        case .composition(let child): contentHasher.combine(child.key)
        }
        for mask in masks {
            contentHasher.combine(mask.path)
            contentHasher.combine(mask.mode.rawValue)
            contentHasher.combine(mask.feather.x)
            contentHasher.combine(mask.feather.y)
            contentHasher.combine(mask.opacity)
            contentHasher.combine(mask.expansion)
            contentHasher.combine(mask.isInverted)
        }
        for effect in effects {
            contentHasher.combine(effect.typeID)
            for key in effect.params.keys.sorted() {
                contentHasher.combine(key)
                if let value = effect.params[key] { contentHasher.combine(value) }
            }
        }
        let contentKey = contentHasher.finalize()
        contentHasher.combine(x)
        contentHasher.combine(y)
        contentHasher.combine(opacity)
        return PlannedLayer(layerID: UUID(), samples: [
            LayerSample(content: content, bounds: bounds, masks: masks, effects: effects, transform: .translation(Vec3(x, y, 0)),
                        opacity: opacity, contentKey: contentKey, placedKey: contentHasher.finalize())
        ])
    }

    static func solid(_ color: RGBAColor = .white, size: PixelSize = size, x: Double = 0, y: Double = 0,
                      opacity: Double = 1, masks: [PlannedMask] = [], effects: [PlannedEffect] = []) -> PlannedLayer {
        layer(.solid(color, size: size), bounds: size.renderRect, x: x, y: y, opacity: opacity, masks: masks, effects: effects)
    }

    static func vector(_ list: DrawList, seed: UInt64 = 1, x: Double = 0, y: Double = 0) -> PlannedLayer {
        layer(.vector(VectorContent(key: ContentKey(high: 0xab, low: seed), bounds: list.bounds) { list }),
              bounds: list.bounds, x: x, y: y)
    }

    static func invert(blend: Double = 0) -> PlannedEffect {
        PlannedEffect(instanceID: UUID(), typeID: "channel.invert", params: ["blend": .number(blend)])
    }

    static func plan(_ layers: [PlannedLayer], size: PixelSize = size, scale: Double = 1, region: Rect? = nil,
                     shutter: [MediaTime]? = nil) -> FramePlan {
        var hash = ContentHasher()
        hash.combine(size)
        hash.combine(scale)
        for layer in layers {
            hash.combine(layer.blendMode.rawValue)
            hash.combine(layer.drawsInStack)
            hash.combine(layer.isAdjustment)
            hash.combine(layer.preservesTransparency)
            for sample in layer.samples { hash.combine(sample.placedKey) }
        }
        return FramePlan(compositionID: UUID(), request: RenderRequest(time: .zero, scale: scale, region: region),
                         size: size, layers: layers, shutter: shutter, key: hash.finalize())
    }

    static func encoded(_ frame: VideoFrame, _ x: Int, _ y: Int) throws -> SIMD4<Double> {
        let buffer = frame.pixelBuffer
        if frame.pixelFormat == PixelFormats.bgra8 {
            let result = try #require(PixelBuffers.pixel(in: buffer, x: x, y: y))
            return SIMD4(Double(result.r), Double(result.g), Double(result.b), Double(result.a)) / 255
        }
        #expect(frame.pixelFormat == PixelFormats.rgba16Float)
        #expect(CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let address = try #require(CVPixelBufferGetBaseAddress(buffer))
        let p = address.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer) + x * 8).assumingMemoryBound(to: Float16.self)
        return SIMD4(Double(p[0]), Double(p[1]), Double(p[2]), Double(p[3]))
    }

    static func pixels(_ frame: VideoFrame) throws -> [SIMD4<Double>] {
        try (0..<frame.size.height).flatMap { y in try (0..<frame.size.width).map { x in try encoded(frame, x, y) } }
    }

    static func close(_ a: SIMD4<Double>, _ b: SIMD4<Double>, tolerance: Double = 2.0 / 255) -> Bool {
        (0..<4).allSatisfy { abs(a[$0] - b[$0]) <= tolerance }
    }
}

@Suite struct MetalCompositionTests {
    typealias F = RenderFixture
    let renderer: Compositor

    init() throws { renderer = try Compositor() }

    @Test func allBlendModesMatchPremultipliedReference() async throws {
        let b = SIMD3(0.21, 0.66, 0.42), s = SIMD3(0.78, 0.22, 0.62)
        let ab = 0.64, asrc = 0.47
        let bottom = F.solid(RGBAColor(red: b.x, green: b.y, blue: b.z, alpha: ab))
        for mode in BlendMode.allCases {
            var top = F.solid(RGBAColor(red: s.x, green: s.y, blue: s.z, alpha: asrc))
            top.blendMode = mode
            let image = try await renderer.render(F.plan([bottom, top]), sources: SourceFrames(), options: .init(highPrecision: true))
            let actual = try F.encoded(image, 10, 10)
            #expect(F.close(actual, BlendReference.compose(b, s, ab, asrc, mode), tolerance: 0.004), "Mode \(mode.rawValue): \(actual)")
        }
    }

    @Test func mattesShareAHiddenProviderAndUseItsOwnMatte() async throws {
        let full = F.size
        var gate = F.solid(size: PixelSize(width: 12, height: full.height))
        gate.drawsInStack = false
        var provider = F.solid(F.green, opacity: 0.5)
        provider.drawsInStack = false
        provider.matte = PlannedMatte(providerIndex: 0)
        var top = F.solid(F.red, size: PixelSize(width: 32, height: 12))
        top.matte = PlannedMatte(providerIndex: 1)
        var bottom = F.solid(F.blue, size: PixelSize(width: 32, height: 12), y: 12)
        bottom.matte = PlannedMatte(providerIndex: 1, channel: .luma, isInverted: true)
        let frame = try await renderer.render(F.plan([gate, provider, top, bottom]), sources: SourceFrames())
        #expect(F.close(try F.encoded(frame, 6, 5), SIMD4(0.5, 0, 0, 0.5)))
        #expect(try F.encoded(frame, 18, 5) == .zero)
        let inverted = 1 - 0.7152 * 0.5
        #expect(F.close(try F.encoded(frame, 6, 18), SIMD4(0, 0, inverted, inverted)))
        #expect(try F.encoded(frame, 18, 18) == SIMD4(0, 0, 1, 1))
        provider.samples[0].isActive = false
        let missing = try await renderer.render(F.plan([gate, provider, top, bottom]), sources: SourceFrames())
        #expect(try F.encoded(missing, 6, 5) == .zero)
        #expect(try F.encoded(missing, 6, 18) == SIMD4(0, 0, 1, 1))
    }

    @Test func adjustmentPrefixIsReadOnlyAndSurvivesATitleMove() async throws {
        let backdrop = F.solid(F.red)
        var adjustment = F.solid(size: .init(width: 20, height: 24), opacity: 0.5, effects: [F.invert()])
        adjustment.isAdjustment = true
        let title = F.solid(F.blue, size: .init(width: 4, height: 4), x: 5, y: 5)
        let first = try await renderer.measuredRender(F.plan([backdrop, adjustment, title]), sources: SourceFrames())
        #expect(first.counts.adjustments == 1)
        #expect(F.close(try F.encoded(first.frame, 2, 2), SIMD4(0.5, 0.5, 0.5, 1)))
        #expect(try F.encoded(first.frame, 24, 2) == SIMD4(1, 0, 0, 1))
        let moved = F.solid(F.blue, size: .init(width: 4, height: 4), x: 12, y: 12)
        let next = F.plan([backdrop, adjustment, moved])
        let warm = try await renderer.measuredRender(next, sources: SourceFrames())
        #expect(warm.counts.adjustments == 0 && warm.counts.cacheHits >= 1)
        #expect(F.close(try F.encoded(warm.frame, 5, 5), SIMD4(0.5, 0.5, 0.5, 1)))
        let titlePixel = try F.encoded(warm.frame, 12, 12)
        #expect(titlePixel == SIMD4(0, 0, 1, 1))
        renderer.setLayerCacheBudget(bytes: 0)
        let cold = try await renderer.measuredRender(next, sources: SourceFrames())
        #expect(cold.counts.adjustments == 1)
        #expect(try F.pixels(cold.frame) == F.pixels(warm.frame))
    }

    @Test func projectivePlacementUsesThePlaneHomographyAndPreservesAlpha() async throws {
        var layer = F.solid(F.red, size: .init(width: 12, height: 12), opacity: 0.5)
        layer.samples[0].transform = Matrix4(SIMD4(1, 0, 0, 0.05), SIMD4(0, 1, 0, 0),
                                             SIMD4(0, 0, 1, 0), SIMD4(8, 4, 0, 1))
        let sample = layer.samples[0]
        let frame = try await renderer.render(F.plan([layer]), sources: SourceFrames(), options: .init(highPrecision: true))
        let center = sample.transform.apply(Vec2(6, 6))
        #expect(F.close(try F.encoded(frame, Int(center.x), Int(center.y)), SIMD4(0.5, 0, 0, 0.5)))
        #expect(try F.encoded(frame, 18, 9) == .zero)
        layer.preservesTransparency = true
        let b = F.solid(F.blue, opacity: 0.4)
        let atop = try await renderer.render(F.plan([b, layer]), sources: SourceFrames(), options: .init(highPrecision: true))
        #expect(F.close(try F.encoded(atop, Int(center.x), Int(center.y)), SIMD4(0.2, 0, 0.2, 0.4)))
    }

    @Test func regionKeepsOutputDimensionsAndOutsideUsesRequestedBackground() async throws {
        let frame = try await renderer.render(
            F.plan([F.solid(F.red)], scale: 0.5, region: .init(x: 4, y: 8, width: 12, height: 12)), sources: SourceFrames()
        )
        #expect(frame.size == .init(width: 16, height: 12))
        #expect(try F.encoded(frame, 3, 5) == SIMD4(1, 0, 0, 1))
        #expect(try F.encoded(frame, 1, 5) == .zero)
        #expect(try F.encoded(frame, 8, 5) == .zero)
        #expect(CVPixelBufferGetIOSurface(frame.pixelBuffer) != nil)
    }

    @Test func maskModesOpacityExpansionAndFeatherMatchScalarCoverage() async throws {
        let path = BezierPath.rectangle(Rect(x: 8, y: 0, width: 16, height: 24))
        for mode in MaskMode.allCases {
            let first = PlannedMask(path: path, opacity: 0.3)
            let second = PlannedMask(path: path, mode: mode, isInverted: false, opacity: 0.6)
            let image = try await renderer.render(F.plan([F.solid(masks: [first, second])]), sources: SourceFrames())
            let expected: Double = switch mode {
            case .none: 0.3
            case .add: 0.3 + 0.6 - 0.3 * 0.6
            case .subtract: 0.3 * (1 - 0.6)
            case .intersect: 0.3 * 0.6
            case .lighten: 0.6
            case .darken: 0.3
            case .difference: 0.3 + 0.6 - 2 * 0.3 * 0.6
            }
            #expect(abs(try F.encoded(image, 12, 10).w - expected) < 2.0 / 255, "Mode \(mode.rawValue)")
        }
        let mask = PlannedMask(path: path, feather: Vec2(4, 0), expansion: 1)
        let frame = try await renderer.render(F.plan([F.solid(masks: [mask])]), sources: SourceFrames(), options: .init(highPrecision: true))
        let weights = (-6...6).map { exp(-0.5 * pow(Double($0) / 2, 2)) }
        for x in 3...15 {
            var sum = 0.0
            for i in -6...6 where (7..<25).contains(x + i) { sum += weights[i + 6] }
            #expect(abs(try F.encoded(frame, x, 12).w - sum / weights.reduce(0, +)) < 0.002)
        }
        let shrink = PlannedMask(path: path, mode: .subtract, isInverted: true, expansion: -1)
        let shrunken = try await renderer.render(F.plan([F.solid(masks: [shrink])]), sources: SourceFrames())
        #expect(try F.encoded(shrunken, 8, 12).w == 0 && F.encoded(shrunken, 9, 12).w == 1)
    }

    @Test func isolatedAndOverlappingShuttersMatchFullStackOracle() async throws {
        let size = PixelSize(width: 8, height: 7)
        let base = F.solid(F.blue, opacity: 0.65)
        func motion(_ color: RGBAColor, at start: Double) -> PlannedLayer {
            var layer = F.solid(color, size: size, x: start + 0.5, y: 5, opacity: 0.8)
            layer.samples = [layer.samples[0], F.solid(color, size: size, x: start + 2.5, y: 5, opacity: 0.8).samples[0]]
            return layer
        }
        let shutter = [MediaTime.zero, MediaTime(seconds: 0.01)]
        let options = RenderOptions(highPrecision: true)
        for (start, expectedStacks, expectedIsolations) in [(20.0, 0, 2), (8, 2, 0)] {
            let layers = [base, motion(F.red, at: 4), motion(F.green, at: start)]
            let measured = try await renderer.measuredRender(F.plan(layers, shutter: shutter), sources: SourceFrames(), options: options)
            #expect(measured.counts.shutterStacks == expectedStacks && measured.counts.isolatedShutters == expectedIsolations)
            var pictures: [[SIMD4<Double>]] = []
            for i in shutter.indices {
                let samples = layers.map {
                    var layer = $0
                    layer.samples = [$0.samples[$0.samples.count > 1 ? i : 0]]
                    return layer
                }
                pictures.append(try F.pixels(await renderer.render(F.plan(samples), sources: SourceFrames(), options: options)))
            }
            let matching = zip(try F.pixels(measured.frame), zip(pictures[0], pictures[1])).allSatisfy { actual, oracle in
                F.close(actual, (oracle.0 + oracle.1) / 2, tolerance: 0.002)
            }
            let movingEdge = try F.encoded(measured.frame, 4, 7).x
            #expect(matching, "Fixture start position \(start)")
            #expect(abs(movingEdge - 0.2) < 0.002)
        }
    }

    @Test func nestedShutterFollowsTheParentSampleIndex() async throws {
        let times = [MediaTime.zero, MediaTime(seconds: 0.01)]
        let a = F.solid(F.red, size: .init(width: 4, height: 4))
        let b = F.solid(F.red, size: .init(width: 4, height: 4), x: 6)
        var moving = a
        moving.samples = [a.samples[0], b.samples[0]]
        let child = F.plan([moving], size: .init(width: 10, height: 8), shutter: times)
        var parent = F.layer(.composition(child), bounds: child.size.renderRect)
        parent.samples = [parent.samples[0], F.layer(.composition(child), bounds: child.size.renderRect, x: 8).samples[0]]
        let output = try await renderer.render(F.plan([parent], shutter: times), sources: SourceFrames())
        let first = try F.encoded(output, 2, 2).x
        #expect(abs(first - 0.5) < 2.0 / 255)
        #expect(try F.encoded(output, 7, 2) == .zero)
        #expect(try F.encoded(output, 9, 2) == .zero)
        let last = try F.encoded(output, 15, 2).x
        #expect(abs(last - 0.5) < 2.0 / 255)
    }

    @Test func cacheDeduplicatesConcurrentContentAndEvictsByByteBudget() async throws {
        let count = CountingDrawList()
        let bounds = Rect(x: 0, y: 0, width: 16, height: 16)
        let content = VectorContent(key: ContentKey(high: 3, low: 7), bounds: bounds) { count.make(bounds) }
        let l0 = F.layer(.vector(content), bounds: bounds, x: 1, effects: [F.invert()])
        let l1 = F.layer(.vector(content), bounds: bounds, x: 9, effects: [F.invert()])
        async let a = renderer.measuredRender(F.plan([l0]), sources: SourceFrames())
        async let b = renderer.measuredRender(F.plan([l1]), sources: SourceFrames())
        let (first, second) = try await (a, b)
        #expect(count.calls == 1)
        #expect(first.counts.effects + second.counts.effects == 1)
        #expect(renderer.cacheUsage.layerCacheBytes > 0)
        renderer.setLayerCacheBudget(bytes: 1)
        #expect(renderer.cacheUsage.layerCacheBytes == 0)
        let cold = try await renderer.render(F.plan([l1]), sources: SourceFrames())
        #expect(count.calls == 2)
        #expect(try F.pixels(cold) == F.pixels(second.frame))
    }

    @Test func cachedAndColdFramesMatchAfterDeterministicEdits() async throws {
        let cold = try Compositor()
        cold.setLayerCacheBudget(bytes: 0)
        let rect = Rect(x: 0, y: 0, width: 12, height: 12)
        let list = DrawList(nodes: [.fill(DrawFill(path: .ellipse(in: rect), paint: .solid(F.green)))], bounds: rect)
        var seed: UInt64 = 7
        for edit in 0..<10 {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            let x = Double((seed >> 32) % 11) + 0.25, y = Double((seed >> 26) % 7)
            let layer = F.vector(list, x: x, y: y)
            let top = F.solid(F.red, size: .init(width: 7, height: 12), x: y, y: x, opacity: Double(edit) / 10)
            let plan = F.plan([layer, top], scale: edit.isMultiple(of: 2) ? 1 : 0.5)
            let p = try await renderer.render(plan, sources: SourceFrames())
            let q = try await cold.render(plan, sources: SourceFrames())
            #expect(try F.pixels(p) == F.pixels(q))
        }
    }

    @Test func straightAlphaIsAssociatedBeforeResamplingAndQuarterTurn() async throws {
        let size = PixelSize(width: 4, height: 2)
        let source = try PixelBuffers.make(size: size)
        try Self.writeStraightAlpha(source)
        let request = MediaFrameRequest(assetID: UUID(), time: .zero)
        let frame = VideoFrame(pixelBuffer: source, time: .zero, rotationDegrees: 90)
        let layerSize = PixelSize(width: 2, height: 4)
        var layer = F.layer(.media(request, size: layerSize), bounds: layerSize.renderRect, x: 8, y: 4)
        layer.samples[0].transform = .translation(Vec3(8, 4, 0)) * .scale(Vec3(3, 3, 1))
        let result = try await renderer.render(F.plan([layer]), sources: SourceFrames([request: frame]))
        let top = try F.encoded(result, 11, 6)
        let bottom = try F.encoded(result, 11, 14)
        #expect(top == SIMD4(1, 0, 0, 1))
        #expect(bottom == .zero)
        for y in 9...12 {
            let edge = try F.encoded(result, 11, y)
            #expect(edge.y == 0 && edge.z == 0 && abs(edge.x - edge.w) < 2.0 / 255)
        }
    }

    private static func writeStraightAlpha(_ buffer: CVPixelBuffer) throws {
        CVBufferSetAttachment(buffer, kCVImageBufferAlphaChannelModeKey, kCVImageBufferAlphaChannelMode_StraightAlpha, .shouldPropagate)
        #expect(CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        for y in 0..<2 {
            let row = base.advanced(by: y * CVPixelBufferGetBytesPerRow(buffer)).assumingMemoryBound(to: UInt32.self)
            row[0] = 0xFFFF_0000
            row[1] = 0xFFFF_0000
            row[2] = 0x0000_FF00
            row[3] = 0x0000_FF00
        }
    }

    @Test func videoRangePlanesAndSourceConversionKeepRec709Codes() async throws {
        let size = PixelSize(width: 18, height: 14)
        for tenBit in [false, true] {
            let planar = try await renderer.renderYUV(F.plan([F.solid(F.red, size: size)], size: size), sources: SourceFrames(), tenBit: tenBit)
            let codes = try Self.codes(in: planar.pixelBuffer, tenBit: tenBit)
            #expect(codes == (tenBit ? 250 : 63, tenBit ? 409 : 102, tenBit ? 960 : 240))
            let request = MediaFrameRequest(assetID: UUID(), time: .zero)
            let layer = F.layer(.media(request, size: size), bounds: size.renderRect)
            let output = try await renderer.render(F.plan([layer], size: size), sources: SourceFrames([request: planar]))
            #expect(F.close(try F.encoded(output, 8, 7), SIMD4(1, 0, 0, 1), tolerance: 3.0 / 255))
        }
    }

    private static func codes(in buffer: CVPixelBuffer, tenBit: Bool) throws -> (Int, Int, Int) {
        #expect(CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let y = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0))
        let uv = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 1))
        if tenBit { return (Int(y.load(as: UInt16.self) >> 6), Int(uv.load(as: UInt16.self) >> 6), Int(uv.load(fromByteOffset: 2, as: UInt16.self) >> 6)) }
        return (Int(y.load(as: UInt8.self)), Int(uv.load(as: UInt8.self)), Int(uv.load(fromByteOffset: 1, as: UInt8.self)))
    }
}

private final class CountingDrawList: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var calls: Int { lock.withLock { count } }
    func make(_ rect: Rect) -> DrawList {
        lock.withLock { count += 1 }
        return DrawList(nodes: [.fill(DrawFill(path: .ellipse(in: rect), paint: .solid(.white)))], bounds: rect)
    }
}

private enum BlendReference {
    static func compose(_ b: SIMD3<Double>, _ s: SIMD3<Double>, _ ba: Double, _ sa: Double, _ mode: BlendMode) -> SIMD4<Double> {
        switch mode {
        case .stencilAlpha, .stencilLuma, .silhouetteAlpha, .silhouetteLuma:
            let value = mode == .stencilLuma || mode == .silhouetteLuma ? sa * (s.x * 0.2126 + s.y * 0.7152 + s.z * 0.0722) : sa
            let coverage = mode == .silhouetteAlpha || mode == .silhouetteLuma ? 1 - value : value
            return SIMD4(b.x, b.y, b.z, 1) * (ba * coverage)
        default:
            let rgb = b * (ba * (1 - sa)) + s * (sa * (1 - ba)) + blend(b, s, mode) * (ba * sa)
            return SIMD4(rgb.x, rgb.y, rgb.z, sa + ba - sa * ba)
        }
    }

    private static func blend(_ b: SIMD3<Double>, _ s: SIMD3<Double>, _ mode: BlendMode) -> SIMD3<Double> {
        switch mode {
        case .darkerColor: return b.sum() < s.sum() ? b : s
        case .lighterColor: return b.sum() > s.sum() ? b : s
        case .hue: return withLum(withSat(s, sat(b)), lum(b))
        case .saturation: return withLum(withSat(b, sat(s)), lum(b))
        case .color: return withLum(s, lum(b))
        case .luminosity: return withLum(b, lum(s))
        default: return SIMD3(channel(b.x, s.x, mode), channel(b.y, s.y, mode), channel(b.z, s.z, mode))
        }
    }

    private static func channel(_ b: Double, _ s: Double, _ mode: BlendMode) -> Double {
        switch mode {
        case .normal: s
        case .darken: min(b, s)
        case .multiply: b * s
        case .colorBurn: max(0, 1 - (1 - b) / s)
        case .linearBurn: max(0, b + s - 1)
        case .add: b + s
        case .lighten: max(b, s)
        case .screen: 1 - (1 - b) * (1 - s)
        case .colorDodge: min(1, b / (1 - s))
        case .overlay: channel(s, b, .hardLight)
        case .hardLight: s < 0.5 ? 2 * b * s : 1 - 2 * (1 - b) * (1 - s)
        case .softLight: s <= 0.5 ? b - (1 - 2 * s) * b * (1 - b) : b + (2 * s - 1) * ((b <= 0.25 ? ((16 * b - 12) * b + 4) * b : sqrt(b)) - b)
        case .linearLight: max(0, min(1, b + 2 * s - 1))
        case .vividLight: s < 0.5 ? channel(b, 2 * s, .colorBurn) : channel(b, 2 * s - 1, .colorDodge)
        case .pinLight: s < 0.5 ? min(b, 2 * s) : max(b, 2 * s - 1)
        case .hardMix: b + s < 1 ? 0 : 1
        case .difference: abs(b - s)
        case .exclusion: b + s - 2 * b * s
        case .subtract: b - s
        case .divide: b / s
        default: 0
        }
    }

    private static func lum(_ c: SIMD3<Double>) -> Double { 0.30 * c.x + 0.59 * c.y + 0.11 * c.z }
    private static func sat(_ c: SIMD3<Double>) -> Double { c.max() - c.min() }
    private static func withSat(_ c: SIMD3<Double>, _ value: Double) -> SIMD3<Double> {
        sat(c) == 0 ? .zero : (c - c.min()) * value / sat(c)
    }
    private static func withLum(_ source: SIMD3<Double>, _ value: Double) -> SIMD3<Double> {
        var c = source + (value - lum(source))
        let lo = c.min(), hi = c.max()
        if lo < 0 { c = value + (c - value) * value / (value - lo) }
        if hi > 1 { c = value + (c - value) * (1 - value) / (hi - value) }
        return c
    }
}
