import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Metal
import Testing
import UniformTypeIdentifiers
import PhasmaCore
import PhasmaTestSupport
@testable import PhasmaRender

@Suite(.serialized) struct RenderBenchmark {
    typealias F = RenderFixture

    @Test(.enabled(if: ProcessInfo.processInfo.environment["PHASMA_RENDER_BENCH"] != nil))
    func referencePlans() async throws {
        let frameCount = 300
        let compositor = try Compositor()
        let device = try RenderDevice.shared()
        let warmupStart = DispatchTime.now().uptimeNanoseconds
        try await compositor.warmUp()
        let warmup = Double(DispatchTime.now().uptimeNanoseconds - warmupStart) / 1e6
        print("W4: \(device.device.name), \(ProcessInfo.processInfo.physicalMemory >> 30) GiB, pipeline warm-up \(warmup.formatted(.number.precision(.fractionLength(2)))) ms")

        let fixture = try await Fixture(compositor: compositor)
        print("W4: M1 adjustment = \(fixture.blur.typeID); M2 effects = \(fixture.foregroundEffects.map(\.typeID).joined(separator: ", "))")
        try await measure("M1 cold", compositor, count: frameCount, sources: fixture.typographySources, cache: false) {
            fixture.typography(frame: $0)
        }
        try await measure("M1 cold including atlas", compositor, count: frameCount, sources: fixture.typographySources,
                          cache: false, coldAtlas: true) { fixture.typography(frame: $0) }
        try await measure("M1 changing shapes", compositor, count: frameCount, sources: fixture.typographySources) {
            fixture.typography(frame: $0)
        }
        try await measure("M1 repeat", compositor, count: frameCount, sources: fixture.typographySources) { _ in
            fixture.typography(frame: 0)
        }
        try await measure("M1 moving title", compositor, count: frameCount, sources: fixture.typographySources) {
            fixture.typography(frame: 0, moveTitle: $0)
        }
        for scale in [0.5, 1] {
            try await measure("M2 \(scale) cold", compositor, count: frameCount, sources: fixture.plateSources, cache: false) {
                fixture.plate(frame: $0, scale: scale)
            }
            try await measure("M2 \(scale) changing mask", compositor, count: frameCount, sources: fixture.plateSources) {
                fixture.plate(frame: $0, scale: scale)
            }
            try await measure("M2 \(scale) repeat", compositor, count: frameCount, sources: fixture.plateSources) { _ in
                fixture.plate(frame: 0, scale: scale)
            }
        }
        try await measure("M1 raster 24 shapes plus 4 titles, warm atlas", compositor, count: frameCount,
                          sources: SourceFrames(), cache: false) { fixture.rasters(frame: $0) }
        try await measure("M1 raster 24 shapes plus 4 titles, cold atlas", compositor, count: 30,
                          sources: SourceFrames(), cache: false, coldAtlas: true) { fixture.rasters(frame: $0) }
        try await measure("M1 linear cold", compositor, count: frameCount, sources: fixture.typographySources, cache: false) {
            var plan = fixture.typography(frame: $0)
            plan.blendDomain = .linear
            return plan
        }
        try await measure("M1 camera, twelve cards", compositor, count: frameCount, sources: fixture.typographySources) {
            fixture.typography3D(frame: $0)
        }
        if let directory = ProcessInfo.processInfo.environment["PHASMA_RENDER_SNAPSHOTS"] {
            let m1 = try await compositor.render(fixture.typography(frame: 20), sources: fixture.typographySources)
            let m2 = try await compositor.render(fixture.plate(frame: 20, scale: 0.5), sources: fixture.plateSources)
            try Self.save(m1, directory: directory, name: "motion-typography")
            try Self.save(m2, directory: directory, name: "uhd-plate")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["PHASMA_BLEND_BENCH"] == "1"))
    func blendedMedia() async throws {
        let compositor = try Compositor()
        let device = try RenderDevice.shared()
        try await compositor.warmUp()
        print("B3 media blend: \(device.device.name)")
        let pair = FrameBlendFixture()
        for (size, tenBit) in [(PixelSize.hd1080, false), (.uhd4K, true)] {
            let a = try await compositor.renderYUV(F.plan([F.solid(F.red, size: size)], size: size),
                                                   sources: SourceFrames(), tenBit: tenBit)
            let b = try await compositor.renderYUV(F.plan([F.solid(F.blue, size: size)], size: size),
                                                   sources: SourceFrames(), tenBit: tenBit)
            let sources = pair.sources(a, b)
            let plain = F.plan([F.layer(.media(pair.first, size: size), bounds: size.renderRect)], size: size)
            let blend = F.plan([pair.layer(size: size)], size: size)
            for cache in [false, true] {
                let label = "\(size.width)×\(size.height) \(tenBit ? 10 : 8)-bit \(cache ? "cached" : "cold")"
                try await measure("\(label) plain", compositor, count: 120, sources: sources, cache: cache) { _ in plain }
                try await measure("\(label) blend", compositor, count: 120, sources: sources, cache: cache) { _ in blend }
            }
        }
    }

