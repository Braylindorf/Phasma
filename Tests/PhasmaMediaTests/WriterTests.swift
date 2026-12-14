import CoreVideo
import Foundation
import PhasmaCore
import PhasmaTestSupport
import Testing
@testable import PhasmaMedia

@Suite(.serialized) struct WriterTests {
    @Test(arguments: [true, false]) func tracksCanAdvanceWhileTheOtherWaits(audioFirst: Bool) async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("interleaved.mp4")
        let size = PixelSize(width: 128, height: 72)
        let writer = try MovieWriter(url: url, settings: ExportSettings(), size: size, frameRate: .fps30)
        let (hasAudio, audio) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let (hasPicture, picture) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        try await writer.appendInterleaved { append in
            if audioFirst {
                var iterator = hasAudio.makeAsyncIterator()
                _ = await iterator.next()
            }
            let frame = VideoFrame(pixelBuffer: try TestMedia.makeFrame(index: 0, size: size), time: .zero)
            try await append(frame, .zero)
            picture.yield(())
        } sound: { append in
            if !audioFirst {
                var iterator = hasPicture.makeAsyncIterator()
                _ = await iterator.next()
            }
            let samples = [Float](repeating: 0, count: 1600)
            try await append([samples, samples])
            audio.yield(())
        }
        try await writer.finish()
        let asset = try await MediaLibrary().importAsset(at: url)
        #expect(asset.hasAudio && asset.hasVideo)
    }

    @Test func highPrecisionProResKeepsPremultipliedColor() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let size = PixelSize(width: 128, height: 72)
        let pixelBuffer = try PixelBuffers.make(size: size, format: PixelFormats.rgba16Float)
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        do {
            defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
            let pointer = try #require(CVPixelBufferGetBaseAddress(pixelBuffer))
            for y in 0..<size.height {
                let row = pointer.advanced(by: y * CVPixelBufferGetBytesPerRow(pixelBuffer)).assumingMemoryBound(to: UInt16.self)
                for x in 0..<size.width {
                    let alpha: Float16 = x < size.width / 2 ? 0.5 : 0
                    row[4 * x] = alpha.bitPattern
                    row[4 * x + 1] = 0
                    row[4 * x + 2] = 0
                    row[4 * x + 3] = alpha.bitPattern
                }
            }
        }
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferAlphaChannelModeKey,
                              kCVImageBufferAlphaChannelMode_PremultipliedAlpha, .shouldPropagate)
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pixelBuffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        let url = directory.appendingPathComponent("precision.mov")
        let settings = ExportSettings(container: .mov, videoCodec: .proRes4444, includeAudio: false)
        let writer = try MovieWriter(url: url, settings: settings, size: size, frameRate: .fps30)
        try await writer.append(VideoFrame(pixelBuffer: pixelBuffer, time: .zero), at: .zero)
        try await writer.finish()
        let library = MediaLibrary()
        let asset = try await library.importAsset(at: url)
        let frame = try await library.frame(for: asset, at: .zero, access: .exact)
        let bgra = try ContractSupport.bgra(frame)
        let visible = try #require(PixelBuffers.pixel(in: bgra, x: 20, y: 30))
        let clear = try #require(PixelBuffers.pixel(in: bgra, x: 100, y: 30))
        #expect(abs(Int(visible.r) - 128) <= 5)
        #expect(abs(Int(visible.a) - 128) <= 3)
        #expect(clear.a == 0)
    }
}
