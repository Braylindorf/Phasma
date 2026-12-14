import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import PhasmaCore
import PhasmaMedia
import PhasmaRender
import PhasmaTestSupport
import Testing
import UniformTypeIdentifiers
@testable import PhasmaEngine

@Suite(.serialized) struct InterpretedMediaTests {
    @Test func rec709CodeValuesRetaggedAsP3MatchTheSameValuesInTrueP3() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let media = MediaLibrary(cacheDirectory: directory.appending(path: "cache"))
        let ordinary = try await media.importAsset(at: writePatch("709", space: CGColorSpace.sRGB, in: directory))
        let trueP3 = try await media.importAsset(at: writePatch("p3", space: CGColorSpace.displayP3, in: directory))
        #expect(ordinary.info.video?.color.primaries == .rec709)
        #expect(trueP3.info.video?.color.primaries == .p3)
        var retagged = ordinary
        retagged.interpretation.primariesOverride = .p3
        let base = try await media.frame(for: ordinary, at: .zero, access: .exact)
        let tagged = try await media.frame(for: retagged, at: .zero, access: .exact)
        let p3 = try await media.frame(for: trueP3, at: .zero, access: .exact)
        #expect(base.color.primaries == .rec709 && tagged.color.primaries == .p3)
        #expect(tagged.color == p3.color)
        #expect(tagged.color.matrix == base.color.matrix)
        #expect(tagged.color.isFullRange == base.color.isFullRange)
        #expect(tagged.rotationDegrees == base.rotationDegrees)
        #expect(base.pixelBuffer !== tagged.pixelBuffer)

        func render(_ asset: MediaAsset) async throws -> VideoFrame {
            var comp = Composition(size: PixelSize(width: 32, height: 32), duration: .init(seconds: 1))
            comp.layers = [.footage(asset, in: comp)]
            comp.workArea = .zero
            var project = Project()
            project.assets = [asset]
            project.compositions = [comp]
            // A fresh compositor exercises the decoder independent of Eval's content-key implementation.
            let services = EngineServices(media: media, compositor: try Compositor())
            let preview = PreviewEngine(services: services, usesAudioDevice: false)
            preview.setProject(project, compositionID: comp.id)
            return try await preview.frame(at: .zero)
        }
        let retaggedPixels = try await pictureBytes(render(retagged))
        let p3Pixels = try await pictureBytes(render(trueP3))
        let basePixels = try await pictureBytes(render(ordinary))
        #expect(retaggedPixels == p3Pixels)
        #expect(retaggedPixels != basePixels)

