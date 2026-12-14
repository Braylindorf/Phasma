import CoreVideo
import CryptoKit
import Foundation
import ImageIO
import PhasmaCore
import PhasmaTestSupport
import Testing
import UniformTypeIdentifiers
@testable import PhasmaEngine
@testable import PhasmaRender

@Suite(.serialized)
struct TextBenchmarkPictures {
    @Test(arguments: [1.0, 0.5, 0.25])
    func drawingOutlinePixels(scale: Double) async throws {
        let services = try EngineServices()
        let size = PixelSize.hd1080
        let document = TextDocument(text: TextBenchmarkOutline.paragraph,
                                    style: TextStyle(fontName: "Palatino-Roman", fontSize: 61, fillColor: .white))
        for fillOpacity in [0.0, 100] {
            for halo in [false, true] {
                var comp = Composition(name: "Draw-on", size: size, duration: MediaTime(seconds: 11))
                comp.layers = [try TextBenchmarkOutline.layer(in: comp, document: document, fillOpacity: fillOpacity, halo: halo)]
                var project = Project(name: comp.name)
                project.compositions = [comp]
                let evaluator = services.mediaPlanning(for: project).evaluator(for: project)
                let time = comp.frameRate.time(ofFrame: 217)
                let plan = try #require(evaluator.plan(comp.id, RenderRequest(time: time, scale: scale, intent: .final)))
                let options = RenderOptions(highPrecision: true)
                services.compositor.purgeCaches()
                let cold = try await services.compositor.render(plan, sources: SourceFrames(), options: options)
                let warm = try await services.compositor.render(plan, sources: SourceFrames(), options: options)
                let expected = try pixelDigest(cold)
                #expect(try pixelDigest(warm) == expected)
                if halo {
                    services.compositor.purgeCaches()
                    let exactSize = try await FrameEncoder.$usesPooledVectorBacking.withValue(false) {
                        try await services.compositor.render(plan, sources: SourceFrames(), options: options)
                    }
                    #expect(try pixelDigest(exactSize) == expected)
                }
                if let pictures = ProcessInfo.processInfo.environment["PHASMA_PICTURE_DIR"] {
                    let directory = URL(fileURLWithPath: pictures, isDirectory: true)
                    let name = "s5-outline-\(Int(fillOpacity))-halo-\(halo)-scale-\(scale)"
                    try expected.description.write(to: directory.appending(path: name + ".sha256"), atomically: true, encoding: .utf8)
                    let image = try #require(PixelBuffers.cgImage(from: try ContractSupport.bgra(cold)))
                    let file = directory.appending(path: name + ".png")
                    let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil))
                    CGImageDestinationAddImage(destination, image, nil)
                    try #require(CGImageDestinationFinalize(destination))
                }
            }
        }
    }

    @Test func energyHaloTitleOverBlackAndGray() async throws {
        guard let pictures = ProcessInfo.processInfo.environment["PHASMA_PICTURE_DIR"] else { return }
        let directory = URL(fileURLWithPath: pictures, isDirectory: true)
        let services = try EngineServices()
        let gray = RGBAColor(red: 0.37, green: 0.37, blue: 0.37)
        for radius in [24.0, 96, 300] {
            let (project, comp) = try title(radius: radius, size: PixelSize(width: 960, height: 540), fontSize: 142)
            let evaluator = services.mediaPlanning(for: project).evaluator(for: project)
            let plan = try #require(evaluator.plan(comp.id, RenderRequest(time: .zero, intent: .final)))
            for (name, color) in [("black", RGBAColor.black), ("gray", gray)] {
                let frame = try await services.compositor.render(plan, sources: SourceFrames(), options: RenderOptions(background: color))
                let image = try #require(PixelBuffers.cgImage(from: try ContractSupport.bgra(frame)))
                let file = directory.appending(path: "s2-halo-\(Int(radius))-\(name).png")
                let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil))
                CGImageDestinationAddImage(destination, image, nil)
                try #require(CGImageDestinationFinalize(destination))
            }
        }
    }

    @Test func contourHaloSurvivesProRes4444AlphaDelivery() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let services = try EngineServices()
        let (project, comp) = try title(radius: 24, size: PixelSize(width: 320, height: 180), fontSize: 49)
        let evaluator = services.mediaPlanning(for: project).evaluator(for: project)
        let plan = try #require(evaluator.plan(comp.id, RenderRequest(time: .zero, intent: .final)))
        let expected = try await services.compositor.render(plan, sources: SourceFrames())
        let target = directory.appending(path: "halo.mov")
        try await Exporter.export(compositionID: comp.id, project: project,
                                  settings: ExportSettings(container: .mov, videoCodec: .proRes4444, includeAudio: false),
                                  to: target, services: services)
        let asset = try await services.media.importAsset(at: target)
        let actual = try await services.media.frame(for: asset, at: .zero, access: .exact)
        let before = try ContractSupport.bgra(expected), after = try ContractSupport.bgra(actual)
        var transparent = 0, translucent = 0, opaque = 0
        for y in stride(from: 0, to: comp.size.height, by: 3) {
            for x in stride(from: 0, to: comp.size.width, by: 3) {
                let a = try #require(PixelBuffers.pixel(in: before, x: x, y: y)?.a)
                let b = try #require(PixelBuffers.pixel(in: after, x: x, y: y)?.a)
                try #require(abs(Int(a) - Int(b)) <= 8)
                if a == 0 { transparent += 1 }
                else if a <= 245 { translucent += 1 }
                else { opaque += 1 }
            }
        }
        #expect(transparent > 0 && translucent > 0 && opaque > 0)
    }

    private func title(radius: Double, size: PixelSize, fontSize: Double) throws -> (Project, Composition) {
        var comp = Composition(name: "Energy Halo", size: size, duration: FrameRate.fps30.time(ofFrame: 2))
        let style = TextStyle(fontName: "HelveticaNeue-Bold", fontSize: fontSize, fillColor: nil,
                              strokeColor: RGBAColor(red: 0.68, green: 0.88, blue: 1), strokeWidth: fontSize * 0.04)
        let document = TextDocument(text: "MOTION\nGRAPHICS", style: style, justification: .center)
        var layer = Layer.text(document, name: "Title", position: Vec2(Double(size.width) * 0.5, Double(size.height) * 0.42), in: comp)
        let descriptor = try #require(EffectCatalog.descriptor(for: "stylize.energyHalo"))
        var halo = descriptor.makeInstance()
        halo.params["intensity"] = .number(540)
        halo.params["falloff"] = .number(0.8)
        halo.params["radius"] = .number(radius)
        layer.effects = [halo]
        comp.layers = [layer]
        var project = Project(name: comp.name)
        project.compositions = [comp]
        return (project, comp)
    }

    /// Compare every half-float channel, excluding the padding between rows.
    private func pixelDigest(_ frame: VideoFrame) throws -> SHA256.Digest {
        let buffer = frame.pixelBuffer
        try #require(CVPixelBufferGetPixelFormatType(buffer) == PixelFormats.rgba16Float)
        try #require(CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var hash = SHA256()
        for row in 0..<frame.size.height {
            hash.update(bufferPointer: UnsafeRawBufferPointer(start: base.advanced(by: row * stride),
                                                              count: frame.size.width * MemoryLayout<SIMD4<Float16>>.stride))
        }
        return hash.finalize()
    }
}