    private func measure(_ name: String, _ renderer: Compositor, count: Int, sources: SourceFrames,
                         cache: Bool = true, coldAtlas: Bool = false, plan: (Int) -> FramePlan) async throws {
        renderer.purgeCaches()
        renderer.setLayerCacheBudget(bytes: cache ? nil : 0)
        // Prime pipeline, pool and (when enabled) the exact first picture before sampling.
        _ = try await renderer.measuredRender(plan(0), sources: sources)
        let device = try RenderDevice.shared()
        let before = device.textures.allocations
        let atlasBefore = renderer.coverageAtlasPageAllocations
        var cpu: [Double] = [], gpu: [Double] = []
        var vectors = 0, effects = 0, media = 0, adjustments = 0, hits = 0, atlasHits = 0, atlasMisses = 0
        var flatten: [Double] = [], sweep: [Double] = [], upload: [Double] = [], rasterEncode: [Double] = []
        for i in 0..<count {
            if coldAtlas { renderer.purgeCoverageAtlas() }
            let result = try await renderer.measuredRender(plan(i), sources: sources)
            cpu.append(result.encodeMilliseconds)
            gpu.append(result.gpuMilliseconds)
            vectors += result.counts.vectors
            effects += result.counts.effects
            media += result.counts.media
            adjustments += result.counts.adjustments
            hits += result.counts.cacheHits
            flatten.append(Double(result.raster.flatten) / 1e6)
            sweep.append(Double(result.raster.sweep) / 1e6)
            upload.append(Double(result.raster.upload) / 1e6)
            rasterEncode.append(Double(result.raster.encode - min(result.raster.upload, result.raster.encode)) / 1e6)
            atlasHits += result.atlasHits
            atlasMisses += result.atlasMisses
        }
        let after = device.textures.allocations
        func stats(_ values: [Double]) -> String {
            let values = values.sorted()
            let p95 = Int(ceil(Double(values.count) * 0.95)) - 1
            return "(p50 \(String(format: "%.3f", values[values.count / 2])), p95 \(String(format: "%.3f", values[p95])))"
        }
        print("W4: \(name), \(count) frames, CPU encode \(stats(cpu)) ms, GPU \(stats(gpu)) ms, pool textures allocated \(after - before), atlas pages allocated \(renderer.coverageAtlasPageAllocations - atlasBefore), vectors \(vectors), sources \(media), effects \(effects), adjustments \(adjustments), cache hits \(hits)")
        print("W4: raster CPU ms, flatten \(stats(flatten)), sweep \(stats(sweep)), upload \(stats(upload)), encode \(stats(rasterEncode)); atlas hits \(atlasHits), misses \(atlasMisses)")
        #expect(gpu.allSatisfy { $0 > 0 })
    }

    private static func save(_ frame: VideoFrame, directory: String, name: String) throws {
        let target = URL(fileURLWithPath: directory, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let url = target.appendingPathComponent(name).appendingPathExtension("png")
        let cg = try #require(PixelBuffers.cgImage(from: frame.pixelBuffer))
        let space = try #require(CGColorSpace(name: CGColorSpace.itur_709))
        let image = try #require(cg.copy(colorSpace: space))
        let output = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, image, nil)
        #expect(CGImageDestinationFinalize(output))
        print("W4 snapshot: \(url.path)")
    }

    private struct Fixture {
        let still = MediaFrameRequest(assetID: UUID(), time: .zero)
        let uhd = MediaFrameRequest(assetID: UUID(), time: .zero)
        let foreground = MediaFrameRequest(assetID: UUID(), time: .zero)
        let typographySources: SourceFrames
        let plateSources: SourceFrames
        let titles: [DrawList]
        let nested: FramePlan
        let blur: PlannedEffect
        let foregroundEffects: [PlannedEffect]

