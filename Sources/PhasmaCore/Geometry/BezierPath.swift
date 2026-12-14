// OWNER: lead (contract). The types are fixed; PhasmaVector owns the algorithms that work on them
// (flattening, length, trimming, offsetting, stroking, booleans).
import Foundation

/// One vertex of a path, as After Effects has it: a point with a tangent arriving and a tangent leaving,
/// both **relative to the point**. Zero tangents make a corner.
public struct PathVertex: Hashable, Codable, Sendable {
    public var point: Vec2
    /// The control handle of the curve arriving at this vertex, relative to `point`.
    public var inTangent: Vec2
    /// The control handle of the curve leaving this vertex, relative to `point`.
    public var outTangent: Vec2

    public init(_ point: Vec2, inTangent: Vec2 = .zero, outTangent: Vec2 = .zero) {
        self.point = point
        self.inTangent = inTangent
        self.outTangent = outTangent
    }

    public init(x: Double, y: Double) { self.init(Vec2(x, y)) }
}

/// One continuous run of cubic Bézier segments. Between vertex *i* and *i+1* the curve's control points
/// are `v[i].point`, `v[i].point + v[i].outTangent`, `v[i+1].point + v[i+1].inTangent`, `v[i+1].point`.
/// A closed contour has one more segment from the last vertex back to the first.
public struct PathContour: Hashable, Codable, Sendable {
    public var vertices: [PathVertex]
    public var isClosed: Bool

    public init(vertices: [PathVertex] = [], isClosed: Bool = true) {
        self.vertices = vertices
        self.isClosed = isClosed
    }

    /// How many Bézier segments the contour has.
    public var segmentCount: Int {
        guard vertices.count > 1 else { return 0 }
        return isClosed ? vertices.count : vertices.count - 1
    }

    /// The four control points of segment `index` (0 ..< `segmentCount`).
    public func segment(_ index: Int) -> (p0: Vec2, p1: Vec2, p2: Vec2, p3: Vec2) {
        let a = vertices[index]
        let b = vertices[(index + 1) % vertices.count]
        return (a.point, a.point + a.outTangent, b.point + b.inTangent, b.point)
    }
}

/// A path: one or more contours, in the pixel space of whatever owns it (a layer for masks, a shape
/// group for shape paths). Mask paths and shape "Path" properties have one contour; text outlines and
/// merged shapes have many.
///
/// Two paths can be interpolated (a keyframed morph) when they have the same contours with the same
/// vertex counts and closedness: `canInterpolate(with:)`.
public struct BezierPath: Hashable, Codable, Sendable {
    public var contours: [PathContour]

    public init(contours: [PathContour] = []) { self.contours = contours }

    public init(vertices: [PathVertex], isClosed: Bool = true) {
        contours = [PathContour(vertices: vertices, isClosed: isClosed)]
    }

    public static let empty = BezierPath()

    public var isEmpty: Bool { contours.allSatisfy { $0.vertices.isEmpty } }

    public var vertexCount: Int { contours.reduce(0) { $0 + $1.vertices.count } }

    public func canInterpolate(with other: BezierPath) -> Bool {
        contours.count == other.contours.count && zip(contours, other.contours).allSatisfy {
            $0.vertices.count == $1.vertices.count && $0.isClosed == $1.isClosed
        }
    }

    /// The path `t` (0…1) of the way to `other`: points and tangents blended vertex by vertex.
    /// Returns `self` when the two can't be interpolated.
    public func interpolated(to other: BezierPath, _ t: Double) -> BezierPath {
        guard canInterpolate(with: other) else { return self }
        var result = self
        for c in contours.indices {
            for v in contours[c].vertices.indices {
                let a = contours[c].vertices[v], b = other.contours[c].vertices[v]
                result.contours[c].vertices[v] = PathVertex(a.point + (b.point - a.point) * t,
                                                            inTangent: a.inTangent + (b.inTangent - a.inTangent) * t,
                                                            outTangent: a.outTangent + (b.outTangent - a.outTangent) * t)
            }
        }
        return result
    }

    /// The rectangle holding every vertex and control handle (a quick, conservative box; PhasmaVector
    /// computes the exact one).
    public var controlBounds: Rect {
        var minX = Double.infinity, minY = Double.infinity, maxX = -Double.infinity, maxY = -Double.infinity
        for contour in contours {
            for v in contour.vertices {
                for p in [v.point, v.point + v.inTangent, v.point + v.outTangent] {
                    minX = min(minX, p.x); minY = min(minY, p.y)
                    maxX = max(maxX, p.x); maxY = max(maxY, p.y)
                }
            }
        }
        guard minX.isFinite else { return .zero }
        return Rect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    // MARK: Common shapes

    /// A rectangle, clockwise from its top-left corner.
    public static func rectangle(_ rect: Rect) -> BezierPath {
        BezierPath(vertices: [PathVertex(x: rect.minX, y: rect.minY), PathVertex(x: rect.maxX, y: rect.minY),
                              PathVertex(x: rect.maxX, y: rect.maxY), PathVertex(x: rect.minX, y: rect.maxY)])
    }

    /// An ellipse inscribed in `rect`: four vertices, clockwise from the top, with the usual
    /// 0.5523 handle length (the cubic that best approximates a quarter circle).
    public static func ellipse(in rect: Rect) -> BezierPath {
        let k = 0.5522847498307936
        let c = rect.center, rx = rect.width / 2, ry = rect.height / 2
        return BezierPath(vertices: [
            PathVertex(Vec2(c.x, c.y - ry), inTangent: Vec2(-rx * k, 0), outTangent: Vec2(rx * k, 0)),
            PathVertex(Vec2(c.x + rx, c.y), inTangent: Vec2(0, -ry * k), outTangent: Vec2(0, ry * k)),
            PathVertex(Vec2(c.x, c.y + ry), inTangent: Vec2(rx * k, 0), outTangent: Vec2(-rx * k, 0)),
            PathVertex(Vec2(c.x - rx, c.y), inTangent: Vec2(0, ry * k), outTangent: Vec2(0, -ry * k)),
        ])
    }
}

/// Which side of a path counts as inside.
public enum FillRule: String, Codable, Sendable, CaseIterable {
    case nonZero, evenOdd
}

public enum LineCap: String, Codable, Sendable, CaseIterable {
    case butt, round, square
}

public enum LineJoin: String, Codable, Sendable, CaseIterable {
    case miter, round, bevel
}
