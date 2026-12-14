import CoreGraphics
import CoreVideo
import Foundation
import PhasmaCore
import PhasmaEngine
import PhasmaMedia
import PhasmaTestSupport

struct ReferenceComposition {
    enum Kind: String, CaseIterable {
        case m1 = "M1"
        case m2 = "M2"
    }

    static let duration = MediaTime(seconds: 10)
    static let frameCount = 300

    let project: Project
    let composition: Composition
    let movableTitle: UUID?

    static func make(_ kind: Kind, in directory: URL, services: EngineServices) async throws -> Self {
        let tone = try TestMedia.makeTone(in: directory, name: "\(kind.rawValue)-guide", seconds: duration.seconds)
        let guide = try await services.media.importAsset(at: tone)
        return switch kind {
        case .m1: try await typography(in: directory, media: services.media, guide: guide)
        case .m2: try await keyedPlate(in: directory, media: services.media, guide: guide)
        }
    }

    private static func typography(in directory: URL, media: MediaLibrary, guide: MediaAsset) async throws -> Self {
        var comp = Composition(name: "M1 Motion Typography", size: .hd1080, duration: duration)
        var nested = Composition(name: "Six-path Motif", size: PixelSize(width: 480, height: 240), duration: duration)
        nested.layers = (0..<6).map { i in
            var layer = shape(i, in: nested)
            layer.transform.position = .vec2(58 + Double(i % 3) * 156, 58 + Double(i / 3) * 120)
            return layer
        }
        let stillURL = try TestMedia.makeStill(in: directory, size: comp.size,
                                               color: RGBAColor(red: 0.10, green: 0.15, blue: 0.30))
        let still = try await media.importAsset(at: stillURL)
        var blur = Layer.adjustment(name: "Blur the Background", in: comp)
        blur.effects = [try effect("blur.gaussian", ["radius": .number(8), "repeatEdge": .bool(true)])]

        let titles: [Layer] = (0..<12).map { i in
            let word = i == 0 ? "PHASMA" : ["MOTION", "TYPE", "FRAME", "FORM"][i % 4]
            let place = Vec2(100 + Double(i % 4) * 422, 175 + Double(i / 4) * 300)
            var title = Layer.text(TextDocument(text: word, style: TextStyle(fontName: "Helvetica-Bold", fontSize: 72)),
                                   name: "\(word) \(i + 1)", position: place, in: comp)
            if (1...4).contains(i) { title.transform.position = motion(from: place, by: Vec2(72, -22)) }
            return title
        }
        let shapes = (0..<24).map { i in
            var layer = shape(i, in: comp)
            let place = i < 4
                ? Vec2(115 + Double(i) * 76, 138)
                : Vec2(118 + Double(i % 8) * 211, 235 + Double(i / 8) * 245)
            layer.transform.position = motion(from: place, by: Vec2(60, -45))
            if i < 4 { layer.matte = TrackMatte(layerID: titles[0].id) }
            return layer
        }
        let solids = (0..<8).map { i in
            var layer = Layer.solid(name: "Tile \(i + 1)", color: palette(i), size: PixelSize(width: 170, height: 108), in: comp)
            layer.transform.position = motion(from: Vec2(168 + Double(i) * 216, 935), by: Vec2(-35, -76))
            return layer
        }
        let motifs = [Vec2(510, 376), Vec2(1370, 690)].map { place in
            var layer = Layer.precomp(nested, in: comp)
            layer.transform.position = .vec2(place.x, place.y)
            return layer
        }
        comp.layers = shapes + titles + solids + motifs + [blur, .footage(still, in: comp), .footage(guide, in: comp)]
        return try makeProject(comp, assets: [still, guide], nested: [nested], movableTitle: titles[1].id)
    }

