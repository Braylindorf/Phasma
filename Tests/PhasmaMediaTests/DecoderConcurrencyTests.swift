import Foundation
import PhasmaCore
import PhasmaMedia
import PhasmaTestSupport
import Testing

@Test func concurrentPictureAndSoundDecodesComplete() async throws {
    let directory = try TestMedia.makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let rate = FrameRate.fps30
    let frameCount = 36
    let movie = try TestMedia.makeMovie(in: directory, size: PixelSize(width: 128, height: 72),
                                        frameRate: rate, frameCount: frameCount)
    let inspector = MediaLibrary(cacheDirectory: directory)
    let asset = try await inspector.importAsset(at: movie)
    let count = 3 * ProcessInfo.processInfo.activeProcessorCount
    let sampleCount = rate.time(ofFrame: frameCount).sampleIndex(at: 48_000)

    try await withThrowingTaskGroup(of: Void.self) { group in
        for index in 0..<count {
            // Independent libraries and cache paths keep the requests cold. Each opens its own
            // decoder even though the small fixture is shared.
            let library = MediaLibrary(cacheDirectory: directory.appending(path: "Decode-\(index)"))
            group.addTask {
                let frame = try await library.frame(for: asset, at: .zero, access: .exact)
                let bgra = try ContractSupport.bgra(frame)
                #expect(TestMedia.frameIndex(in: bgra) == 0)
            }
            group.addTask {
                let sound = try await library.audio(for: asset, sampleRate: 48_000)
                #expect(sound.frameCount == sampleCount)
                #expect(sound.channelCount == 2)
            }
        }
        try await group.waitForAll()
    }
}
