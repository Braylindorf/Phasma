import AppKit
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import PhasmaCore
import PhasmaTestSupport
@testable import PhasmaRender

@Suite struct RasterCoverageTests {
    typealias F = RenderFixture
    let renderer: Compositor

    init() throws { renderer = try Compositor() }

    @Test func fractionalCoverageResolvesTheFillRuleBeforeAccumulation() async throws {
        let bounds = Rect(x: 0, y: 0, width: 8, height: 8)
        let left = BezierPath.rectangle(Rect(x: 3, y: 2, width: 0.6, height: 1)).contours[0]
        let right = BezierPath.rectangle(Rect(x: 3.4, y: 2, width: 0.6, height: 1)).contours[0]
        let reverse = PathContour(vertices: right.vertices.reversed())
        for (path, rule, expected) in [
            (BezierPath(contours: [left]), FillRule.nonZero, 0.6),
            (BezierPath(contours: [left, right]), .nonZero, 1.0),
            (BezierPath(contours: [left, reverse]), .nonZero, 0.8),
            (BezierPath(contours: [left, right]), .evenOdd, 0.8),
            (BezierPath(contours: [left, PathContour(vertices: left.vertices.reversed())]), .nonZero, 0.0),
        ] {
            let frame = try await raster(path, rule: rule, bounds: bounds)
            #expect(abs(try F.encoded(frame, 3, 2).w - expected) < 2.0 / 255)
            #expect(try F.encoded(frame, 3, 3).w == 0)
        }
    }

    @Test func holesStarsCurvesAndThinStrokesMatchCoreGraphics() async throws {
        let size = PixelSize(width: 14, height: 14)
        let bounds = size.renderRect
        let outer = BezierPath.rectangle(Rect(x: 1.2, y: 1.3, width: 11, height: 10.1))
        let inner = BezierPath.rectangle(Rect(x: 4.5, y: 4.2, width: 4.75, height: 4.6))
        let hole = BezierPath(contours: outer.contours + inner.contours)
        let star = BezierPath(vertices: [0, 2, 4, 1, 3].map { i in
            let a = Double(i) * .pi * 2 / 5 - .pi / 2
            return PathVertex(x: 7 + cos(a) * 6.1, y: 7 + sin(a) * 6.1)
        })
        let stroke = BezierPath(vertices: [.init(x: 1.5, y: 1.5), .init(x: 12.5, y: 11.2),
                                           .init(x: 12.2, y: 11.6), .init(x: 1.2, y: 1.9)])
        let ellipse = BezierPath.ellipse(in: Rect(x: 2.15, y: 1.83, width: 10, height: 8))
        for (path, rule) in [(hole, FillRule.evenOdd), (star, .evenOdd), (star, .nonZero), (stroke, .nonZero), (ellipse, .nonZero)] {
            let image = try await raster(path, rule: rule, bounds: bounds)
            let coverage = try Self.coreGraphicsCoverage(path, rule: rule, size: size)
            for y in 0..<size.height {
                for x in 0..<size.width {
                    let expected = coverage[y * size.width + x]
                    let actual = try F.encoded(image, x, y).w
                    #expect(abs(actual - expected) < 2.0 / 255, "(\(x), \(y))")
                }
            }
        }
    }

    @Test func groupsAreIsolatedAndGradientsUseStopMidpoints() async throws {
        let bounds = Rect(x: 0, y: 0, width: 10, height: 10)
        let rect = BezierPath.rectangle(bounds)
        let ramp = Gradient(stops: [.init(offset: 0, color: .black, midpoint: 0.25), .init(offset: 1, color: .white)])
        let horizontal = DrawFill(path: rect, paint: .linearGradient(ramp, start: .zero, end: Vec2(10, 0)))
        let radial = DrawFill(path: rect, paint: .radialGradient(ramp, center: Vec2(0.5, 0.5), radius: 8))
        for fill in [horizontal, radial] {
            let group = DrawNode.group(opacity: 0.5, blendMode: .normal, children: [
                .fill(DrawFill(path: rect, paint: .solid(F.red))), .fill(fill)
            ])
            let list = DrawList(nodes: [group], bounds: bounds)
            let output = try await renderer.render(F.plan([F.vector(list, seed: fill == horizontal ? 40 : 41)]), sources: SourceFrames())
            let actual = try F.encoded(output, 2, 0)
            #expect(F.close(actual, SIMD4(0.25, 0.25, 0.25, 0.5)))
        }
    }

