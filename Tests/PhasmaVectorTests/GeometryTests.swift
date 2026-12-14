import CoreGraphics
import Foundation
import PhasmaCore
import simd
import Testing
@testable import PhasmaVector

@Suite struct VectorGeometryTests {
    @Test func extremaAndCusps() throws {
        let arc = BezierPath(vertices: [
            PathVertex(.zero, outTangent: Vec2(0, 20)),
            PathVertex(Vec2(20, 0), inTangent: Vec2(0, 20)),
        ], isClosed: false)
        #expect(arc.bounds == Rect(x: 0, y: 0, width: 20, height: 15))
        let nearest = try #require(arc.nearestPoint(to: Vec2(10, 30)))
        #expect(simd_distance(nearest.point, Vec2(10, 15)) < 1e-8)
        #expect(simd_distance(nearest.tangent, Vec2(1, 0)) < 1e-8)
        let cusp = BezierPath(vertices: [
            PathVertex(.zero, outTangent: Vec2(40, 0)),
            PathVertex(.zero, inTangent: Vec2(40, 0)),
        ], isClosed: false)
        #expect(abs(cusp.length - 60) < 1e-8)
        #expect(cusp.bounds.width == 30)
        #expect(cusp.flattened(tolerance: 0.05)[0].contains(Vec2(30, 0)))
        #expect(simd_distance(try #require(cusp.location(at: 45)).point, Vec2(15, 0)) < 1e-5)
    }

    @Test func splitAndInsertPreserveTheCubic() throws {
        let ellipse = BezierPath.ellipse(in: Rect(x: -14, y: 10, width: 90, height: 64))
        let measure = PathMeasure(ellipse)
        let distance = measure.length * 0.17
        let (a, b) = ellipse.split(at: distance)
        #expect(abs(a.length - distance) < 1e-6)
        #expect(abs(a.length + b.length - measure.length) < 1e-6)
        let aEnd = try #require(a.contours[0].vertices.last?.point)
        #expect(aEnd == b.contours[0].vertices[0].point)
        for fraction in [0.125, 0.7, 0.95] {
            let inserted = ellipse.insertingVertex(contour: 0, segment: 3, at: fraction)
            #expect(inserted.vertexCount == ellipse.vertexCount + 1)
            #expect(abs(inserted.length - ellipse.length) < 1e-6)
            let newMeasure = PathMeasure(inserted)
            for index in 0...20 {
                let d = measure.length * Double(index) / 20
                let original = try #require(measure.location(at: d))
                let changed = try #require(newMeasure.location(at: d))
                #expect(simd_distance(original.point, changed.point) < 1e-6)
            }
        }
        #expect(ellipse.reversed().reversed() == ellipse)
        #expect(ellipse.windingNumber(at: ellipse.bounds.center) == 1)
        #expect(ellipse.reversed().windingNumber(at: ellipse.bounds.center) == -1)
    }

    @Test func flatteningReusesStorageAndCommutesWithUniformTransform() throws {
        let ellipse = BezierPath.ellipse(in: Rect(x: -14, y: 10, width: 90, height: 64))
        let matrix = Matrix4.translation(Vec3(5, -9, 0)) * .scale(Vec3(2, 2, 1))
        let expected = ellipse.transformed(by: matrix).flattened(tolerance: 0.2)[0]
        var points = [Vec2(100, 200)]
        var ranges = [0..<1]
        ellipse.flattened(tolerance: 0.1, into: &points, contours: &ranges)
        #expect(points[0] == Vec2(100, 200))
        #expect(ranges.count == 2)
        #expect(ranges[1].count == expected.count)
        for (point, target) in zip(points[ranges[1]], expected) {
            #expect(simd_distance(matrix.apply(point), target) < 1e-10)
        }
        for i in 0...40 {
            let location = try #require(ellipse.location(at: ellipse.length * Double(i) / 40))
            let flattened = BezierPath(vertices: points[ranges[1]].map { PathVertex($0) })
            let nearest = try #require(flattened.nearestPoint(to: location.point))
            #expect(simd_distance(nearest.point, location.point) <= 0.101)
        }
    }

