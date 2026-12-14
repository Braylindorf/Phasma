import CoreGraphics
import Foundation
import PhasmaCore
import Testing
@testable import PhasmaRender

@Suite struct RoundTwoCompositionTests {
    typealias F = RenderFixture
    let renderer: Compositor

    init() throws { renderer = try Compositor() }

    @Test func linearTransferOccursAfterSourceOverAndShutterAveraging() async throws {
        let white = F.solid(.white, opacity: 0.5)
        let dark = F.solid(.black)
        let options = RenderOptions(highPrecision: true)
        var plan = F.plan([dark, white])
        let display = try await renderer.render(plan, sources: .init(), options: options)
        #expect(abs(try F.encoded(display, 9, 9).x - 0.5) < 0.002)
        plan.blendDomain = .linear
        let linear = try await renderer.render(plan, sources: .init(), options: options)
        let halfLight = 1.099 * pow(0.5, 0.45) - 0.099
        #expect(abs(try F.encoded(linear, 9, 9).x - halfLight) < 0.002)

        var bar = F.solid(.white, size: PixelSize(width: 8, height: 24))
        var moved = bar.samples[0]
        moved.transform = .translation(Vec3(16, 0, 0))
        bar.samples.append(moved)
        plan.layers = [dark, bar]
        plan.shutter = [.zero, FrameRate.fps30.frameDuration]
        let motion = try await renderer.render(plan, sources: .init(), options: options)
        #expect(abs(try F.encoded(motion, 4, 9).x - halfLight) < 0.002)
        #expect(try F.encoded(motion, 12, 9).x == 0)
    }

    @Test func nestedCompositionsKeepTheirOwnBlendDomain() async throws {
        var child = F.plan([F.solid(.black), F.solid(.white, opacity: 0.5)])
        child.blendDomain = .linear
        var parent = F.plan([F.layer(.composition(child), bounds: child.size.renderRect)])
        let options = RenderOptions(highPrecision: true)
        let border = try await renderer.render(parent, sources: .init(), options: options)
        parent.blendDomain = .linear
        let same = try await renderer.render(parent, sources: .init(), options: options)
        #expect(F.close(try F.encoded(border, 9, 9), try F.encoded(same, 9, 9), tolerance: 0.002))
        #expect(abs(try F.encoded(same, 9, 9).x - 0.7055) < 0.002)
    }

    @Test func mappedMatteReadsHiddenFinalProviderInConsumerCoordinates() async throws {
        let effect = PlannedEffect(instanceID: UUID(), typeID: "channel.setMatte",
                                   params: ["channel": .choice(3)], layerInputs: ["matte": 1])
        var consumer = F.solid(F.red, size: PixelSize(width: 16, height: 12), x: 4, y: 3, effects: [effect])
        var provider = F.solid(.black, size: PixelSize(width: 7, height: 12), x: 9, y: 3, opacity: 0.5,
                               effects: [F.invert()])
        provider.drawsInStack = false
        var plan = F.plan([consumer, provider])
        let options = RenderOptions(highPrecision: true)
        let first = try await renderer.render(plan, sources: .init(), options: options)
        #expect(try F.encoded(first, 8, 7).w == 0)
        #expect(abs(try F.encoded(first, 10, 7).w - 0.5) < 0.003)

        consumer.samples[0].transform = .translation(Vec3(11, 3, 0))
        plan.layers[0] = consumer
        let moved = try await renderer.render(plan, sources: .init(), options: options)
        #expect(try F.encoded(moved, 10, 7).w == 0)
        #expect(abs(try F.encoded(moved, 12, 7).w - 0.5) < 0.003)
        renderer.setLayerCacheBudget(bytes: 0)
        renderer.purgeCaches()
        let cold = try await renderer.render(plan, sources: .init(), options: options)
        #expect(try F.pixels(cold) == F.pixels(moved))

        var inactive = provider.samples[0]
        inactive.isActive = false
        provider.samples.append(inactive)
        plan.layers[1] = provider
        plan.shutter = [.zero, FrameRate.fps30.frameDuration]
        let blurred = try await renderer.render(plan, sources: .init(), options: options)
        #expect(abs(try F.encoded(blurred, 12, 7).w - 0.25) < 0.003)
    }

    @Test func cameraReordersOnlyAdjacentCardsAndClipsBehindCamera() async throws {
        let camera = PlannedCamera(viewProjection: Matrix4(
            SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0.02), SIMD4(0, 0, 0, 1)
        ), position: .zero)
        var near = F.solid(F.red)
        near.is3D = true
        var far = F.solid(F.blue)
        far.is3D = true
        far.samples[0].transform = .translation(Vec3(0, 0, 10))
        var plan = F.plan([near, far])
        plan.camera = camera
        let sorted = try await renderer.render(plan, sources: .init())
        #expect(F.close(try F.encoded(sorted, 10, 10), SIMD4(1, 0, 0, 1)))