        init(compositor: Compositor) async throws {
            let stillSize = PixelSize.hd1080
            typographySources = SourceFrames([still: VideoFrame(pixelBuffer: try TestMedia.makeFrame(index: 47, size: stillSize), time: .zero)])
            let uhdSize = PixelSize.uhd4K
            let uhdSource = VideoFrame(pixelBuffer: try TestMedia.makeFrame(index: 31, size: uhdSize), time: .zero)
            let request = MediaFrameRequest(assetID: UUID(), time: .zero)
            let color = F.layer(.media(request, size: uhdSize), bounds: uhdSize.renderRect)
            let planar = try await compositor.renderYUV(F.plan([color], size: uhdSize), sources: SourceFrames([request: uhdSource]), tenBit: true)
            let fg = VideoFrame(pixelBuffer: try TestMedia.makeFrame(index: 63, size: stillSize), time: .zero)
            plateSources = SourceFrames([uhd: planar, foreground: fg])
            let labels = ["MOTION TYPOGRAPHY", "PHASMA", "FIELD NOTES", "TANGENT", "KEYFRAME", "LUMINANCE",
                          "OFFSET", "GRAPH", "SHUTTER", "CONTOUR", "PERSPECTIVE", "COMPOSITION"]
            titles = labels.enumerated().map { Self.title($0.element, size: $0.offset == 0 ? 78 : 45) }
            let innerSize = PixelSize(width: 286, height: 190)
            let inner = (0..<6).map { i in
                Self.shape(i, x: 8 + Double(i % 3) * 86, y: 10 + Double(i / 3) * 76, frame: 0, seed: UInt64(700 + i))
            }
            nested = F.plan(inner, size: innerSize)
            blur = Self.effect(named: ["Gaussian Blur"], params: ["radius": .number(8)]) ?? F.invert(blend: 72)
            let keyer = Self.effect(named: ["Keylight", "Keylight (1.2)", "Linear Color Key"], params: ["screenColor": .color(F.green)])
            let spill = Self.effect(named: ["Spill Suppressor"], params: [:])
            let grade = Self.effect(named: ["Brightness & Contrast", "Brightness and Contrast"], params: ["brightness": .number(15)])
            let shadow = Self.effect(named: ["Drop Shadow"], params: ["softness": .number(8), "distance": .number(12)])
            let available = [keyer, spill, grade, shadow].compactMap { $0 }
            foregroundEffects = available.isEmpty ? [F.invert(blend: 80)] : available
        }

        func typography(frame: Int, moveTitle: Int = 0) -> FramePlan {
            let size = PixelSize.hd1080
            var adjustment = F.solid(size: size, effects: [blur])
            adjustment.isAdjustment = true
            var layers = [F.layer(.media(still, size: size), bounds: size.renderRect), adjustment]
            for i in 0..<8 {
                let width = 88 + i * 10, height = 30 + i * 8
                layers.append(F.solid(RGBAColor(red: 0.15, green: 0.24, blue: 0.4), size: .init(width: width, height: height),
                                      x: 50 + Double(i) * 213, y: 900 + Double((frame + i) % 30), opacity: 0.7))
            }
            for y in [590.0, 800.0] {
                layers.append(F.layer(.composition(nested), bounds: nested.size.renderRect, x: 1525, y: y))
            }
            let matte = layers.count + 24
            for i in 0..<24 {
                var layer = Self.shape(i, x: 90 + Double(i % 8) * 203, y: i < 4 ? 160 : 365 + Double(i / 8) * 180,
                                       frame: frame, seed: UInt64(1000 + frame * 24 + i))
                if i < 4 { layer.matte = PlannedMatte(providerIndex: matte) }
                layers.append(layer)
            }
            for i in titles.indices {
                let x = i == 0 ? 84 : 95 + Double((i - 1) % 4) * 433
                let y = i == 0 ? 164 : 308 + Double((i - 1) / 4) * 213
                let move = i == 1 ? Double(moveTitle % 160) / 2 : 0
                layers.append(F.vector(titles[i], seed: UInt64(20000 + i), x: x + move + (i < 4 ? Double(frame % 15) : 0), y: y))
            }
            return F.plan(layers, size: size)
        }

        func typography3D(frame: Int) -> FramePlan {
            var plan = typography(frame: frame)
            let pan = 28 * sin(Double(frame) * 0.04)
            plan.camera = PlannedCamera(viewProjection: Matrix4(
                SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0.96, 0.54, 1, 0.001),
                SIMD4(-pan, 0, 0, 1)
            ), position: Vec3(960 + pan, 540, -1000))
            for i in 4..<16 {
                plan.layers[i].is3D = true
                let original = plan.layers[i].samples[0].transform
                let depth = Double(i - 4) * 12
                plan.layers[i].samples[0].transform = original * .translation(Vec3(0, 0, depth))
                    * .rotationY(degrees: Double(i - 10) * 2)
            }
            return plan
        }

        func plate(frame: Int, scale: Double) -> FramePlan {
            let size = PixelSize.uhd4K, fgSize = PixelSize.hd1080
            let rect = fgSize.renderRect
            let mask = BezierPath(vertices: (0..<12).map { i in
                let angle = 2 * Double.pi * Double(i) / 12
                let wobble = 0.89 + 0.07 * sin(Double(frame + i) / 11)
                return PathVertex(x: 960 + 895 * cos(angle) * wobble, y: 540 + 492 * sin(angle) * wobble)
            })
            var fg = F.layer(.media(foreground, size: fgSize), bounds: rect, x: 920, y: 540,
                             masks: [PlannedMask(path: mask)], effects: foregroundEffects)
            fg.matte = PlannedMatte(providerIndex: 2, isInverted: true)
            var title = F.vector(titles[0], seed: 20000, x: 1520, y: 1040)
            title.drawsInStack = false
            return F.plan([F.layer(.media(uhd, size: size), bounds: size.renderRect), fg, title], size: size, scale: scale)
        }