    @Test func trimmedRangesAndClosedSeam() {
        let rectangle = BezierPath.rectangle(Rect(x: 0, y: 0, width: 10, height: 10))
        #expect(rectangle.trimmed(start: 0, end: 1, offset: 0.7) == rectangle)
        let seam = rectangle.trimmed(start: 0, end: 0.5, offset: -0.25)
        #expect(seam.contours.count == 1)
        #expect(seam.contours[0].vertices.first?.point == Vec2(0, 10))
        #expect(seam.contours[0].vertices.last?.point == Vec2(10, 0))
        #expect(seam.length == 20)
        let paths = [rectangle, rectangle.translated(by: Vec2(20, 30))]
        #expect(BezierPath.trimmed(paths, start: 0, end: 0.5, individually: false).map(\.length) == [20, 20])
        #expect(BezierPath.trimmed(paths, start: 0, end: 0.5, individually: true).map(\.length) == [40, 0])
        #expect(BezierPath.empty.trimmed(start: 0.2, end: 0.3).isEmpty)
    }

    @Test func modifiersAndBooleanAreas() throws {
        let a = BezierPath.rectangle(Rect(x: 10, y: 10, width: 20, height: 20))
        let b = a.translated(by: Vec2(10, 0))
        let operations: [(PathBooleanOperation, Double)] = [
            (.union, 600), (.subtract, 200), (.intersect, 200), (.excludeIntersections, 400),
        ]
        for (operation, expected) in operations {
            let output = BezierPath.combining([a, b], operation: operation)
            let pixels = try coverage(output.cgPath)
            let area = pixels.reduce(0) { $0 + Double($1) } / 255
            #expect(abs(area - expected) < 0.01)
        }
        let outward = a.offset(by: 4)
        #expect(outward.bounds == Rect(x: 6, y: 6, width: 28, height: 28))
        #expect(a.offset(by: -10).isEmpty)
        let rounded = a.roundingCorners(radius: 4)
        #expect(rounded.bounds == a.bounds)
        #expect(!rounded.contains(Vec2(10.1, 10.1)))
        #expect(rounded.contains(Vec2(13, 13)))
        #expect(a.puckered(amount: 0.5).contours[0].vertices.first?.point == Vec2(15, 15))
        #expect(a.zigzagged(size: 2, ridges: 3, smooth: true).vertexCount == 16)
        let twisted = a.twisted(angle: 90, center: a.bounds.center)
        #expect(twisted.contours[0].vertices.count > a.vertexCount)
        #expect(twisted.contains(a.bounds.center))
        func wiggle(_ time: Double, seed: UInt64) -> BezierPath {
            a.wiggled(size: 4, detail: 10, smooth: true, time: MediaTime(seconds: time),
                      wigglesPerSecond: 2, correlation: 0.7, seed: seed)
        }
        #expect(wiggle(1, seed: 42) == wiggle(1, seed: 42))
        #expect(wiggle(1, seed: 42) != wiggle(1.1, seed: 42))
        #expect(wiggle(1, seed: 42) != wiggle(1, seed: 43))
    }