        plan.layers[0].samples[0].transform = .translation(Vec3(0, 0, 18))
        let depthSwap = try await renderer.render(plan, sources: .init())
        #expect(F.close(try F.encoded(depthSwap, 10, 10), SIMD4(0, 0, 1, 1)))
        plan.layers[0] = near
        plan.layers.insert(F.solid(F.green), at: 1)
        let separated = try await renderer.render(plan, sources: .init())
        #expect(F.close(try F.encoded(separated, 10, 10), SIMD4(0, 0, 1, 1)))

        far.samples[0].transform = .translation(Vec3(0, 0, -55))
        plan.layers = [far]
        let behind = try await renderer.render(plan, sources: .init())
        #expect(try F.pixels(behind).allSatisfy { $0 == .zero })
    }

    @Test func coverageAtlasPreservesOrderingAndReusesTranslatedInk() async throws {
        let outline = BezierPath.ellipse(in: Rect(x: 0.375, y: 0.25, width: 9.25, height: 8.5))
        let offset = BezierPath(contours: outline.contours.map { contour in
            PathContour(vertices: contour.vertices.map {
                PathVertex($0.point + Vec2(8, 0), inTangent: $0.inTangent, outTangent: $0.outTangent)
            })
        })
        let bounds = Rect(x: 0, y: 0, width: 24, height: 12)
        let nodes: [DrawNode] = [
            .fill(DrawFill(path: outline, paint: .solid(F.red))),
            .fill(DrawFill(path: offset, paint: .solid(F.blue), opacity: 0.6)),
        ]
        let plan = F.plan([F.vector(DrawList(nodes: nodes, bounds: bounds))])
        renderer.setLayerCacheBudget(bytes: 0)
        let cold = try await renderer.measuredRender(plan, sources: .init())
        #expect(renderer.cacheUsage.layerCacheBytes > 0)
        #expect(cold.atlasMisses == 1 && cold.atlasHits == 1)
        let warm = try await renderer.measuredRender(plan, sources: .init())
        #expect(warm.atlasMisses == 0 && warm.atlasHits == 2)
        #expect(try F.pixels(warm.frame) == F.pixels(cold.frame))
        let overlap = try F.encoded(warm.frame, 8, 4)
        #expect(overlap.x > 0.3 && overlap.z > 0.25 && overlap.w > 0.92)
    }
    @Test func ellipticalGradientAndAnisotropicBlurMatchScalarValues() async throws {
        let size = PixelSize(width: 24, height: 18)
        let bounds = size.renderRect
        let ramp = DrawFill(path: .rectangle(bounds),
                            paint: .ellipticalGradient(.blackToWhite, center: Vec2(4.5, 4.5),
                                                       xAxis: Vec2(8, 0), yAxis: Vec2(4, 4)))
        let gradient = try await renderer.render(F.plan([F.vector(DrawList(nodes: [.fill(ramp)], bounds: bounds), seed: 521)], size: size),
                                                 sources: .init(), options: .init(highPrecision: true))
        #expect(abs(try F.encoded(gradient, 6, 6).x - 0.5) < 0.002)
        #expect(abs(try F.encoded(gradient, 8, 4).x - 0.5) < 0.002)
        #expect(try F.encoded(gradient, 4, 4).x == 0)

        let impulse = DrawFill(path: .rectangle(Rect(x: 11, y: 8, width: 1, height: 1)), paint: .solid(.white))
        let blur = DrawNode.blurred(radius: Vec2(1.2, 0), children: [.fill(impulse)])
        let blurred = try await renderer.render(F.plan([F.vector(DrawList(nodes: [blur], bounds: bounds), seed: 522)], size: size),
                                                sources: .init(), options: .init(highPrecision: true))
        let weights = (-4...4).map { exp(-0.5 * pow(Double($0) / 1.2, 2)) }
        #expect(abs(try F.encoded(blurred, 12, 8).w - weights[5] / weights.reduce(0, +)) < 0.004)
        #expect(try F.encoded(blurred, 11, 9).w == 0)
    }

    @Test func colorBitmapIsPlacedInLayerSpaceAndConvertedFromSRGB() async throws {
        let rgb = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let bitmap = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.setFillColor(red: 0.5, green: 0, blue: 0, alpha: 0.5)
        bitmap.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        let image = DrawImage(image: try #require(bitmap.makeImage()), rect: Rect(x: 0, y: 0, width: 6, height: 6),
                              transform: .translation(Vec3(5, 7, 0)), opacity: 0.4)
        let list = DrawList(nodes: [.image(image)], bounds: F.size.renderRect)
        let output = try await renderer.render(F.plan([F.vector(list, seed: 523)]), sources: .init(),
                                               options: .init(highPrecision: true))
        let actual = try F.encoded(output, 7, 9)
        let srgbLight = pow((0.5 + 0.055) / 1.055, 2.4)
        let encoded = 1.099 * pow(srgbLight, 0.45) - 0.099
        #expect(F.close(actual, SIMD4(0.2 * encoded, 0, 0, 0.2), tolerance: 0.003))
        #expect(try F.encoded(output, 3, 3) == .zero)
    }

    @Test func screenGlowUsesLightAndSoftMattesPreserveCoverage() async throws {
        let gray = RGBAColor(red: 0.5, green: 0.5, blue: 0.5)
        let glow = PlannedEffect(instanceID: UUID(), typeID: "stylize.glow",
                                 params: ["radius": .number(0), "threshold": .number(0),
                                          "intensity": .number(50), "operation": .choice(1)])
        let light = pow((0.5 + 0.099) / 1.099, 1.0 / 0.45)
        let screen = light + light * 0.5 - light * light * 0.5
        let expected = 1.099 * pow(screen, 0.45) - 0.099
        let options = RenderOptions(highPrecision: true)
        for domain in BlendDomain.allCases {
            var plan = F.plan([F.solid(gray, effects: [glow])])
            plan.blendDomain = domain
            let frame = try await renderer.render(plan, sources: .init(), options: options)
            #expect(abs(try F.encoded(frame, 12, 12).x - expected) < 0.003)
        }

        let shape = BezierPath.rectangle(Rect(x: 6, y: 0, width: 20, height: 24))
        var provider = F.solid(.white, masks: [PlannedMask(path: shape, feather: Vec2(4, 0))])
        provider.drawsInStack = false
        var white = F.solid(.white)
        white.matte = PlannedMatte(providerIndex: 2)
        var plan = F.plan([F.solid(.black), white, provider])
        let display = try await renderer.render(plan, sources: .init(), options: options)
        let coverage = try F.encoded(display, 5, 9).x
        plan.blendDomain = .linear
        let linear = try await renderer.render(plan, sources: .init(), options: options)
        #expect(coverage > 0.2 && coverage < 0.6)
        #expect(abs(try F.encoded(linear, 5, 9).x - (1.099 * pow(coverage, 0.45) - 0.099)) < 0.003)
    }

    @Test func projectiveTextureTracksTheInverseHomographyAcrossTheCard() async throws {
        let size = PixelSize(width: 48, height: 40)
        let bounds = size.renderRect
        let fill = DrawFill(path: .rectangle(bounds),
                            paint: .linearGradient(.blackToWhite, start: .zero, end: Vec2(48, 0)))
        var card = F.vector(DrawList(nodes: [.fill(fill)], bounds: bounds), seed: 524)
        card.is3D = true
        var plan = F.plan([card], size: size)
        // x' = x/(1 + x/80) and y' = y/(1 + x/80), so an axis remains straight.
        plan.camera = PlannedCamera(viewProjection: Matrix4(
            SIMD4(1, 0, 0, 1.0 / 80), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, 0, 0, 1)
        ), position: .zero)
        let frame = try await renderer.render(plan, sources: .init(), options: .init(highPrecision: true))
        for (x, y) in [(4, 10), (12, 12), (18, 4), (18, 20), (27, 3), (27, 17)] {
            let p = Double(x) + 0.5
            let expected = p / (1 - p / 80) / 48
            #expect(abs(try F.encoded(frame, x, y).x - expected) < 0.006)
        }
        #expect(try F.encoded(frame, 36, 10).w == 0)
        #expect(try F.encoded(frame, 18, 33).w == 0)

        plan.camera = PlannedCamera(viewProjection: Matrix4(
            SIMD4(1.5, 0.6, 0, 0.05), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(-18, -6, 0, -0.5)
        ), position: .zero)
        let clipped = try await renderer.render(plan, sources: .init())
        #expect(try F.encoded(clipped, 22, 24).w > 0.95)
        #expect(try F.encoded(clipped, 33, 24).w == 0)
    }

    @Test func burnInResultIsKeyedByCompositionFrameRate() async throws {
        let size = PixelSize(width: 64, height: 48)
        let burn = PlannedEffect(instanceID: UUID(), typeID: "text.timecode",
                                 params: ["format": .choice(1), "position": .vec2(Vec2(3, 3)), "size": .number(16)])
        var layer = F.solid(.clear, size: size, effects: [burn])
        layer.samples[0].layerTime = MediaTime(seconds: 1)
        var plan = F.plan([layer], size: size)
        plan.frameRate = .fps24
        let twentyFour = try await renderer.render(plan, sources: .init())
        plan.frameRate = .fps30
        let thirty = try await renderer.render(plan, sources: .init())
        #expect(try F.pixels(twentyFour) != F.pixels(thirty))
        renderer.purgeCaches()
        let cold = try await renderer.render(plan, sources: .init())
        #expect(try F.pixels(thirty) == F.pixels(cold))
    }

}
