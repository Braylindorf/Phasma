import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import PhasmaCore
import PhasmaTestSupport
import simd
import Testing
import UniformTypeIdentifiers
@testable import PhasmaRender

enum TextRenderFixture {
    static func pixels(_ frame: VideoFrame) throws -> [SIMD4<Float>] {
        let buffer = frame.pixelBuffer
        try #require(CVPixelBufferGetPixelFormatType(buffer) == PixelFormats.rgba16Float)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        return (0..<frame.size.height).flatMap { y in
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: SIMD4<Float16>.self)
            return (0..<frame.size.width).map { SIMD4<Float>(row[$0]) }
        }
    }

    static func writePNG(_ frame: VideoFrame, _ name: String) throws {
        guard let directory = ProcessInfo.processInfo.environment["PHASMA_PICTURE_DIR"] else { return }
        let url = URL(fileURLWithPath: directory).appendingPathComponent(name + ".png")
        let image = try #require(PixelBuffers.cgImage(from: try ContractSupport.bgra(frame)))
        let output = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, image, nil)
        #expect(CGImageDestinationFinalize(output))
    }

    static func vector(_ nodes: [DrawNode], bounds: Rect, effects: [PlannedEffect] = [],
                       key: ContentKey = .empty) -> PlannedLayer {
        let list = DrawList(nodes: nodes, bounds: bounds)
        return PlannedLayer(layerID: UUID(), samples: [
            LayerSample(content: .vector(VectorContent(key: key, bounds: bounds) { list }),
                        bounds: bounds, effects: effects, contentKey: key),
        ])
    }

    static func fill(_ rect: Rect, _ color: RGBAColor, opacity: Double = 1) -> DrawNode {
        .fill(DrawFill(path: .rectangle(rect), paint: .solid(color), opacity: opacity))
    }
}

@Suite(.serialized)
struct PackedTextBlurTests {
    private let red = RGBAColor(red: 0.95, green: 0.11, blue: 0.21)
    private let blue = RGBAColor(red: 0.13, green: 0.41, blue: 1)
    private let yellow = RGBAColor(red: 0.98, green: 0.81, blue: 0.19)
    // Equivalent discrete stages. Different sampler coordinate precision and half-float storage
    // can round an individual intermediate differently.
    private let tolerance: Float = 1.0 / 1024

    @Test(arguments: [1.0, 0.5, 0.25])
    func packedAndIsolatedAgreeAtEveryScale(scale: Double) async throws {
        let compositor = try Compositor()
        compositor.setLayerCacheBudget(bytes: 0)
        let fill = TextRenderFixture.fill
        let bitmap = try #require(CGContext(data: nil, width: 13, height: 11, bitsPerComponent: 8, bytesPerRow: 0,
                                           space: CGColorSpaceCreateDeviceRGB(),
                                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.setFillColor(red: 0.2, green: 0.8, blue: 0.3, alpha: 0.75)
        bitmap.fill(CGRect(x: 1, y: 1, width: 11, height: 9))
        let image = try #require(bitmap.makeImage())
        let left = Rect(x: -17.75, y: 13.25, width: 69.25, height: 37.5)
        let right = Rect(x: 21.25, y: 17.75, width: 53.5, height: 46.25)
        let line = Rect(x: -5.75, y: 12.5, width: 91, height: 63.75)
        let lineNodes: [DrawNode] = [
            .blurred(radius: Vec2(5.999, 5.999), children: [fill(left, red, 0.9)]),
            fill(Rect(x: 19.25, y: 19.75, width: 22.5, height: 48.5), yellow, 0.57),
            .blurred(radius: Vec2(6.001, 6.001), children: [
                fill(right, blue, 0.95),
                fill(Rect(x: 28, y: 32, width: 29, height: 19), yellow, 0.63),
            ]),
            .blurred(radius: Vec2(9, 0), children: [
                .group(opacity: 0.67, blendMode: .normal, children: [
                    fill(Rect(x: 32, y: 46, width: 65, height: 27), red, 1),
                    .image(DrawImage(image: image, rect: Rect(x: 53.25, y: 35.5, width: 27, height: 19))),
                ]),
            ]),
            .blurred(radius: Vec2(2.125, 12.75), children: [fill(Rect(x: 31, y: 55, width: 21, height: 31), blue, 0.42)]),
        ]
        var nodes: [DrawNode] = [.clipped(rect: line, children: lineNodes)]
        for i in 0..<240 {
            let rect = Rect(x: Double((i % 24) * 46) - 8.5, y: Double(i / 24 * 26 + 96) + 0.25,
                            width: Double(25 + i % 11), height: Double(17 + i % 5))
            let sigma = 7.25 + Double(i % 9) / 4
            nodes.append(.blurred(radius: Vec2(sigma, sigma), children: [fill(rect, i.isMultiple(of: 2) ? red : blue, 0.56)]))
        }
        // Wider than a packed page at full scale. This follows the same isolated route in both renders.
        nodes.append(.blurred(radius: Vec2(0, 2), children: [
            fill(Rect(x: -1, y: 371, width: 1130, height: 5), yellow, 0.82),
        ]))
        let bounds = Rect(x: -55, y: -32, width: 1191, height: 420)
        let plan = PlanBuilder.plan([TextRenderFixture.vector(nodes, bounds: bounds)], scale: scale,
                                    size: PixelSize(width: 1140, height: 400))
        let reference = try await FrameEncoder.$usesPackedBlur.withValue(false) {
            try await compositor.measuredRender(plan, sources: SourceFrames(), options: RenderOptions(highPrecision: true))
        }
        let packed = try await compositor.measuredRender(plan, sources: SourceFrames(), options: RenderOptions(highPrecision: true))
        let a = try TextRenderFixture.pixels(reference.frame), b = try TextRenderFixture.pixels(packed.frame)
        let error = zip(a, b).reduce(Float(0)) { max($0, simd_abs($1.0 - $1.1).max()) }
        #expect(error <= tolerance, "Maximum RGBA error \(error) at scale \(scale)")
        #expect(packed.counts.glyphBlurPasses < reference.counts.glyphBlurPasses / 5)
        #expect(b.contains { $0.w > 0.6 })
        if scale == 1, ProcessInfo.processInfo.environment["PHASMA_PICTURE_DIR"] != nil {
            let picture = try await compositor.render(plan, sources: SourceFrames(), options: RenderOptions(background: .black))
            try TextRenderFixture.writePNG(picture, "s2-packed-blur")
        }
    }