        let baseThumbnail = try #require(await media.thumbnail(for: ordinary, at: .zero, maxPixelHeight: 24))
        let taggedThumbnail = try #require(await media.thumbnail(for: retagged, at: .zero, maxPixelHeight: 24))
        let trueThumbnail = try #require(await media.thumbnail(for: trueP3, at: .zero, maxPixelHeight: 24))
        let exposed = try readThumbnail(taggedThumbnail)
        #expect(exposed != (try readThumbnail(baseThumbnail)))
        let expected = try readThumbnail(trueThumbnail)
        #expect(zip(exposed, expected).allSatisfy { abs(Int($0) - Int($1)) <= 3 })
    }

    @Test func sameFileImportsAreOrderIndependentThroughMatteAndDisplacementWithProxy() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let size = PixelSize(width: 160, height: 90)
        let movie = try TestMedia.makeMovie(in: directory, size: size, frameCount: 6, audio: false)
        let media = MediaLibrary(cacheDirectory: directory.appending(path: "cache"))
        let services = EngineServices(media: media, compositor: try Compositor())
        let matteAsset = try await media.importAsset(at: movie)
        var mapAsset = try await media.importAsset(at: movie)
        mapAsset.interpretation.primariesOverride = .p3
        mapAsset = try await media.makeProxy(for: mapAsset, in: directory)
        #expect(media.hasProxy(for: mapAsset))
        let rate = FrameRate.fps30
        var comp = Composition(size: size, duration: rate.time(ofFrame: 6))
        comp.workArea = .zero
        var matte = Layer.footage(matteAsset, in: comp)
        matte.switches.isVisible = false
        var map = Layer.footage(mapAsset, in: comp)
        map.switches.isVisible = false
        var matted = Layer.solid(name: "Matte fill", color: .white, in: comp)
        matted.outPoint = rate.time(ofFrame: 2)
        matted.matte = TrackMatte(layerID: matte.id, channel: .luma)
        var displaced = Layer.solid(name: "Displaced", color: .black, size: PixelSize(width: 25, height: 25), in: comp)
        displaced.outPoint = rate.time(ofFrame: 2)
        displaced.effects = [try ReferenceComposition.effect("distort.displacementMap", ["map": .layer(map.id)])]
        comp.layers = [matte, map, displaced, matted, .solid(name: "Background", color: .black, in: comp)]
        var project = Project()
        project.compositions = [comp]
        project.assets = [matteAsset, mapAsset]
        let preview = PreviewEngine(services: services, usesAudioDevice: false)
        preview.setProject(project, compositionID: comp.id)

        let time = rate.time(ofFrame: 1)
        let unaffectedTime = rate.time(ofFrame: 4)
        let original = try await preview.frame(at: time)
        let unaffected = try await preview.frame(at: unaffectedTime)
        func plan(_ project: Project) throws -> FramePlan {
            try #require(services.mediaPlanning(for: project).evaluator(for: project).plan(comp.id, RenderRequest(time: time)))
        }
        let v1 = try plan(project)
        #expect(try services.mediaPlanning(for: project).keys[movie] == MediaFileFingerprint(url: movie).key)
        project.assets.swapAt(0, 1)
        let v2 = try plan(project)
        #expect(v1.key == v2.key)
        preview.setProject(project, compositionID: comp.id)
        #expect(try await preview.frame(at: time).pixelBuffer === original.pixelBuffer)

        media.useProxies = true
        let proxyPlan = try plan(project)
        #expect(proxyPlan.key != v2.key)
        let decodedProxy = try await media.frame(for: mapAsset, at: time, access: .exact)
        #expect(decodedProxy.size == size.scaled(by: 0.5))
        #expect(decodedProxy.color.primaries == .p3)
        let cached = try await preview.frame(at: time)
        let freshServices = EngineServices(media: media, compositor: try Compositor())
        freshServices.compositor.setLayerCacheBudget(bytes: 0)
        let fresh = PreviewEngine(services: freshServices, usesAudioDevice: false)
        fresh.cacheBudgetBytes = 0
        fresh.setProject(project, compositionID: comp.id)
        #expect(try await pictureBytes(cached) == pictureBytes(fresh.frame(at: time)))
        #expect(try await preview.frame(at: unaffectedTime).pixelBuffer === unaffected.pixelBuffer)

        let proxyURL = try #require(mapAsset.proxyURL)
        // Replacing the approval's original revision stales a valid proxy, including after reopening.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 5)], ofItemAtPath: movie.path)
        let reopened = MediaLibrary(cacheDirectory: media.cacheLocation)
        let reopenedServices = EngineServices(media: reopened, compositor: try Compositor())
        reopened.useProxies = true
        #expect(reopenedServices.mediaPlanning(for: project).proxyFallbacks == [mapAsset.id])
        #expect(try await reopened.frame(for: mapAsset, at: time, access: .exact).size == size)

        try FileManager.default.removeItem(at: proxyURL)
        let (frames, signal) = AsyncStream<PreviewFrame>.makeStream()
        let listener = preview.observeFrames { signal.yield($0) }
        defer { listener.cancel(); signal.finish() }
        preview.seek(to: time)
        var delivered = frames.makeAsyncIterator()
        _ = try #require(await delivered.next())
        #expect(preview.currentStatus.diagnostics.filter { $0.message.contains("Using the original") }.count == 1)
        #expect(try await pictureBytes(preview.frame(at: time)) == pictureBytes(original))
    }

    private func writePatch(_ name: String, space: CFString, in directory: URL) throws -> URL {
        let colors = try #require(CGColorSpace(name: space))
        let data = Data((0..<(32 * 32)).flatMap { _ -> [UInt8] in [186, 91, 67, 255] })
        let provider = try #require(CGDataProvider(data: data as CFData))
        let image = try #require(CGImage(width: 32, height: 32, bitsPerComponent: 8, bitsPerPixel: 32,
                                         bytesPerRow: 32 * 4, space: colors,
                                         bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                         provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let url = directory.appending(path: name + ".png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return url
    }

    private func readThumbnail(_ image: CGImage) throws -> [UInt8] {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let pixel = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
        return Array(UnsafeBufferPointer(start: pixel, count: 4))
    }
}
