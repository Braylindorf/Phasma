import Foundation
import ImageIO
import PhasmaCore
import PhasmaTestSupport
import Testing
@testable import PhasmaEngine

@Suite struct DeliveryRoundTripTests {
    @Test func pictureFamiliesKeepFrameOrderAndMatchExactPreviewAtSampledPixels() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let services = try EngineServices()
        let rate = FrameRate.fps30
        let size = PixelSize(width: 320, height: 180)
        let frames = 4
        let source = try TestMedia.makeMovie(in: directory, size: size, frameCount: frames, audio: false)
        let asset = try await services.media.importAsset(at: source)
        var comp = Composition(name: "Frame-coded delivery", size: size, duration: rate.time(ofFrame: frames))
        comp.layers = [.footage(asset, in: comp)]
        var project = Project()
        project.compositions = [comp]
        project.assets = [asset]
        let exact = PreviewEngine(services: services, usesAudioDevice: false)
        exact.cacheBudgetBytes = 0
        exact.setProject(project, compositionID: comp.id)
        var expected: [[SIMD3<Int>]] = []
        let samplePoints = [(40, 120), (160, 90), (280, 150)]
        for frame in 0..<frames {
            let original = try await exact.frame(at: rate.time(ofFrame: frame))
            expected.append(try sampledColors(original, at: samplePoints))
            #expect(TestMedia.frameIndex(in: try ContractSupport.bgra(original)) == frame)
        }

        for codec: VideoCodec in [.h264, .hevc, .hevc10, .proRes422, .proRes4444] {
            let target = directory.appending(path: "\(codec.rawValue).mov")
            let settings = ExportSettings(container: .mov, videoCodec: codec, includeAudio: false)
            try await Exporter.export(compositionID: comp.id, project: project, settings: settings, to: target, services: services)
            let output = try await services.media.importAsset(at: target)
            #expect(output.info.duration == comp.duration)
            if codec == .hevc10 { #expect(output.info.video?.bitDepth == 10) }
            for frame in 0..<frames {
                let delivered = try await services.media.frame(for: output, at: rate.time(ofFrame: frame), access: .exact)
                if codec == .hevc10 { #expect(delivered.pixelFormat == PixelFormats.yuv10) }
                #expect(TestMedia.frameIndex(in: try ContractSupport.bgra(delivered)) == frame, "\(codec) frame \(frame)")
                let actual = try sampledColors(delivered, at: samplePoints)
                for (a, b) in zip(actual, expected[frame]) {
                    #expect(max(abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z)) <= 18, "\(codec) frame \(frame), \(a) vs \(b)")
                }
            }
        }

        let sequence = directory.appending(path: "sequence")
        try await Exporter.export(compositionID: comp.id, project: project, settings: RenderPresets.png,
                                  to: sequence, services: services)
        let gif = directory.appending(path: "delivery.gif")
        try await Exporter.export(compositionID: comp.id, project: project, settings: RenderSettings(destination: .gif),
                                  to: gif, services: services)
        let animated = try #require(CGImageSourceCreateWithURL(gif as CFURL, nil))
        #expect(CGImageSourceGetCount(animated) == frames)
        for frame in 0..<frames {
            let url = sequence.appending(path: String(format: "%04d.png", frame + 1))
            let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let pngImage = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
            let gifImage = try #require(CGImageSourceCreateImageAtIndex(animated, frame, nil))
            #expect(TestMedia.frameIndex(in: try PixelBuffers.make(from: pngImage)) == frame)
            #expect(TestMedia.frameIndex(in: try PixelBuffers.make(from: gifImage)) == frame)
        }
    }

    private func sampledColors(_ frame: VideoFrame, at points: [(Int, Int)]) throws -> [SIMD3<Int>] {
        let pixels = try ContractSupport.bgra(frame)
        return try points.map { x, y in
            let pixel = try #require(PixelBuffers.pixel(in: pixels, x: x, y: y))
            return SIMD3(Int(pixel.r), Int(pixel.g), Int(pixel.b))
        }
    }
}