    @Test func aClippedSolidRunUsesCoverageAtlas() async throws {
        let compositor = try Compositor()
        let bounds = Rect(x: 2, y: 2, width: 90, height: 60)
        let clip = Rect(x: 10.25, y: 19.5, width: 74.5, height: 19)
        let children = (0..<6).map { i in
            TextRenderFixture.fill(Rect(x: Double(i * 12 + 10), y: 12, width: 8, height: 38), red)
        }
        let layer = TextRenderFixture.vector([.clipped(rect: clip, children: children)], bounds: bounds)
        let result = try await compositor.measuredRender(PlanBuilder.plan([layer]), sources: SourceFrames())
        #expect(result.atlasMisses == 1)
        #expect(result.atlasHits == 5)
        let frame = try ContractSupport.bgra(result.frame)
        #expect(PixelBuffers.pixel(in: frame, x: 11, y: 11)?.a == 0)
        #expect(PixelBuffers.pixel(in: frame, x: 11, y: 25)?.a == 255)
    }

    @Test(arguments: [1.5, 2.0, 4.0])
    func reducedHaloSurvivesTileAndLayerEdges(scale: Double) async throws {
        let compositor = try Compositor()
        compositor.setLayerCacheBudget(bytes: 0)
        let options = RenderOptions(highPrecision: true)
        let left = Rect(x: 54.25, y: 28.75, width: 16, height: 23)
        let right = Rect(x: 109.25, y: 54.25, width: 15.5, height: 20.5)
        var reachedBeyondNominalLeft = false
        var reachedBeyondNominalRight = false
        for sigma in [3.0, 4.1, 5.25, 6.0, 7.0] {
            let radius = Vec2(sigma, 0)
            let nodes: [DrawNode] = [
                .blurred(radius: radius, children: [TextRenderFixture.fill(left, red)]),
                .blurred(radius: radius, children: [TextRenderFixture.fill(right, blue)])
            ]
            let pad = GaussianSupport.expansion(sigma: sigma)
            let nominal = Rect(x: left.minX - pad, y: left.minY, width: right.maxX - left.minX + 2 * pad,
                               // Normal density rounds up to powers of sqrt(2). This height
                               // pins the first fixture to a real 1.5-texel raster.
                               height: scale == 1.5 ? 16_382 / scale : right.maxY - left.minY)
            #expect(rasterScale(for: nominal, density: scale) == scale)
            let plan = PlanBuilder.plan([TextRenderFixture.vector(nodes, bounds: nominal)], scale: scale,
                                        size: PixelSize(width: 184, height: 106))
            let packed = try await compositor.measuredRender(plan, sources: .init(), options: options)
            let isolated = try await FrameEncoder.$usesPackedBlur.withValue(false) {
                try await compositor.measuredRender(plan, sources: .init(), options: options)
            }
            let a = try TextRenderFixture.pixels(packed.frame), b = try TextRenderFixture.pixels(isolated.frame)
            let error = zip(a, b).reduce(Float(0)) { max($0, simd_abs($1.0 - $1.1).max()) }
            #expect(error <= tolerance, "Maximum RGBA error \(error), sigma \(sigma), scale \(scale)")
            let width = packed.frame.size.width
            let leftRow = Int(40 * scale) * width
            let rightRow = Int(64 * scale) * width
            reachedBeyondNominalLeft = reachedBeyondNominalLeft ||
                (0..<Int(floor(nominal.minX * scale))).contains { a[leftRow + $0].w > 0.000001 }
            reachedBeyondNominalRight = reachedBeyondNominalRight ||
                (Int(ceil(nominal.maxX * scale))..<width).contains { a[rightRow + $0].w > 0.000001 }
            #expect(a[leftRow] == .zero && a[rightRow + width - 1] == .zero)
            if scale == 2, sigma == 5.25, ProcessInfo.processInfo.environment["PHASMA_PICTURE_DIR"] != nil {
                let picture = try await compositor.render(plan, sources: .init(), options: .init(background: .black))
                try TextRenderFixture.writePNG(picture, "s3-reduced-halo-2x")
            }
        }
        #expect(reachedBeyondNominalLeft, "Left halo stopped at the nominal layer edge at scale \(scale)")
        #expect(reachedBeyondNominalRight, "Right halo stopped at the nominal layer edge at scale \(scale)")
    }
}
