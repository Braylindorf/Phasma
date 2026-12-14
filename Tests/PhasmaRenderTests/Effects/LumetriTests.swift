import CoreVideo
import Metal
import PhasmaCore
import Testing
@testable import PhasmaRender

@Suite struct LumetriTests {
    @Test func exposureSpecializationMatchesGeneralShaderThroughBothKnees() async throws {
        let effect = try #require(LayerEffects.effect(for: "color.lumetri") as? LumetriEffect)
        let device = try RenderDevice.shared()
        let size = PixelSize(width: 128, height: 4)
        let input = try FrameBlendFixture().rgba(size: size) { x, y in
            let alpha: Float = [0, 0.125, 0.68, 1][y]
            let ramp = Float(x) / 127
            return SIMD4((-0.18 + ramp * 0.36) * alpha, ramp * 0.18 * alpha, ramp * 1.8 * alpha, alpha)
        }
        let texture = try device.makeTexture(from: input)
        let configurations: [EffectValues] = [
            ["exposure": .number(1.3)],
            ["exposure": .number(-1.3)],
            ["temperature": .number(80), "tint": .number(-24), "blend": .number(35)],
        ]
        for params in configurations {
            let before = try await draw(effect.general, texture: texture, size: size, params: params, device: device)
            let after = try await draw(effect, texture: texture, size: size, params: params, device: device)
            let expected = try RenderFixture.pixels(before)
            let actual = try RenderFixture.pixels(after)
            #expect(zip(actual, expected).allSatisfy { pixel, reference in
                pixel.w == reference.w &&
                    (0..<3).allSatisfy { abs(pixel[$0] - reference[$0]) <= 0.001 * (1 + abs(reference[$0])) }
            })
            #expect(actual.prefix(size.width).allSatisfy { $0 == .zero })
            #expect(try RenderFixture.encoded(after, 0, 3).x < 0)
        }
        let exposed = try await draw(effect, texture: texture, size: size, params: configurations[0], device: device)
        #expect(try RenderFixture.encoded(exposed, 127, 3).z > 1)
    }

    private func draw(_ effect: any LayerEffect, texture: any MTLTexture, size: PixelSize,
                      params: EffectValues, device: RenderDevice) async throws -> VideoFrame {
        let command = try #require(device.queue.makeCommandBuffer())
        let context = EffectContext(device: device, commandBuffer: command, frameSize: size, renderScale: 1, time: .zero)
        let filtered = try effect.render(texture, params: params, in: context)
        let buffer = try PixelBuffers.make(size: size, format: PixelFormats.rgba16Float)
        let output = try device.texture(for: buffer, format: .rgba16Float, renderTarget: true)
        try context.draw(context.pipeline("phasma_copy_fragment"), inputs: [filtered], into: output)
        await context.commitAndWait()
        try #require(command.status == .completed)
        return VideoFrame(pixelBuffer: buffer, time: .zero)
    }
}
