import CoreVideo
import Foundation
import PhasmaCore
import PrismColorCore
import PrismColorVideo
import Testing
@testable import PhasmaRender

/// Compare delivered frames with Prism's CPU reference, including associated and straight inputs.
@Suite struct PrismVideoTests {
    @Test(arguments: [0.0, 50.0, 100.0]) func screenBalanceMatchesPrism(_ balance: Double) async throws {
        let device = try RenderDevice.shared()
        let input = try EffectFixtures.Picture(device: device, rect: Rect(x: 0, y: 0, width: 32, height: 8)) { x, _ in
            SIMD4(0, x < 16 ? 1 : 0.5, 0, 1)
        }
        let key = try ChromaKey(key: SIMD3(0, 1, 0), clipBlack: 0, clipWhite: 1, edge: .linear,
                                gamma: exp2(2 * balance / 100 - 1))
        let result = try await EffectFixtures.render(EffectFixtures.effect("keying.keylight"), input: input,
            params: ["balance": .number(balance), "clipBlack": .number(0), "clipWhite": .number(100)], device: device)
        #expect(result.pixel(8, 4).w == 0)
        let expected = key.keyMatte(SIMD3(0, 0.5, 0))
        #expect(abs(Double(result.pixel(24, 4).w) / 255 - expected) < 0.005)
    }

    @Test func outputTagsMatchStorage() throws {
        let pools = OutputPools()
        for format in [PixelFormats.bgra8, PixelFormats.rgba16Float, PixelFormats.yuv8, PixelFormats.yuv10] {
            let buffer = try pools.make(size: .init(width: 64, height: 64), format: format)
            let signal = try VideoColorBridge.metadata(of: buffer).signal
            let rgb = !CVPixelBufferIsPlanar(buffer)
            #expect(signal.primaries == .bt709 && signal.transfer == .bt709)
            #expect(signal.matrix == (rgb ? .identity : .bt709))
            #expect(signal.range == (rgb ? .full : .narrow))
            #expect(signal.chromaLocation == (rgb ? nil : .center))
        }
    }

    @Test func hdrToSDRMatchesPrism() async throws {
        let compositor = try Compositor()
        let size = PixelSize(width: 8, height: 8)
        for transfer in [PhasmaCore.TransferFunction.pq, .hlg] {
            let request = MediaFrameRequest(assetID: UUID(), time: .zero)
            let layer = RenderFixture.layer(.media(request, size: size), bounds: size.renderRect)
            let composition = RenderFixture.plan([layer], size: size)
            let map = try BT2390ToneMap(sourcePeak: transfer == .pq ? 10000 : 1000, targetPeak: 100)
            let code = 0.625
            let buffer = try FrameBlendFixture().rgba(size: size) { _, _ in SIMD4(0.625, 0.625, 0.625, 1) }.pixelBuffer
            let color = ColorInfo(primaries: .rec2020, transfer: transfer, matrix: .rec2020, isFullRange: true)
            let input = VideoFrame(pixelBuffer: buffer, time: .zero, color: color)
            let output = try await compositor.render(composition, sources: .init([request: input]))
            let nits = transfer == .pq ? SIMD3<Double>(repeating: PrismColorCore.TransferFunction.pq.decode(code))
                : HLGDisplay.display(SIMD3<Double>(repeating: PrismColorCore.TransferFunction.hlg.decode(code)), peak: 1000, gamma: 1.2)
            let target = PrismColorCore.TransferFunction.bt709.encode(map.apply(nits).x / 100)
            let actual = try RenderFixture.encoded(output, 4, 4)
            #expect(abs(actual.x - target) <= 1.1 / 255)
        }
    }

    @Test(arguments: [false, true]) func sRGBKeepsAlpha(straight: Bool) async throws {
        let size = PixelSize(width: 8, height: 8)
        let frame = try FrameBlendFixture().rgba(size: size) { _, _ in
            let code: Float = straight ? 0.5 : 0.125
            return SIMD4(code, code, code, 0.25)
        }
        if straight {
            CVBufferSetAttachment(frame.pixelBuffer, kCVImageBufferAlphaChannelModeKey,
                                  kCVImageBufferAlphaChannelMode_StraightAlpha, .shouldPropagate)
        }
        let request = MediaFrameRequest(assetID: UUID(), time: .zero)
        let layer = RenderFixture.layer(.media(request, size: size), bounds: size.renderRect)
        let input = VideoFrame(pixelBuffer: frame.pixelBuffer, time: .zero, color: .sRGB)
        let expected = PrismColorCore.TransferFunction.bt709.encode(PrismColorCore.TransferFunction.sRGB.decode(0.5))
        let actual = try await ViewerPixel.read(input, uv: SIMD2(0.5, 0.5))
        let sample = try #require(actual)
        #expect(abs(sample.red - expected) < 0.001 && sample.alpha == 0.25)
        let compositor = try Compositor()
        let result = try await compositor.render(RenderFixture.plan([layer], size: size), sources: .init([request: input]))
        let pixel = try RenderFixture.encoded(result, 4, 4)
        #expect(abs(pixel.x - expected * 0.25) < 0.005 && abs(pixel.w - 0.25) < 0.005)
    }
}
