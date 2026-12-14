import CoreVideo
import Foundation
import Metal
import PhasmaCore
import Testing
@testable import PhasmaRender

@Suite(.serialized)
struct EnergyEffectTests {
    let effect = EnergyEffect()
    let options = RenderOptions(highPrecision: true)
    let size = PixelSize(width: 320, height: 192)

    private func layer(path: BezierPath, parameters: EffectValues = [:], source: RGBAColor = .clear,
                       bounds: Rect = Rect(x: 0, y: 0, width: 320, height: 192),
                       key: ContentKey = .empty) -> PlannedLayer {
        var layer = PlanBuilder.solid(source, bounds)
        layer.samples[0].contentKey = key
        var params = parameters
        params["contours"] = .path(path)
        layer.samples[0].effects = [PlannedEffect(instanceID: UUID(), typeID: EnergyEffect.id, params: params)]
        return layer
    }

    private func pixels(_ layers: [PlannedLayer], in compositor: Compositor, scale: Double = 1,
                        region: Rect? = nil, size: PixelSize? = nil, domain: BlendDomain = .display) async throws -> [SIMD4<Float>] {
        let plan = FramePlan(compositionID: UUID(), request: RenderRequest(time: .zero, scale: scale, region: region),
                             size: size ?? self.size, blendDomain: domain, layers: layers, key: .empty)
        let frame = try await compositor.render(plan, sources: SourceFrames(), options: options)
        return try TextRenderFixture.pixels(frame)
    }

