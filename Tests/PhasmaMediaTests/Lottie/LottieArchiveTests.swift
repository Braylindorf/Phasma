import CoreGraphics
import Foundation
import ImageIO
import PhasmaCore
import PhasmaMedia
import Testing
import UniformTypeIdentifiers

struct LottieArchiveTests {
    @Test(arguments: [1, 2])
    func storedAndDeflatedArchivesExtractImages(version: Int) throws {
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }
        let animations = version == 1 ? "animations" : "a"
        let images = version == 1 ? "images" : "i"
        let animationDirectory = folder.url.appendingPathComponent(animations)
        let imageDirectory = folder.url.appendingPathComponent(images)
        for directory in [animationDirectory, imageDirectory] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let file = try makePNG(in: imageDirectory, name: "plate")
        let imageName = file.lastPathComponent
        let animation = lottieFixture("""
            {"ty":2,"ind":1,"nm":"Plate","refId":"image","ks":{"p":{"k":[50,60]}}}
            """, extra: """
            ,"assets":[{"id":"image","w":20,"h":15,"u":"images/","p":"\(imageName)","e":0}]
            """)
        let manifest = """
            {"version":"\(version)","animations":[{"id":"plate"}]}
            """
        try Data(animation.utf8).write(to: animationDirectory.appendingPathComponent("plate.json"))
        try Data(manifest.utf8).write(to: folder.url.appendingPathComponent("manifest.json"))
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = folder.url
        zip.arguments = ["-q", version == 1 ? "-0" : "-9", "animation.zip", "manifest.json",
                         "\(animations)/plate.json", "\(images)/\(imageName)"]
        try zip.run()
        zip.waitUntilExit()
        try #require(zip.terminationStatus == 0)
        let archive = folder.url.appendingPathComponent("animation.lottie")
        try FileManager.default.moveItem(at: folder.url.appendingPathComponent("animation.zip"), to: archive)
        #expect(Lottie.isAnimation(at: archive))

        let result = try folder.load(archive)
        let asset = try #require(result.assets.first)
        #expect(asset.kind == .image)
        #expect(asset.info.video?.displaySize == PixelSize(width: 20, height: 15))
        #expect(asset.url.deletingLastPathComponent().path == folder.url.appendingPathComponent("Extracted").path)
        #expect(try Data(contentsOf: asset.url) == Data(contentsOf: file))
        #expect(result.compositions[0].layers[0].source.assetID == asset.id)
        let copy = try folder.roundTrip(result)
        let embedded = try #require(copy.assets.first)
        #expect(try Data(contentsOf: embedded.url) == Data(contentsOf: file))

        let damaged = folder.url.appendingPathComponent("damaged.lottie")
        let data = try Data(contentsOf: archive)
        try data.dropLast().write(to: damaged)
        #expect(!Lottie.isAnimation(at: damaged))
        #expect(throws: PhasmaError.self) { try Lottie.importAnimation(at: damaged) }
    }

    @Test func sidecarImageStaysAtItsOriginalURL() throws {
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }
        let image = try makePNG(in: folder.url, name: "sidecar")
        let result = try folder.importJSON(lottieFixture("""
            {"ty":2,"ind":4,"refId":"sidecar","nm":"Sidecar"}
            """, extra: """
            ,"assets":[{"id":"sidecar","p":"\(image.lastPathComponent)","u":"","e":0}]
            """))
        #expect(result.assets.count == 1)
        let asset = try #require(result.assets.first)
        #expect(asset.url.resolvingSymlinksInPath() == image.resolvingSymlinksInPath())
        _ = try folder.roundTrip(result)
    }
    private func makePNG(in directory: URL, name: String) throws -> URL {
        let url = directory.appendingPathComponent(name).appendingPathExtension("png")
        let context = try #require(CGContext(data: nil, width: 20, height: 15, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.8, green: 0.3, blue: 0.1, alpha: 0.5)
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 15))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return url
    }

}