    @Test func viewerCoordinatesAndSnapshotUseFullCompositionPixels() async throws {
        try await Self.checkViewer()
    }

    @MainActor
    private static func checkViewer() async throws {
        let viewer = ViewerView(frame: CGRect(x: 0, y: 0, width: 160, height: 120))
        viewer.setCompositionSize(PixelSize(width: 32, height: 24))
        let half = try await Compositor().render(F.plan([F.solid(RGBAColor(red: 0.4, green: 0.2, blue: 0.1, alpha: 0.5))], scale: 0.5),
                                                 sources: SourceFrames())
        viewer.display(half)
        viewer.zoom = .scale(10)
        viewer.panOffset = CGPoint(x: 4, y: -2)
        let p = Vec2(13.5, 8.5)
        #expect(viewer.compositionPoint(for: viewer.convert(compositionPoint: p)) == p)
        #expect(viewer.pictureRect.width == 160)
        viewer.zoom = .fit
        viewer.channel = .alpha
        let alpha = try #require(await viewer.snapshotImage())
        let sample = try #require(PixelBuffers.pixel(in: PixelBuffers.make(from: alpha), x: 100, y: 100))
        #expect(abs(Int(sample.r) - Int(sample.g)) <= 1 && abs(Int(sample.g) - Int(sample.b)) <= 1)
        viewer.channel = .rgb
        viewer.exposure = 1
        viewer.regionOfInterest = Rect(x: 4, y: 4, width: 20, height: 16)
        let exposed = try #require(await viewer.snapshotImage())
        #expect(alpha.dataProvider?.data != exposed.dataProvider?.data)
        let inspected = try #require(await ViewerPixel.read(half, uv: SIMD2(0.5, 0.5)))
        #expect(abs(inspected.red - 0.4) < 0.02 && abs(inspected.alpha - 0.5) < 0.01)
    }

    private func raster(_ path: BezierPath, rule: FillRule, bounds: Rect) async throws -> VideoFrame {
        let list = DrawList(nodes: [.fill(DrawFill(path: path, fillRule: rule, paint: .solid(.white)))], bounds: bounds)
        let content = VectorContent(key: .empty, bounds: bounds) { list }
        return try await renderer.render(F.plan([F.layer(.vector(content), bounds: bounds)]), sources: SourceFrames())
    }

    private static func coreGraphicsCoverage(_ path: BezierPath, rule: FillRule, size: PixelSize) throws -> [Double] {
        let factor = 128
        let width = size.width * factor, height = size.height * factor
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.setShouldAntialias(true)
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(factor), y: -CGFloat(factor))
        for contour in path.contours {
            guard let first = contour.vertices.first else { continue }
            context.move(to: CGPoint(x: first.point.x, y: first.point.y))
            for i in 0..<contour.segmentCount {
                let s = contour.segment(i)
                context.addCurve(to: CGPoint(x: s.p3.x, y: s.p3.y), control1: CGPoint(x: s.p1.x, y: s.p1.y),
                                 control2: CGPoint(x: s.p2.x, y: s.p2.y))
            }
            context.closePath()
        }
        context.setFillColor(gray: 1, alpha: 1)
        context.fillPath(using: rule == .nonZero ? .winding : .evenOdd)
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        var result = [Double](repeating: 0, count: size.width * size.height)
        for y in 0..<size.height {
            for x in 0..<size.width {
                var sum = 0
                for sy in 0..<factor {
                    let address = data + (y * factor + sy) * width + x * factor
                    for sx in 0..<factor { sum += Int(address[sx]) }
                }
                result[y * size.width + x] = Double(sum) / Double(255 * factor * factor)
            }
        }
        return result
    }
}