    @Test func gaussianLobesHaveTheSameRadianceAcrossCoreWidths() async throws {
        let compositor = try Compositor()
        let line = EnergyFixture.line(Vec2(8, 92), Vec2(312, 92))
        for diameter in [1.0, 3, 12, 40] {
            for lobe in 1...4 {
                var params: EffectValues = [
                    "coreSize": .number(diameter), "coreColor": .color(.clear), "glowColor": .color(.white),
                    "glowIntensity": .number(100), "composite": .choice(1),
                ]
                // Isolate a lobe and undo only its documented normalized bias weight.
                let weights = (0..<4).map { exp2(-1.5 * Double($0)) }
                for n in 1...4 { params["glow\(n)Intensity"] = .number(n == lobe ? 100 : 0) }
                let result = try await pixels([layer(path: line, parameters: params)], in: compositor, domain: .linear)
                let peak = (90...93).map { y -> Float in
                    let rgba = result[y * size.width + 160]
                    return WorkingColor.light(rgba.x / rgba.w) * rgba.w
                }.max() ?? 0
                let expected = weights[lobe - 1] / weights.reduce(0, +)
                #expect(abs(Double(peak) / expected - 1) < 0.035,
                        "Width \(diameter) px, lobe \(lobe): \(peak), expected \(expected)")
            }
        }
    }

    @Test func linearGlowKeepsItsColourOutsideTheHotCore() async throws {
        let compositor = try Compositor()
        let line = EnergyFixture.line(Vec2(15, 78), Vec2(307, 78))
        let tint = RGBAColor(red: 0.11, green: 0.55, blue: 1.0)
        let params: EffectValues = ["glowColor": .color(tint), "glowIntensity": .number(140)]
        let result = try await pixels([layer(path: line, parameters: params)], in: compositor, domain: .linear)
        func linear(_ y: Int) -> SIMD3<Float> {
            let rgba = result[y * size.width + 160]
            return SIMD3(WorkingColor.light(rgba.x / rgba.w), WorkingColor.light(rgba.y / rgba.w),
                         WorkingColor.light(rgba.z / rgba.w)) * rgba.w
        }
        let core = linear(78), band = linear(83), tail = linear(104)
        let expectedR = WorkingColor.light(Float(tint.red)), expectedG = WorkingColor.light(Float(tint.green))
        #expect(core.x > 1 && core.z > 1.5)
        #expect(band.z > 0.3 && tail.z > 0.03 && band.z > tail.z * 3)
        for glow in [band, tail] {
            #expect(abs(glow.x / glow.z - expectedR) < 0.002)
            #expect(abs(glow.y / glow.z - expectedG) < 0.002)
        }
    }

    @Test(arguments: [1, 23], [0, 1, 2])
    func distortedRingStaysWeldedAcrossATimeCell(seed: Int, kind: Int) async throws {
        let compositor = try Compositor()
        let ring = BezierPath.ellipse(in: Rect(x: 86, y: 40, width: 144, height: 112))
        let params: EffectValues = [
            "coreSize": .number(5), "glowIntensity": .number(0), "seed": .number(Double(seed)),
            "coreDistortion": .number(10), "coreNoiseType": .choice(kind), "coreNoiseScale": .number(41),
            "coreNoiseSpeed": .number(1),
        ]
        var subject = layer(path: ring, parameters: params)
        subject.samples[0].layerTime = MediaTime(seconds: 1 - 0.00001)
        let a = try await pixels([subject], in: compositor)
        subject.samples[0].layerTime = MediaTime(seconds: 1 + 0.00001)
        let b = try await pixels([subject], in: compositor)
        let delta = zip(a, b).map { abs($0.w - $1.w) }.max() ?? 0
        #expect(delta < 0.003)
        // Each column through the top and bottom, including the seam, has a filled stroke.
        for x in 149...166 {
            #expect((20..<60).contains { a[$0 * size.width + x].w > 0.85 })
            #expect((133..<172).contains { a[$0 * size.width + x].w > 0.85 })
        }
    }

    @Test func ridgeFlowMovesTheGlowInTheChosenDirection() async throws {
        let compositor = try Compositor()
        let line = EnergyFixture.line(Vec2(40, 96), Vec2(280, 96))
        var params: EffectValues = [
            "coreColor": .color(.clear), "composite": .choice(1), "glowSpread": .number(25),
            "glowDistortion": .number(45), "glowNoiseType": .choice(2), "glowDistortionAngle": .number(-90),
        ]
        let up = try await pixels([layer(path: line, parameters: params)], in: compositor)
        params["glowDistortionAngle"] = .number(90)
        let down = try await pixels([layer(path: line, parameters: params)], in: compositor)
        func mass(_ image: [SIMD4<Float>], _ rows: Range<Int>) -> Float {
            rows.reduce(0) { sum, y in
                sum + (65..<255).reduce(0) { $0 + image[y * size.width + $1].w }
            }
        }
        #expect(mass(up, 48..<90) > mass(up, 102..<144) * 2)
        #expect(mass(down, 102..<144) > mass(down, 48..<90) * 2)
    }

    @Test(arguments: [1.0, 3.0, 12.0])
    func gpuStrokeAgreesWithExactCoverageWithinAnAntialiasingRamp(diameter: Double) async throws {
        let compositor = try Compositor()
        let base: EffectValues = ["coreSize": .number(diameter), "glowIntensity": .number(0)]
        var distorted = base
        // This subpixel displacement selects the GPU raster but moves the centerline by
        // less than a half-float unit of coverage, so the exact raster is a reference.
        distorted["coreDistortion"] = .number(1e-5)
        let exact = try await pixels([layer(path: EnergyFixture.cusp, parameters: base)], in: compositor)
        let gpu = try await pixels([layer(path: EnergyFixture.cusp, parameters: distorted)], in: compositor)
        let errors = zip(exact, gpu).map { abs($0.w - $1.w) }
        let area = exact.reduce(Float(0)) { $0 + $1.w }
        let maximum = errors.max() ?? 0
        let relativeError = errors.reduce(0, +) / area
        #expect(maximum <= 0.27)
        #expect(relativeError <= 0.12)
    }

    @Test func emptyTrimAndZeroWidthRespectComposite() async throws {
        let compositor = try Compositor()
        let source = RGBAColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 0.5)
        let rect = Rect(x: 0, y: 0, width: 320, height: 192)
        let baseline = try await pixels([PlanBuilder.solid(source, rect)], in: compositor)
        for (path, params): (BezierPath, EffectValues) in [
            (.empty, [:]), (EnergyFixture.cusp, ["startOffset": .number(80), "endOffset": .number(20)]),
            (EnergyFixture.cusp, ["coreSize": .number(0)]),
        ] {
            for mode in 0...2 {
                var values = params
                values["composite"] = .choice(mode)
                let result = try await pixels([layer(path: path, parameters: values, source: source)], in: compositor)
                if mode == 0 {
                    #expect(result == baseline)
                } else {
                    #expect(result.allSatisfy { $0 == .zero })
                }
            }
        }
    }

    @Test func cachedAndUncachedAgreeBitForBit() async throws {
        let compositor = try Compositor()
        let layer = layer(path: EnergyFixture.cusp, parameters: ["coreDistortion": .number(2), "glowDistortion": .number(7)],
                          key: ContentKey(high: 19, low: 61))
        let plan = PlanBuilder.plan([layer], size: size)
        let first = try await compositor.measuredRender(plan, sources: SourceFrames(), options: options)
        let cached = try await compositor.measuredRender(plan, sources: SourceFrames(), options: options)
        #expect(first.counts.effects == 1)
        #expect(cached.counts.cacheHits > 0 && cached.counts.effects == 0)
        let values = try TextRenderFixture.pixels(first.frame)
        #expect(values.contains { $0.w > 0.9 })
        #expect(try TextRenderFixture.pixels(cached.frame) == values)
    }

    @Test(arguments: [1.0, 0.5, 0.25])
    func wholeFrameEqualsSeveralRegions(scale: Double) async throws {
        let compositor = try Compositor()
        compositor.setLayerCacheBudget(bytes: 0)
        let subject = layer(path: EnergyFixture.cusp, parameters: [
            "coreDistortion": .number(4), "glowDistortion": .number(6), "glowSpread": .number(37),
        ])
        let whole = try await pixels([subject], in: compositor, scale: scale)
        let stride = Int(Double(size.width) * scale)
        for (x, y, w, h) in [(9, 6, 50, 24), (17, 12, 32, 27), (4, 9, 51, 32)] {
            let region = Rect(x: Double(x) / scale, y: Double(y) / scale, width: Double(w) / scale, height: Double(h) / scale)
            let part = try await pixels([subject], in: compositor, scale: scale, region: region)
            #expect(part.count == whole.count)
            var anyVisible = false
            for row in y..<(y + h) {
                let range = (row * stride + x)..<(row * stride + x + w)
                #expect(part[range] == whole[range])
                anyVisible = anyVisible || part[range].contains { $0.w > 0.0001 }
            }
            #expect(anyVisible)
        }
    }

    @Test(arguments: [1.0, 0.5, 0.25])
    func blurPhaseSurvivesDifferentRasterOrigins(scale: Double) async throws {
        let device = try RenderDevice.shared()
        let path = EnergyFixture.line(Vec2(68, 74), Vec2(221, 112))
        let values: EffectValues = [
            "contours": .path(path), "glowSpread": .number(37), "glowIntensity": .number(245),
            "coreDistortion": .number(4), "coreNoiseType": .choice(1), "glowDistortion": .number(6),
        ]
        let width = 330, height = 216

        func render(x: Int, y: Int, width: Int, height: Int) async throws -> [SIMD4<Float>] {
            let size = PixelSize(width: width, height: height)
            let command = try #require(device.queue.makeCommandBuffer())
            let context = EffectContext(device: device, commandBuffer: command, frameSize: size, renderScale: scale, time: .zero)
            context.layerRect = Rect(x: Double(x) / scale, y: Double(y) / scale,
                                     width: Double(width) / scale, height: Double(height) / scale)
            let input = try context.texture(size)
            try context.clear(input)
            let result = try effect.render(input, params: values, in: context)

            let buffer = try PixelBuffers.make(size: size, format: PixelFormats.rgba16Float)
            let texture = try device.texture(for: buffer, format: .rgba16Float)
            let blit = try #require(command.makeBlitCommandEncoder())
            blit.copy(from: result, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                      sourceSize: MTLSize(width: width, height: height, depth: 1),
                      to: texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
            blit.endEncoding()
            await context.commitAndWait()
            try #require(command.status == .completed)
            return try TextRenderFixture.pixels(VideoFrame(pixelBuffer: buffer, time: .zero))
        }
        let full = try await render(x: -17, y: -21, width: width, height: height)
        for (x, y) in [(3, 1), (7, 11), (5, 0)] {
            let w = width - 42, h = height - 52
            let crop = try await render(x: x, y: y, width: w, height: h)
            for row in 0..<h {
                let offset = (row + y + 21) * width + x + 17
                #expect(crop[(row * w)..<(row * w + w)] == full[offset..<(offset + w)])
            }
        }
    }

    @Test func trimUsesArclengthAndDoesNotConnectContours() async throws {
        let compositor = try Compositor()
        let path = BezierPath(contours: [
            EnergyFixture.line(Vec2(24, 40), Vec2(104, 40)).contours[0],
            EnergyFixture.line(Vec2(144, 110), Vec2(224, 110)).contours[0],
        ])
        let common: EffectValues = ["endOffset": .number(50), "glowIntensity": .number(0), "coreSize": .number(6)]
        var sequential = common
        sequential["trimOrder"] = .choice(1)
        let both = try await pixels([layer(path: path, parameters: common)], in: compositor)
        let first = try await pixels([layer(path: path, parameters: sequential)], in: compositor)
        func a(_ image: [SIMD4<Float>], _ x: Int, _ y: Int) -> Float { image[y * size.width + x].w }
        #expect(a(both, 93, 40) == 0 && a(first, 93, 40) > 0.99)
        #expect(a(both, 167, 110) > 0.99 && a(first, 167, 110) == 0)
        #expect(a(first, 124, 75) == 0)
    }

    @Test func displacedTrimPreservesThePreviouslyDrawnCore() async throws {
        let compositor = try Compositor()
        let line = EnergyFixture.line(Vec2(30, 80), Vec2(280, 80))
        let common: EffectValues = ["glowIntensity": .number(0), "coreDistortion": .number(11), "coreNoiseType": .choice(1)]
        var trimmed = common
        trimmed["endOffset"] = .number(68)
        let full = try await pixels([layer(path: line, parameters: common)], in: compositor)
        let partial = try await pixels([layer(path: line, parameters: trimmed)], in: compositor)
        var changed: Float = 0
        for y in 65..<96 {
            for x in 34..<175 {
                let i = y * size.width + x
                changed = max(changed, abs(full[i].w - partial[i].w))
            }
        }
        #expect(changed <= 1.0 / 1024)
        #expect((65..<96).contains { y in
            let laterInk = (y * size.width + 224)..<(y * size.width + 270)
            return full[laterInk].contains { $0.w > 0.9 } && partial[laterInk].allSatisfy { $0.w == 0 }
        })
    }

    @Test func addMatteAndTransparentPreserveHDRAndAlpha() async throws {
        let compositor = try Compositor()
        let color = RGBAColor(red: 0.1, green: 0.2, blue: 0.3, alpha: 0.5)
        let line = EnergyFixture.line(Vec2(45, 50), Vec2(210, 50))
        var values: EffectValues = ["glowIntensity": .number(800), "coreSize": .number(15)]
        var images: [[SIMD4<Float>]] = []
        for mode in 0...2 {
            values["composite"] = .choice(mode)
            images.append(try await pixels([layer(path: line, parameters: values, source: color)], in: compositor))
        }
        let center = 50 * size.width + 121, halo = 63 * size.width + 121
        #expect(images[0][center].z > 1 && images[1][center].z > 1)
        #expect(images[0][halo].w > images[1][halo].w && images[1][halo].w > 0)
        #expect(images[2][halo] == SIMD4(repeating: images[1][halo].w))
        #expect(images[2][0].w < images[2][halo].w / 20)
    }

    @Test func lineBeyondTheOriginalRasterSurvives() async throws {
        let compositor = try Compositor()
        let line = EnergyFixture.line(Vec2(52, 9), Vec2(260, 9))
        let subject = layer(path: line, parameters: ["glowSpread": .number(16)],
                            bounds: Rect(x: 20, y: 80, width: 24, height: 20))
        let image = try await pixels([subject], in: compositor)
        #expect(image[89 * size.width + 250].w > 0.9)
        #expect(image[98 * size.width + 250].w > 0.001)
        #expect(image[89 * size.width + 310].w < 0.02)
    }
}
