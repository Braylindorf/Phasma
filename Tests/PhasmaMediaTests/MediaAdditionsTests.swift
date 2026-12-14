import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Testing
import PhasmaCore
import PhasmaTestSupport
@testable import PhasmaMedia

@Suite struct MediaAdditionsTests {
    @Test func numberedImportReadsThumbnailsAndReportsGaps() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = try TestMedia.makeStill(in: directory, name: "shot0001", size: PixelSize(width: 80, height: 60), color: .black)
        let second = try TestMedia.makeStill(in: directory, name: "shot0002", size: PixelSize(width: 80, height: 60), color: .white)
        let library = MediaLibrary(cacheDirectory: directory.appendingPathComponent("Cache"))
        let asset = try await library.importAsset(at: first)
        #expect(asset.kind == .video)
        let reframed = try await library.reframeImageSequence(asset, at: .fps24)
        #expect(reframed.info.duration == FrameRate.fps24.time(ofFrame: 2))
        let black = try await library.frame(for: reframed, at: .zero, access: .exact)
        let white = try await library.frame(for: reframed, at: FrameRate.fps24.time(ofFrame: 1), access: .exact)
        #expect(PixelBuffers.pixel(in: black.pixelBuffer, x: 65, y: 35)?.r == 0)
        #expect(PixelBuffers.pixel(in: white.pixelBuffer, x: 65, y: 35)?.r == 255)
        #expect(await library.thumbnail(for: reframed, at: FrameRate.fps24.time(ofFrame: 1), maxPixelHeight: 30)?.height == 30)
        try FileManager.default.moveItem(at: second, to: directory.appendingPathComponent("shot0003.png"))
        await #expect(throws: PhasmaError("The image sequence is missing frame 2.")) {
            _ = try await library.importImageSequence(at: first, frameRate: .fps25)
        }
    }

    @Test func changeOnDiskInvalidatesDecodedColorAtTheSamePath() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let size = PixelSize(width: 80, height: 60)
        let url = try TestMedia.makeStill(in: directory, size: size, color: .black)
        let library = MediaLibrary()
        let asset = try await library.importAsset(at: url)
        let old = library.pictureIdentity(for: asset, at: .zero)
        let black = try await library.frame(for: asset, at: .zero, access: .exact)
        let replacement = try TestMedia.makeStill(in: directory, name: "replace", size: size, color: .white)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: replacement)
        let new = library.pictureIdentity(for: asset, at: .zero)
        let white = try await library.frame(for: asset, at: .zero, access: .exact)
        #expect(new.changedOnDisk && new.key != old.key)
        #expect(PixelBuffers.pixel(in: black.pixelBuffer, x: 65, y: 35)?.r == 0)
        #expect(PixelBuffers.pixel(in: white.pixelBuffer, x: 65, y: 35)?.r == 255)
    }

    @Test func projectOpenRejectsInvalidEditsAndNonFileMedia() throws {
        let root = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let package = root.appending(path: "Check.phasma")
        var project = Project(name: "Check")
        let local = root.appending(path: "still.png")
        let remote = try #require(URL(string: "https://example.invalid/still.png"))
        let still = MediaAsset(name: "Still", url: local, kind: .image, info: MediaInfo(duration: .zero))
        project.assets = [still, still]
        try ProjectFile.write(project, to: package)
        #expect(throws: PhasmaError.self) { try ProjectFile.read(from: package) }
        project.assets = [still]
        project.assets[0].url = remote
        try ProjectFile.write(project, to: package)
        #expect(throws: PhasmaError.self) { try ProjectFile.read(from: package) }
        project.assets[0].url = local
        project.assets[0].proxyURL = remote
        try ProjectFile.write(project, to: package)
        #expect(throws: PhasmaError.self) { try ProjectFile.read(from: package) }
    }

    @Test func relativeMediaAndRecoveryFollowAMovedPackage() async throws {
        let root = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
        let url = try TestMedia.makeStill(in: source)
        let library = MediaLibrary()
        let asset = try await library.importAsset(at: url)
        var project = Project(name: "First")
        project.assets = [asset]
        let package = source.appendingPathComponent("Project.phasma", isDirectory: true)
        try ProjectFile.write(project, to: package)
        project.name = "Second"
        try ProjectFile.write(project, to: package)
        project.name = "Autosaved"
        try ProjectFile.autosave(project, to: package)
        let moved = root.appendingPathComponent("Moved")
        try FileManager.default.moveItem(at: source, to: moved)
        let destination = moved.appendingPathComponent("Project.phasma", isDirectory: true)
        let current = try ProjectFile.read(from: destination)
        #expect(current.name == "Second")
        #expect(current.assets[0].url.path == moved.appendingPathComponent("still.png").path)
        let candidates = ProjectFile.recoverySnapshots(in: destination)
        #expect(try Set(candidates.map { try $0.read().name }) == ["First", "Autosaved"])
        #expect(try candidates.allSatisfy { try $0.read().assets[0].url.path == current.assets[0].url.path })
    }

    @Test func collectingAMovedSequenceKeepsEveryFrameReadable() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("Frames")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
        _ = try TestMedia.makeStill(in: source, name: "frame0001", color: .black)
        _ = try TestMedia.makeStill(in: source, name: "frame0002", color: .white)
        let library = MediaLibrary()
        let asset = try await library.importImageSequence(at: source, frameRate: .fps25)
        var composition = Composition(name: "Media", size: PixelSize(width: 400, height: 300))
        composition.layers = [Layer.footage(asset, in: composition)]
        var project = Project()
        project.assets = [asset]
        project.compositions = [composition]
        let package = directory.appendingPathComponent("Collected.phasma", isDirectory: true)
        let collected = try await ProjectFile.collectFiles(project, into: package)
        try FileManager.default.removeItem(at: source)
        let copied = try #require(collected.assets.first)
        #expect(copied.url.path.hasPrefix(package.path))
        let picture = try await library.frame(for: copied, at: FrameRate.fps25.time(ofFrame: 1), access: .exact)
        #expect(PixelBuffers.pixel(in: picture.pixelBuffer, x: 300, y: 100)?.r == 255)
    }

    @Test func matteInterpretationRestoresPremultipliedRGB() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let buffer = try PixelBuffers.make(size: PixelSize(width: 16, height: 16))
        PixelBuffers.draw(into: buffer) {
            $0.clear(CGRect(x: 0, y: 0, width: 16, height: 16))
            $0.setFillColor(red: 1, green: 0.5, blue: 0.5, alpha: 0.5)
            $0.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        let url = directory.appendingPathComponent("white-matte.png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(PixelBuffers.cgImage(from: buffer)), nil)
        try #require(CGImageDestinationFinalize(destination))
        let media = MediaLibrary()
        let asset = try await media.importAsset(at: url)
        let interpretation = FootageInterpretation(alpha: .premultiplied(matte: .white))
        let frame = try await media.frame(for: asset, at: .zero, access: .exact, interpretation: interpretation)
        let pixel = try #require(PixelBuffers.pixel(in: frame.pixelBuffer, x: 4, y: 4))
        #expect(abs(Int(pixel.r) - 128) <= 2)
        #expect(pixel.g <= 2 && pixel.b <= 2)
        #expect(abs(Int(pixel.a) - 128) <= 2)
    }

    @Test func footageInterpretationMapsRateAndFiniteLoops() {
        let size = PixelSize(width: 2, height: 2)
        let asset = MediaAsset(name: "Footage", url: URL(fileURLWithPath: "/tmp/interpretation.mov"), kind: .video,
                               info: MediaInfo(duration: MediaTime(seconds: 1),
                                               video: VideoStreamInfo(encodedSize: size, displaySize: size, frameRate: .fps24)))
        let interpretation = FootageInterpretation(frameRate: .fps30, loopCount: 2)
        #expect(interpretation.sourceTime(MediaTime(seconds: 0.4), for: asset) == MediaTime(seconds: 0.5))
        #expect(interpretation.sourceTime(MediaTime(seconds: 1.2), for: asset) == MediaTime(seconds: 0.5))
        #expect(interpretation.sourceTime(MediaTime(seconds: 1.6), for: asset) == MediaTime(seconds: 1) - MediaTime(ticks: 1))
    }
}