    @Test func strokesMatchCoreGraphicsCoverage() throws {
        let a = BezierPath(vertices: [PathVertex(x: 20, y: 35), PathVertex(x: 51, y: 35),
                                      PathVertex(x: 61, y: 51), PathVertex(x: 82, y: 40)], isClosed: false)
        let curve = strokeTestCurve
        let ellipse = BezierPath.ellipse(in: Rect(x: 20, y: 20, width: 45, height: 37))
        let cases: [(BezierPath, LineCap, LineJoin, [Double], Double, Double)] = [
            (a, .butt, .miter, [], 0, 4), (a, .round, .bevel, [], 0, 4),
            (a, .square, .round, [], 0, 4), (a, .round, .miter, [8, 4], 2, 4),
            (curve, .butt, .round, [], 0, 4), (ellipse, .butt, .round, [], 0, 4),
            (curve, .round, .round, [8, 4], 2, 4), (a, .butt, .miter, [], 0, 1),
        ]
        for (path, cap, join, dashes, phase, limit) in cases {
            let expectedSource = dashes.isEmpty ? path.cgPath : path.cgPath.copy(dashingWithPhase: phase, lengths: dashes.map { CGFloat($0) })
            let caps: [LineCap: CGLineCap] = [.butt: .butt, .round: .round, .square: .square]
            let joins: [LineJoin: CGLineJoin] = [.miter: .miter, .round: .round, .bevel: .bevel]
            let reference = expectedSource.copy(strokingWithWidth: 6, lineCap: caps[cap] ?? .butt,
                                                lineJoin: joins[join] ?? .bevel, miterLimit: limit)
            let outline = path.stroked(width: 6, cap: cap, join: join, miterLimit: limit, dashes: dashes, dashOffset: phase)
            let actual = try coverage(outline.cgPath)
            let expected = try coverage(reference)
            let differences = zip(actual, expected)
            let total = differences.reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) / 255 }
            let edges = differences.filter { ($0.0 > 0 && $0.0 < 255) || ($0.1 > 0 && $0.1 < 255) }.count
            #expect(total / Double(max(1, edges)) <= 0.05, "(cap) (join) (dashes) (limit), total (total), edges (edges)")
        }
    }

    @Test func cubicStrokeFollowsItsAnalyticNormalOffsets() throws {
        let outline = strokeTestCurve.stroked(width: 6)
        let length = PathMeasure(strokeTestCurve)
        for i in 1..<50 {
            let location = try #require(length.location(at: length.length * Double(i) / 50))
            let normal = Vec2(-location.tangent.y, location.tangent.x)
            for sign in [-1.0, 1.0] {
                let target = location.point + normal * (3 * sign)
                let actual = try #require(outline.nearestPoint(to: target))
                #expect(simd_distance(actual.point, target) < 0.003)
            }
        }
    }

    @Test func degenerateCapsAndDenseDashes() {
        let point = BezierPath(vertices: [PathVertex(x: 20, y: 20), PathVertex(x: 20, y: 20)], isClosed: false)
        #expect(point.stroked(width: 8).isEmpty)
        #expect(point.stroked(width: 8, cap: .round).bounds == Rect(x: 16, y: 16, width: 8, height: 8))
        let line = BezierPath(vertices: [PathVertex(x: 5, y: 20), PathVertex(x: 45, y: 20)], isClosed: false)
        let dots = line.stroked(width: 4, cap: .round, dashes: [0, 10])
        #expect(dots.contains(Vec2(5, 20)))
        #expect(dots.contains(Vec2(15, 20)))
        #expect(!dots.contains(Vec2(10, 20)))
        #expect(line.stroked(width: 4, dashes: [0, 10]).isEmpty)
        #expect(line.stroked(width: 4, dashes: [1e-9, 1e-9]) == line.stroked(width: 4))
        let rectangle = BezierPath.rectangle(Rect(x: 5, y: 10, width: 40, height: 20))
        #expect(rectangle.stroked(width: 24).contains(rectangle.bounds.center))
    }

    @Test func trimLinesAgreeWithReferenceAtFourTimesResolution() throws {
        let source = BezierPath(vertices: [PathVertex(x: 12, y: 25), PathVertex(x: 36, y: 25),
                                          PathVertex(x: 36, y: 49)], isClosed: false)
        let trimmed = source.trimmed(start: 0.25, end: 0.75)
        let reference = CGMutablePath()
        reference.move(to: CGPoint(x: 24, y: 25))
        reference.addLine(to: CGPoint(x: 36, y: 25))
        reference.addLine(to: CGPoint(x: 36, y: 37))
        let expected = reference.copy(strokingWithWidth: 4, lineCap: .butt, lineJoin: .miter, miterLimit: 4)
        #expect(try coverage(trimmed.stroked(width: 4).cgPath) == coverage(expected))
    }
}

private let strokeTestCurve = BezierPath(vertices: [
    PathVertex(Vec2(20, 25), outTangent: Vec2(15, 25)),
    PathVertex(Vec2(75, 55), inTangent: Vec2(-8, -30)),
], isClosed: false)

private func coverage(_ path: CGPath) throws -> [UInt8] {
    let size = 100, supersampling = 4
    let width = size * supersampling
    let context = try #require(CGContext(data: nil, width: width, height: width, bitsPerComponent: 8,
                                        bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                        bitmapInfo: CGImageAlphaInfo.none.rawValue))
    context.scaleBy(x: Double(supersampling), y: Double(supersampling))
    context.setFillColor(gray: 1, alpha: 1)
    context.addPath(path)
    context.fillPath()
    let buffer = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    var result: [UInt8] = []
    result.reserveCapacity(size * size)
    for y in 0..<size {
        for x in 0..<size {
            var sum = 0
            for sy in 0..<supersampling {
                for sx in 0..<supersampling { sum += Int(buffer[(y * supersampling + sy) * width + x * supersampling + sx]) }
            }
            result.append(UInt8((sum + 8) / 16))
        }
    }
    return result
}
