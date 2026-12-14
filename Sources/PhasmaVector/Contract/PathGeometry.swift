// OWNER: lead (contract). The public signatures and their documented meaning are fixed. The bodies are
// implemented by the Vector geometry kernel. The Core Graphics bridge preserves y-down coordinates.
import CoreGraphics
import Foundation
import PhasmaCore
import simd

extension BezierPath {
    /// The same path in Core Graphics' terms (y still down: no flip is applied).
    public var cgPath: CGPath {
        let result = CGMutablePath()
        for contour in contours {
            guard let first = contour.vertices.first else { continue }
            result.move(to: CGPoint(x: first.point.x, y: first.point.y))
            for index in 0..<contour.segmentCount {
                let s = contour.segment(index)
                if s.p1 == s.p0 && s.p2 == s.p3 {
                    result.addLine(to: CGPoint(x: s.p3.x, y: s.p3.y))
                } else {
                    result.addCurve(to: CGPoint(x: s.p3.x, y: s.p3.y), control1: CGPoint(x: s.p1.x, y: s.p1.y),
                                    control2: CGPoint(x: s.p2.x, y: s.p2.y))
                }
            }
            if contour.isClosed { result.closeSubpath() }
        }
        return result
    }

    /// A path from Core Graphics' (glyph outlines, stroked outlines). Quadratic curves become cubics.
    public init(cgPath: CGPath) {
        var contours: [PathContour] = []
        var current: [PathVertex] = []
        var start = Vec2.zero
        func finish(closed: Bool) {
            guard !current.isEmpty else { return }
            var vertices = current
            // A closed subpath whose last point repeats its first: fold the two into one vertex.
            if closed, vertices.count > 1, let last = vertices.last, last.point == vertices[0].point {
                vertices[0].inTangent = last.inTangent
                vertices.removeLast()
            }
            contours.append(PathContour(vertices: vertices, isClosed: closed))
            current = []
        }
        cgPath.applyWithBlock { element in
            let p = element.pointee.points
            switch element.pointee.type {
            case .moveToPoint:
                finish(closed: false)
                start = Vec2(p[0].x, p[0].y)
                current = [PathVertex(start)]
            case .addLineToPoint:
                current.append(PathVertex(Vec2(p[0].x, p[0].y)))
            case .addQuadCurveToPoint:
                guard let previous = current.last else { break }
                let control = Vec2(p[0].x, p[0].y), end = Vec2(p[1].x, p[1].y)
                current[current.count - 1].outTangent = (control - previous.point) * (2.0 / 3.0)
                current.append(PathVertex(end, inTangent: (control - end) * (2.0 / 3.0)))
            case .addCurveToPoint:
                guard let previous = current.last else { break }
                let end = Vec2(p[2].x, p[2].y)
                current[current.count - 1].outTangent = Vec2(p[0].x, p[0].y) - previous.point
                current.append(PathVertex(end, inTangent: Vec2(p[1].x, p[1].y) - end))
            case .closeSubpath:
                finish(closed: true)
                current = [PathVertex(start)]
            @unknown default:
                break
            }
        }
        if current.count > 1 { finish(closed: false) }
        self.init(contours: contours)
    }

    /// The exact rectangle holding the path's curves (not its control handles). `.zero` when empty.
    public var bounds: Rect {
        curveBounds
    }

    /// The path carried through `matrix` (points and tangents). A matrix with perspective moves the
    /// control points only: flatten first when that matters.
    public func transformed(by matrix: Matrix4) -> BezierPath {
        if matrix == .identity { return self }
        if matrix.isAffine2D {
            let m = matrix.affine2D
            return mappedVertices { vertex in
                let point = vertex.point
                let incoming = vertex.inTangent
                let outgoing = vertex.outTangent
                return PathVertex(
                    Vec2(m.a * point.x + m.c * point.y + m.tx, m.b * point.x + m.d * point.y + m.ty),
                    inTangent: Vec2(m.a * incoming.x + m.c * incoming.y, m.b * incoming.x + m.d * incoming.y),
                    outTangent: Vec2(m.a * outgoing.x + m.c * outgoing.y, m.b * outgoing.x + m.d * outgoing.y)
                )
            }
        }
        var result = self
        for c in result.contours.indices {
            for v in result.contours[c].vertices.indices {
                let vertex = result.contours[c].vertices[v]
                let point = matrix.apply(vertex.point)
                result.contours[c].vertices[v] = PathVertex(point, inTangent: matrix.apply(vertex.point + vertex.inTangent) - point,
                                                            outTangent: matrix.apply(vertex.point + vertex.outTangent) - point)
            }
        }
        return result
    }

    /// True when `point` is inside the filled path.
    public func contains(_ point: Vec2, fillRule: FillRule = .nonZero) -> Bool {
        let winding = windingNumber(at: point)
        return fillRule == .evenOdd ? winding % 2 != 0 : winding != 0
    }

    /// The outline of the path stroked with `width`: a closed path that, filled non-zero, is the
    /// stroke. `dashes` alternates on and off lengths along the path (empty = solid), starting
    /// `dashOffset` into the pattern.
    public func stroked(width: Double, cap: LineCap = .butt, join: LineJoin = .miter, miterLimit: Double = 4,
                        dashes: [Double] = [], dashOffset: Double = 0) -> BezierPath {
        strokeOutline(width: width, cap: cap, join: join, miterLimit: miterLimit, dashes: dashes, dashOffset: dashOffset)
    }

    /// Each contour as a polyline whose distance from the true curve is at most `tolerance` pixels.
    /// A closed contour's polyline does not repeat its first point.
    public func flattened(tolerance: Double = 0.25) -> [[Vec2]] {
        var points: [Vec2] = []
        var ranges: [Range<Int>] = []
        flattened(tolerance: tolerance, into: &points, contours: &ranges)
        return ranges.map { Array(points[$0]) }
    }

    /// The total length of the path's curves in pixels.
    public var length: Double {
        contours.reduce(0) { $0 + $1.arcLength }
    }
}

extension Matrix4 {
    /// The 2D part as a Core Graphics transform.
    public var cgAffine: CGAffineTransform {
        let m = affine2D
        return CGAffineTransform(a: m.a, b: m.b, c: m.c, d: m.d, tx: m.tx, ty: m.ty)
    }
}