extension MediaAdditionsTests {
    @Test func assetAlphaSelectsDistinctDecodedFramesAndThumbnails() async throws {
        let folder = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let size = PixelSize(width: 32, height: 20)
        let buffer = try PixelBuffers.make(size: size)
        PixelBuffers.draw(into: buffer) { context in
            context.setFillColor(red: 1, green: 0.5, blue: 0.5, alpha: 0.5)
            context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
        }
        let url = folder.appending(path: "alpha.png")
        let image = try #require(PixelBuffers.cgImage(from: buffer))
        let output = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, image, nil)
        try #require(CGImageDestinationFinalize(output))
        let media = MediaLibrary()
        var asset = try await media.importAsset(at: url)

        let automatic = try await media.frame(for: asset, at: .zero, access: .exact)
        asset.interpretation.alpha = .straight
        let straight = try await media.frame(for: asset, at: .zero, access: .exact)
        let tag = CVBufferCopyAttachment(straight.pixelBuffer, kCVImageBufferAlphaChannelModeKey, nil) as? String
        #expect(tag == kCVImageBufferAlphaChannelMode_StraightAlpha as String)
        let straightPixel = try #require(PixelBuffers.pixel(in: straight.pixelBuffer, x: 4, y: 4))
        #expect(straightPixel.r >= 250 && abs(Int(straightPixel.a) - 128) <= 2)