    private static func keyedPlate(in directory: URL, media: MediaLibrary, guide: MediaAsset) async throws -> Self {
        let uhd = PixelSize(width: 3840, height: 2160)
        var comp = Composition(name: "M2 Keyed UHD Plate", size: uhd, duration: duration)
        let plateURL = try await ReferenceMovies.write(in: directory, name: "M2-plate", size: uhd, codec: .hevc10,
                                                       makeFrame: ReferenceMovies.plate)
        let foregroundURL = try await ReferenceMovies.write(in: directory, name: "M2-foreground", size: .hd1080,
                                                            codec: .h264, makeFrame: ReferenceMovies.subject)
        let plate = try await media.importAsset(at: plateURL)
        let foreground = try await media.importAsset(at: foregroundURL)
        guard plate.info.video?.bitDepth == 10, plate.info.video?.displaySize == uhd,
              foreground.info.video?.displaySize == .hd1080 else {
            throw PhasmaError("The generated M2 footage has the wrong bit depth or dimensions.")
        }
        var keyed = Layer.footage(foreground, in: comp)
        let path = garbagePath(offset: 0)
        var mask = Mask(name: "Traveling Garbage Mask", path: path)
        mask.path.keyframes = [Keyframe(time: .zero, value: .path(path)),
                               Keyframe(time: duration, value: .path(garbagePath(offset: 160)))]
        keyed.masks = [mask]
        var matte = Layer.text(TextDocument(text: "PHASMA", style: TextStyle(fontName: "Helvetica-Bold", fontSize: 535)),
                               name: "Text Matte", position: Vec2(760, 1390), in: comp)
        matte.switches.isVisible = false
        keyed.matte = TrackMatte(layerID: matte.id)
        keyed.effects = [
            try effect("keying.keylight", ["screen": .color(ReferenceMovies.screen), "despill": .number(30)]),
            try effect("keying.spillSuppressor", ["screen": .color(ReferenceMovies.screen)]),
            try effect("color.exposure", ["exposure": .number(0.25)]),
            try effect("perspective.dropShadow", ["softness": .number(18), "distance": .number(24)]),
        ]
        comp.layers = [matte, keyed, .footage(plate, in: comp), .footage(guide, in: comp)]
        return try makeProject(comp, assets: [plate, foreground, guide])
    }

    private static func makeProject(_ comp: Composition, assets: [MediaAsset], nested: [Composition] = [],
                                    movableTitle: UUID? = nil) throws -> Self {
        var project = Project(name: comp.name)
        project.assets = assets
        project.compositions = [comp] + nested
        if let issue = project.validate().first { throw PhasmaError(issue.message) }
        return Self(project: project, composition: comp, movableTitle: movableTitle)
    }

    static func effect(_ id: String, _ values: [String: PropertyValue]) throws -> EffectInstance {
        guard let descriptor = EffectCatalog.descriptor(for: id) else { throw PhasmaError("The reference effect \(id) is unavailable.") }
        var instance = descriptor.makeInstance()
        for (parameter, value) in values {
            guard instance.params[parameter] != nil else {
                throw PhasmaError("The reference effect \(id) has no \(parameter) parameter.")
            }
            instance.params[parameter]?.base = value
        }
        return instance
    }

    private static func shape(_ number: Int, in comp: Composition) -> Layer {
        var item = ShapeItem(type: number.isMultiple(of: 2) ? .ellipse : .rectangle)
        item.properties["size"] = .vec2(48 + Double(number % 5) * 17, 86)
        return .shape(.simple(item, fill: palette(number)), name: "Path \(number + 1)", in: comp)
    }

    private static func motion(from start: Vec2, by delta: Vec2) -> AnimatedProperty {
        AnimatedProperty(.vec2(start), keyframes: [
            Keyframe(time: .zero, value: .vec2(start)),
            Keyframe(time: duration, value: .vec2(start + delta)),
        ], isSpatial: true)
    }

    private static func garbagePath(offset: Double) -> BezierPath {
        BezierPath(vertices: (0..<12).map { i in
            let angle = Double(i) * .pi / 6
            return PathVertex(x: 880 + offset + cos(angle) * 695, y: 550 + sin(angle) * 485)
        })
    }

    private static func palette(_ number: Int) -> RGBAColor {
        let colors = [RGBAColor(red: 0.96, green: 0.32, blue: 0.28), RGBAColor(red: 0.18, green: 0.80, blue: 0.68),
                      RGBAColor(red: 0.97, green: 0.70, blue: 0.27), RGBAColor(red: 0.52, green: 0.62, blue: 0.95)]
        return colors[number % colors.count]
    }
}

private enum ReferenceMovies {
    static let screen = RGBAColor(red: 0.08, green: 0.82, blue: 0.12)