        func rasters(frame: Int) -> FramePlan {
            let shapes = (0..<24).map { i in
                Self.shape(i, x: 90 + Double(i % 8) * 203, y: 90 + Double(i / 8) * 232,
                           frame: frame, seed: UInt64(1000 + frame * 24 + i))
            }
            let text = (0..<4).map { i in F.vector(titles[i], seed: UInt64(20000 + i), x: 180, y: 760 + Double(i) * 77) }
            return F.plan(shapes + text, size: .hd1080)
        }

        private static func shape(_ i: Int, x: Double, y: Double, frame: Int, seed: UInt64) -> PlannedLayer {
            let rect = Rect(x: 0, y: 0, width: 52 + Double(i % 6) * 16, height: 30 + Double(i % 7) * 10)
            let drift = 0.12 * sin(Double(frame) / 32)
            let color = RGBAColor(red: 0.18 + Double(i % 5) * 0.16, green: 0.58 + drift, blue: 0.76)
            let path = i.isMultiple(of: 2) ? BezierPath.ellipse(in: rect) : BezierPath.rectangle(rect)
            let bounds = rect
            let content = VectorContent(key: ContentKey(high: 0xab, low: seed), bounds: bounds) {
                DrawList(nodes: [.fill(DrawFill(path: path, paint: .solid(color)))], bounds: bounds)
            }
            return F.layer(.vector(content), bounds: bounds, x: x + Double(frame % 16), y: y)
        }

        private static func effect(named names: [String], params: [String: PropertyValue]) -> PlannedEffect? {
            guard let descriptor = LayerEffects.descriptors.first(where: { names.contains($0.name) }) else { return nil }
            return PlannedEffect(instanceID: UUID(), typeID: descriptor.id, params: params)
        }

        private static func title(_ text: String, size: Double) -> DrawList {
            let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, size, nil)
            let utf16 = Array(text.utf16)
            var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
            _ = CTFontGetGlyphsForCharacters(font, utf16, &glyphs, glyphs.count)
            var advances = [CGSize](repeating: .zero, count: glyphs.count)
            CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advances, glyphs.count)
            var x = 0.0
            var nodes: [DrawNode] = []
            var bounds = Rect.zero
            for (glyph, advance) in zip(glyphs, advances) {
                var matrix = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: x, ty: size)
                if let path = CTFontCreatePathForGlyph(font, glyph, &matrix) {
                    let outline = BezierPath(contours: Self.outline(path))
                    if !outline.isEmpty {
                        bounds = bounds.union(outline.controlBounds)
                        nodes.append(.fill(DrawFill(path: outline, paint: .solid(.white))))
                    }
                }
                x += advance.width
            }
            return DrawList(nodes: nodes, bounds: bounds)
        }

        private static func outline(_ path: CGPath) -> [PathContour] {
            var contours: [PathContour] = []
            var vertices: [PathVertex] = []
            func point(_ p: CGPoint) -> Vec2 { Vec2(p.x, p.y) }
            func cubic(_ a: Vec2, _ b: Vec2, _ end: Vec2) {
                guard !vertices.isEmpty else { return }
                vertices[vertices.count - 1].outTangent = a - vertices[vertices.count - 1].point
                vertices.append(PathVertex(end, inTangent: b - end))
            }
            path.applyWithBlock { element in
                let e = element.pointee
                switch e.type {
                case .moveToPoint:
                    if !vertices.isEmpty { contours.append(PathContour(vertices: vertices)) }
                    vertices = [PathVertex(point(e.points[0]))]
                case .addLineToPoint: vertices.append(PathVertex(point(e.points[0])))
                case .addQuadCurveToPoint:
                    if let start = vertices.last?.point {
                        let q = point(e.points[0]), end = point(e.points[1])
                        cubic(start + (q - start) * (2.0 / 3), end + (q - end) * (2.0 / 3), end)
                    }
                case .addCurveToPoint: cubic(point(e.points[0]), point(e.points[1]), point(e.points[2]))
                case .closeSubpath:
                    contours.append(PathContour(vertices: vertices))
                    vertices.removeAll(keepingCapacity: true)
                @unknown default: break
                }
            }
            if !vertices.isEmpty { contours.append(PathContour(vertices: vertices)) }
            return contours
        }
    }
}