        asset.interpretation.alpha = .premultiplied(matte: .white)
        let corrected = try await media.frame(for: asset, at: .zero, access: .exact)
        let correctedPixel = try #require(PixelBuffers.pixel(in: corrected.pixelBuffer, x: 4, y: 4))
        #expect(correctedPixel.g <= 3 && correctedPixel.b <= 3)
        #expect(abs(Int(correctedPixel.r) - 128) <= 2 && abs(Int(correctedPixel.a) - 128) <= 2)

        asset.interpretation.alpha = .ignore
        let opaque = try await media.frame(for: asset, at: .zero, access: .exact)
        let opaquePixel = try #require(PixelBuffers.pixel(in: opaque.pixelBuffer, x: 4, y: 4))
        #expect(opaquePixel.a == 255 && opaquePixel.r >= 250)
        #expect(opaque.pixelBuffer !== automatic.pixelBuffer && opaque.pixelBuffer !== straight.pixelBuffer)
        let thumbnail = try #require(await media.thumbnail(for: asset, at: .zero, maxPixelHeight: 10))
        #expect(thumbnail.height == 10)
        let thumbnailBuffer = try PixelBuffers.make(from: thumbnail)
        #expect(PixelBuffers.pixel(in: thumbnailBuffer, x: 4, y: 4)?.a == 255)
    }
}

extension MediaAdditionsTests {
    @Test func numberedSequenceUsesTheInterpretationRateForFramesAndThumbnails() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let size = PixelSize(width: 80, height: 60)
        let first = try TestMedia.makeStill(in: directory, name: "override0001", size: size, color: .black)
        _ = try TestMedia.makeStill(in: directory, name: "override0002", size: size, color: .white)
        let library = MediaLibrary(cacheDirectory: directory.appending(path: "Cache"))
        var asset = try await library.importImageSequence(at: first, frameRate: .fps30)
        let between = MediaTime(seconds: 0.036)
        let native = try await library.frame(for: asset, at: between, access: .exact)
        #expect(native.time == FrameRate.fps30.frameDuration)
        asset.interpretation.frameRate = .fps24
        let interpreted = try await library.frame(for: asset, at: between, access: .exact)
        #expect(interpreted.time == .zero)
        let next = try await library.frame(for: asset, at: FrameRate.fps24.frameDuration, access: .exact)
        #expect(next.time == FrameRate.fps24.frameDuration)
        let thumbnail = try #require(await library.thumbnail(for: asset, at: between, maxPixelHeight: 30))
        #expect(PixelBuffers.pixel(in: try PixelBuffers.make(from: thumbnail), x: 32, y: 18)?.r == 0)
    }
}