    static func write(in directory: URL, name: String, size: PixelSize, codec: VideoCodec,
                      makeFrame: (Int, PixelSize) throws -> CVPixelBuffer) async throws -> URL {
        let url = directory.appendingPathComponent(name).appendingPathExtension("mp4")
        let writer = try MovieWriter(url: url, settings: ExportSettings(videoCodec: codec, includeAudio: false),
                                     size: size, frameRate: .fps30)
        for index in 0..<ReferenceComposition.frameCount {
            let time = FrameRate.fps30.time(ofFrame: index)
            let frame = try autoreleasepool { try makeFrame(index, size) }
            try await writer.append(VideoFrame(pixelBuffer: frame, time: time), at: time)
        }
        try await writer.finish(videoEnd: ReferenceComposition.duration)
        return url
    }

    static func plate(_ index: Int, _ size: PixelSize) throws -> CVPixelBuffer {
        let buffer = try PixelBuffers.make(size: size, format: PixelFormats.yuv10)
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
            throw PhasmaError("The reference plate buffer could not be filled.")
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)?.assumingMemoryBound(to: UInt16.self),
              let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)?.assumingMemoryBound(to: UInt16.self) else {
            throw PhasmaError("The reference plate is missing its 10-bit planes.")
        }
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) / MemoryLayout<UInt16>.stride
        let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) / MemoryLayout<UInt16>.stride
        // Video-range BT.709 sample codes are left-aligned in each 16-bit word. The sky ramps
        // through adjacent 10-bit codes and the low skyline pans under it.
        for row in 0..<size.height {
            let dst = luma.advanced(by: row * lumaStride)
            dst.update(repeating: UInt16(160 + (size.height - row) * 500 / size.height) << 6, count: size.width)
            for building in 0..<12 {
                let origin = building * 351 - index * 5 / 4
                let height = 430 + (building * 103) % 380
                guard row >= size.height - height else { continue }
                let start = max(0, origin), end = min(size.width, origin + 287)
                if start < end { dst.advanced(by: start).update(repeating: 112 << 6, count: end - start) }
                let window = max(0, origin + 24), windowEnd = min(size.width, origin + 50)
                if window < windowEnd, row < size.height - height + 140, row % 96 < 57 {
                    dst.advanced(by: window).update(repeating: 592 << 6, count: windowEnd - window)
                }
            }
        }
        for row in 0..<(size.height / 2) {
            let dst = chroma.advanced(by: row * chromaStride)
            let cb = UInt16(635 - row * 50 / (size.height / 2)) << 6
            let cr = UInt16(469 + row * 57 / (size.height / 2)) << 6
            for column in stride(from: 0, to: size.width, by: 2) {
                dst[column] = cb
                dst[column + 1] = cr
            }
        }
        return buffer
    }

    static func subject(_ index: Int, _ size: PixelSize) throws -> CVPixelBuffer {
        let buffer = try PixelBuffers.make(size: size)
        PixelBuffers.draw(into: buffer) { ctx in
            ctx.setFillColor(red: screen.red, green: screen.green, blue: screen.blue, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
            let x = 779 + Double(index) * 0.50
            let lift = 38 * sin(Double(index) * .pi / 75)
            ctx.setFillColor(red: 0.62, green: 0.11, blue: 0.20, alpha: 1)
            ctx.fillEllipse(in: CGRect(x: x - 342, y: 74, width: 680, height: 521))
            ctx.fillEllipse(in: CGRect(x: x + 240, y: 259 + lift, width: 270, height: 100))
            ctx.setFillColor(red: 0.96, green: 0.63, blue: 0.46, alpha: 1)
            ctx.fillEllipse(in: CGRect(x: x - 122, y: 474, width: 253, height: 295))
            ctx.fillEllipse(in: CGRect(x: x + 458, y: 267 + lift, width: 116, height: 94))
            ctx.setFillColor(red: 0.19, green: 0.08, blue: 0.12, alpha: 1)
            ctx.fillEllipse(in: CGRect(x: x - 132, y: 674, width: 266, height: 145))
            ctx.fillEllipse(in: CGRect(x: x - 61, y: 606, width: 19, height: 22))
            ctx.fillEllipse(in: CGRect(x: x + 60, y: 606, width: 19, height: 22))
        }
        return buffer
    }
}
