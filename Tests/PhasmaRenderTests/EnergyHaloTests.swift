import CoreVideo
import Foundation
import Metal
import PhasmaCore
import Testing
@testable import PhasmaRender

@Suite(.serialized)
struct EnergyHaloTests {
    private let effect = EnergyHaloEffect()

    private typealias Bounds = (x: Int, y: Int, width: Int, height: Int)

    /// A private excerpt of a common layer-space image. The readbacks in this suite are test-only.
    private func run(_ bounds: Bounds, scale: Double = 1, params: EffectValues,
                     source: (Int, Int) -> SIMD4<Float>) async throws -> [SIMD4<Float>] {
        let device = try RenderDevice.shared()
        let size = PixelSize(width: bounds.width, height: bounds.height)
        let sourceBuffer = try PixelBuffers.make(size: size, format: PixelFormats.rgba16Float)
        CVPixelBufferLockBaseAddress(sourceBuffer, [])
        do {
            defer { CVPixelBufferUnlockBaseAddress(sourceBuffer, []) }
            let base = try #require(CVPixelBufferGetBaseAddress(sourceBuffer))
            let stride = CVPixelBufferGetBytesPerRow(sourceBuffer)
            for y in 0..<size.height {
                let row = base.advanced(by: y * stride).assumingMemoryBound(to: SIMD4<Float16>.self)
                for x in 0..<size.width {
                    row[x] = SIMD4<Float16>(source(x + bounds.x, y + bounds.y))
                }
            }
        }
        let command = try #require(device.queue.makeCommandBuffer())
        let context = EffectContext(device: device, commandBuffer: command, frameSize: size, renderScale: scale, time: .zero)
        context.layerRect = Rect(x: Double(bounds.x) / scale, y: Double(bounds.y) / scale,
                                 width: Double(bounds.width) / scale, height: Double(bounds.height) / scale)
        context.usesLinearInput = true
        let input = try device.texture(for: sourceBuffer, format: .rgba16Float)
        let outputBuffer = try PixelBuffers.make(size: size, format: PixelFormats.rgba16Float)
        let target = try device.texture(for: outputBuffer, format: .rgba16Float, renderTarget: true)
        let output = try effect.render(input, params: params, in: context)
        if effect.isIdentity(params) { #expect(output === input) }
        let pipeline = try device.pipeline(fragment: "phasma_copy_fragment", source: "")
        try context.draw(pipeline, inputs: [output], uniforms: (), into: target)
        await context.commitAndWait()
        try #require(command.status == .completed, "\(String(describing: command.error))")
        return try TextRenderFixture.pixels(VideoFrame(pixelBuffer: outputBuffer, time: .zero))
    }

    @Test(arguments: [true, false])
    func impulseAndEdgeMatchDoublePrecisionGaussians(impulse: Bool) async throws {
        let bounds: Bounds = (-96, -96, 193, 193)
        let kernelSize = 24.0
        let intensity = 1.65
        let falloff = 0.75
        let input = SIMD4<Float>(0.375, 0.25, 0.125, 0.5)
        let core = RGBAColor(red: 1, green: 1, blue: 1, alpha: 0.5)
        let tint = RGBAColor(red: 0.25, green: 0.8, blue: 1, alpha: 0.75)
        let params: EffectValues = [
            "radius": .number(kernelSize), "intensity": .number(intensity * 100), "falloff": .number(falloff),
            "coreColor": .color(core), "tint": .color(tint),
        ]
        let xr = impulse ? 1...1 : (-32)...1
        let yr = impulse ? (-1)...(-1) : (-64)...64
        let pixels = try await run(bounds, params: params) { x, y in
            xr.contains(x) && yr.contains(y) ? input : .zero
        }

        // Reference uses full-resolution discrete Gaussians, normalized per axis in Double.
        // Comparing with an unreduced grid also measures the pyramid's approximation error.
        let coreInk = SIMD4<Double>(1, 1, 1, core.alpha)
        func light(_ value: Double) -> Double { value < 0.081 ? value / 4.5 : pow((value + 0.099) / 1.099, 1 / 0.45) }
        let tintInk = SIMD4(light(tint.red), light(tint.green), light(tint.blue), tint.alpha)
        let weights = (0..<4).map { exp2(-falloff * Double($0)) }
        let normalization = weights.reduce(0, +)
        var expected = Array(repeating: SIMD4<Double>.zero, count: pixels.count)
        for i in weights.indices {
            let sigma = kernelSize / Double(8 >> i)
            let support = Int(ceil(3 * sigma))
            let taps = (-support...support).map { exp(-0.5 * pow(Double($0) / sigma, 2)) }
            let norm = taps.reduce(0, +)
            func convolve(_ center: Int, range: ClosedRange<Int>) -> Double {
                range.reduce(0.0) { sum, coordinate in
                    let index = coordinate - center + support
                    return sum + (taps.indices.contains(index) ? taps[index] / norm : 0)
                }
            }
            let ink = coreInk + (tintInk - coreInk) * (Double(i) / 3)
            let lobe = SIMD4(ink.x, ink.y, ink.z, 1) * (ink.w * weights[i] * intensity / normalization) * SIMD4<Double>(input)
            let rows = (0..<bounds.height).map { convolve($0 + bounds.y, range: yr) }
            let columns = (0..<bounds.width).map { convolve($0 + bounds.x, range: xr) }
            for y in rows.indices {
                for x in columns.indices {
                    expected[y * bounds.width + x] += lobe * (rows[y] * columns[x])
                }
            }
        }
        var error = 0.0, emitted = 0.0
        for i in pixels.indices {
            let foreground = xr.contains(i % bounds.width + bounds.x) && yr.contains(i / bounds.width + bounds.y)
            var halo = expected[i]
            halo.w = min(halo.w, 1)
            let value = foreground ? SIMD4<Double>(input) + halo * (1 - Double(input.w)) : halo
            error = max(error, (value - SIMD4<Double>(pixels[i])).mapAbs.max())
            if !foreground { emitted += Double(pixels[i].w) }
        }
        // A quarter-level phase shift in a wide lobe has a larger effect near an edge
        // than on a single sample. Bound the worst component in both fixtures.
        #expect(error <= (impulse ? 0.00055 : 0.016), "Maximum linear RGBA error \(error)")
        #expect(emitted > 0.006)
    }

    @Test(arguments: [1.0, 0.5, 0.25])
    func fixedLayerGridAgreesAcrossRegions(scale: Double) async throws {
        let full: Bounds = (-149, -113, 313, 259)
        let regions: [Bounds] = [(-117, -90, 255, 221), (-125, -87, 271, 203), (-133, -101, 259, 209)]
        let params: EffectValues = ["radius": .number(24), "intensity": .number(250)]
        func source(_ x: Int, _ y: Int) -> SIMD4<Float> {
            (-21...37).contains(x) && (-7...31).contains(y) && (x < -4 || x > 14 || y < 1)
                ? SIMD4(2, 0.5, 0.25, 0.75) : .zero
        }
        let whole = try await run(full, scale: scale, params: params, source: source)
        for region in regions {
            let part = try await run(region, scale: scale, params: params, source: source)
            var error: Float = 0
            for y in 0..<region.height {
                let start = (region.y - full.y + y) * full.width + region.x - full.x
                for x in 0..<region.width {
                    error = max(error, (part[y * region.width + x] - whole[start + x]).mapAbs.max())
                }
            }
            #expect(error <= 1.0 / 1024, "Regional error \(error) at scale \(scale) and origin \(region.x),\(region.y)")
        }
        #expect(whole.contains { $0.x > 2 && $0.w < 1 })
    }

    @Test func zeroIntensityAndZeroRadiusReturnTheInput() async throws {
        for params: EffectValues in [["radius": .number(0)], ["intensity": .number(0)]] {
            #expect(effect.expansion(params) == 0)
            let example = SIMD4<Float>(2, 0.5, 0.125, 0.625)
            let image = try await run((0, 0, 3, 5), params: params) { _, _ in example }
            #expect(image.allSatisfy { $0 == example })
        }
    }

    @Test func cachedAlphaPictureCompositesOverBlackAndWhite() async throws {
        let compositor = try Compositor()
        let alpha: Float = 0.72
        let rect = Rect(x: 80, y: 35, width: 48, height: 29)
        let sample = TextRenderFixture.fill(rect, .white, opacity: Double(alpha))
        let halo = PlannedEffect(instanceID: UUID(), typeID: effect.descriptor.id,
                                 params: ["radius": .number(18), "intensity": .number(450)])
        let plan = PlanBuilder.plan([TextRenderFixture.vector([sample], bounds: rect, effects: [halo],
                                                            key: ContentKey(high: 71, low: 2))])
        let exact = RenderOptions(highPrecision: true)
        let uncached = try await compositor.measuredRender(plan, sources: SourceFrames(), options: exact)
        let cached = try await compositor.measuredRender(plan, sources: SourceFrames(), options: exact)
        #expect(cached.counts.cacheHits > 0 && cached.counts.effects == 0)
        let transparent = try TextRenderFixture.pixels(uncached.frame)
        #expect(try TextRenderFixture.pixels(cached.frame) == transparent)
        let black = try await compositor.render(plan, sources: SourceFrames(), options: RenderOptions(highPrecision: true, background: .black))
        let white = try await compositor.render(plan, sources: SourceFrames(), options: RenderOptions(highPrecision: true, background: .white))
        let b = try TextRenderFixture.pixels(black), w = try TextRenderFixture.pixels(white)
        let p = 48 * plan.outputSize.width + 77
        #expect(transparent[p].w > 0 && transparent[p].w < 1)
        #expect(b[p].w == 1 && w[p].w == 1)
        #expect(abs(b[p].x - transparent[p].x) < 0.001)
        #expect(abs(w[p].x - b[p].x - (1 - transparent[p].w)) < 0.001)
    }
}

private extension SIMD4 where Scalar: BinaryFloatingPoint {
    var mapAbs: Self { Self(abs(x), abs(y), abs(z), abs(w)) }
}
