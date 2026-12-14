import CoreGraphics
import Foundation
import PhasmaCore
import simd

/// Boolean operations on implicitly closed, filled contours.
public enum PathBooleanOperation: Sendable {
    case merge, union, subtract, intersect, excludeIntersections
}

extension BezierPath {
    /// Combines filled paths in order. Subtract removes each subsequent path from the first.
    public static func combining(_ paths: [BezierPath], operation: PathBooleanOperation,
                                 fillRule: FillRule = .nonZero) -> BezierPath {
        if operation == .merge { return BezierPath(contours: paths.flatMap(\.contours)) }
        guard let first = paths.first else { return .empty }
        let rule: CGPathFillRule = fillRule == .evenOdd ? .evenOdd : .winding
        let result = paths.dropFirst().reduce(first.cgPath) { left, path in
            switch operation {
            case .merge: return left
            case .union: return left.union(path.cgPath, using: rule)
            case .subtract: return left.subtracting(path.cgPath, using: rule)
            case .intersect: return left.intersection(path.cgPath, using: rule)
            case .excludeIntersections: return left.symmetricDifference(path.cgPath, using: rule)
            }
        }
        return BezierPath(cgPath: result)
    }

    /// Rounds the sharp vertices. Existing smooth vertices and open endpoints are preserved.
    public func roundingCorners(radius: Double) -> BezierPath {
        guard radius > 0, radius.isFinite else { return self }
        return BezierPath(contours: contours.map { contour in
            let count = contour.segmentCount
            guard count > 1 else { return contour }
            let rounded: [Bool] = contour.vertices.indices.map { i in
                let v = contour.vertices[i]
                return v.inTangent == .zero && v.outTangent == .zero
                    && (contour.isClosed || (i > 0 && i < count))
            }
            if !rounded.contains(true) { return contour }
            var segments: [Cubic] = []
            segments.reserveCapacity(count)
            for i in 0..<count {
                let curve = contour.cubic(i)
                guard curve.finite else { return contour }
                let length = curve.length()
                if length == 0 { segments.append(curve); continue }
                let cut = min(radius, length / 2)
                let next = (i + 1) % rounded.count
                let a = rounded[i] ? curve.parameter(at: cut, length: length) : 0
                let b = rounded[next] ? curve.parameter(at: length - cut, length: length) : 1
                segments.append(curve.slice(a, b))
            }
            var result: [Cubic] = []
            for i in segments.indices {
                let before = segments[i]
                result.append(before)
                let next = (i + 1) % segments.count
                if next == 0 && !contour.isClosed { continue }
                let after = segments[next]
                let corner = contour.vertices[(i + 1) % contour.vertices.count].point
                if before.d != after.a {
                    let u = normalized(corner - before.d), v = normalized(after.a - corner)
                    let angle = abs(atan2(cross2(u, v), simd_dot(u, v)))
                    let halfAngle = tan(angle / 2)
                    let factor = halfAngle > 1e-9 ? (4.0 / 3) * tan(angle / 4) / halfAngle : 2.0 / 3
                    result.append(Cubic(before.d, lerp(before.d, corner, factor),
                                        lerp(after.a, corner, factor), after.a))
                }
            }
            return PathContour(curves: result, closed: contour.isClosed)
        })
    }

    /// Pulls vertices toward the contour's centroid while moving the curve handles away.
    /// Positive amounts bloat and negative amounts pucker. One unit corresponds to 100 percent.
    public func puckered(amount: Double) -> BezierPath {
        guard amount.isFinite && amount != 0 else { return self }
        return BezierPath(contours: contours.map { contour in
            guard contour.vertices.count > 1 else { return contour }
            let center = contour.vertices.reduce(Vec2.zero) { $0 + $1.point } / Double(contour.vertices.count)
            let count = contour.vertices.count
            let vertices = contour.vertices.indices.map { i in
                let vertex = contour.vertices[i]
                let point = lerp(vertex.point, center, amount)
                func handle(_ offset: Vec2, toward neighbor: Int) -> Vec2 {
                    let original = vertex.point + offset
                    // A zero handle has no control of the edge's middle. Give straight edges
                    // evenly spaced controls before separating their motion from the vertices.
                    let control = offset == .zero ? lerp(vertex.point, contour.vertices[neighbor].point, 1.0 / 3) : original
                    return control + (control - center) * amount - point
                }
                let incoming = i > 0 || contour.isClosed ? handle(vertex.inTangent, toward: (i + count - 1) % count) : .zero
                let outgoing = i + 1 < count || contour.isClosed ? handle(vertex.outTangent, toward: (i + 1) % count) : .zero
                return PathVertex(point, inTangent: incoming, outTangent: outgoing)
            }
            return PathContour(vertices: vertices, isClosed: contour.isClosed)
        })
    }

    /// Adds alternating normal displacements along each cubic segment.
    public func zigzagged(size: Double, ridges: Int, smooth: Bool = false) -> BezierPath {
        guard size.isFinite && size != 0, ridges > 0 else { return self }
        let steps = min(ridges, 100) + 1
        return BezierPath(contours: contours.map { contour in
            guard contour.segmentCount > 0 else { return contour }
            var points: [Vec2] = []
            for i in 0..<contour.segmentCount {
                let curve = contour.cubic(i)
                let length = curve.length()
                for j in 0..<steps {
                    let t = curve.parameter(at: length * Double(j) / Double(steps), length: length)
                    let sign = (i * steps + j) % 2 == 0 ? 1.0 : -1.0
                    let direction = j == 0 ? contour.startTangent(at: i) : curve.tangent(t)
                    points.append(curve.point(t) + normal(direction) * (size * sign))
                }
            }
            if !contour.isClosed {
                let curve = contour.cubic(contour.segmentCount - 1)
                points.append(curve.d + normal(curve.tangent(1)) * (points.count % 2 == 0 ? size : -size))
            }
            return pointContour(points, closed: contour.isClosed, smooth: smooth)
        })
    }

    /// Rotates the geometry around `center`, with the angle falling off to zero
    /// at the path's outer radius. The result approximates the nonlinear warp with cubics.
    public func twisted(angle degrees: Double, center: Vec2) -> BezierPath {
        guard degrees.isFinite && degrees != 0 else { return self }
        let box = controlBounds
        let radius = simd_length(Vec2(max(abs(box.minX - center.x), abs(box.maxX - center.x)),
                                      max(abs(box.minY - center.y), abs(box.maxY - center.y))))
        guard radius > 0, radius.isFinite else { return self }
        let radians = degrees * .pi / 180
        func warp(_ point: Vec2) -> Vec2 {
            let delta = point - center
            let angle = radians * max(0, 1 - simd_length(delta) / radius)
            return center + Vec2(cos(angle) * delta.x - sin(angle) * delta.y, sin(angle) * delta.x + cos(angle) * delta.y)
        }
        return BezierPath(contours: contours.map { contour in
            if contour.segmentCount == 0 {
                return PathContour(vertices: contour.vertices.map { PathVertex(warp($0.point)) }, isClosed: contour.isClosed)
            }
            var curves: [Cubic] = []
            for i in 0..<contour.segmentCount { contour.cubic(i).warp(warp, depth: 0, into: &curves) }
            return PathContour(curves: curves, closed: contour.isClosed)
        })
    }

    /// Displaces points using continuous, seeded noise. The phase arguments are in degrees.
    public func wiggled(size: Double, detail: Double, smooth: Bool = false, time: MediaTime,
                        wigglesPerSecond: Double, correlation: Double, temporalPhase: Double = 0,
                        spatialPhase: Double = 0, seed: UInt64 = 0) -> BezierPath {
        guard size.isFinite && size != 0 && detail.isFinite && detail > 0 else { return self }
        let phase = wrap(time.seconds * wigglesPerSecond + temporalPhase / 360, period: 4_294_967_296)
        guard phase.isFinite && spatialPhase.isFinite && correlation.isFinite else { return self }
        let correlation = min(max(correlation, 0), 1)
        let fraction = phase - phase.rounded(.down)
        let temporalT = fraction * fraction * (3 - 2 * fraction)
        let tick = UInt64(phase)
        return BezierPath(contours: contours.enumerated().map { index, contour in
            let count = min(Int(min(detail, 100).rounded(.up)) + 1, 101)
            let measure = PathMeasure(BezierPath(contours: [contour]))
            guard measure.length > 0 else { return contour }
            let spatial = wrap(spatialPhase / 360, period: 1) * Double(count)
            let displacements: [Vec2] = (0..<count).map { i in
                var hash = StableRandom(seed: seed &+ UInt64(index) &* 0x9e3779b97f4a7c15 &+ UInt64(i))
                let key = hash.next()
                var first = StableRandom(seed: key &+ tick)
                var second = StableRandom(seed: key &+ tick &+ 1)
                let a = Vec2(first.signedUnit(), first.signedUnit())
                let b = Vec2(second.signedUnit(), second.signedUnit())
                return lerp(a, b, temporalT)
            }
            let shared = displacements[0]
            var points: [Vec2] = []
            for i in 0..<(contour.isClosed ? count : count + 1) {
                if let location = measure.location(at: Double(i) * measure.length / Double(count)) {
                    let offset = (Double(i) + spatial).truncatingRemainder(dividingBy: Double(count))
                    let sample = Int(offset)
                    let local = lerp(displacements[sample], displacements[(sample + 1) % count], offset - Double(sample))
                    points.append(location.point + lerp(local, shared, correlation) * size)
                }
            }
            return pointContour(points, closed: contour.isClosed, smooth: smooth)
        })
    }
}

private extension PathContour {
    func startTangent(at i: Int) -> Vec2 {
        let next = cubic(i).tangent(0)
        if i == 0 && !isClosed { return next }
        let previous = cubic(i == 0 ? segmentCount - 1 : i - 1).tangent(1)
        let bisector = normalized(previous + next)
        return bisector == .zero ? next : bisector
    }
}

private extension Cubic {
    func warp(_ warp: (Vec2) -> Vec2, depth: Int, into curves: inout [Cubic]) {
        let approximate = Cubic(warp(a), warp(b), warp(c), warp(d))
        if depth >= 12 || [0.25, 0.5, 0.75].allSatisfy({ simd_distance_squared(approximate.point($0), warp(point($0))) < 0.01 * 0.01 }) {
            curves.append(approximate)
        } else {
            let (left, right) = split(0.5)
            left.warp(warp, depth: depth + 1, into: &curves)
            right.warp(warp, depth: depth + 1, into: &curves)
        }
    }
}

private func pointContour(_ points: [Vec2], closed: Bool, smooth: Bool) -> PathContour {
    let count = points.count
    let vertices = points.indices.map { i in
        if !smooth { return PathVertex(points[i]) }
        // Uniform Catmull–Rom converted to a cubic Bézier (one sixth of the neighbor span).
        let previous = i > 0 || closed ? points[(i + count - 1) % count] : points[i]
        let next = i + 1 < count || closed ? points[(i + 1) % count] : points[i]
        let tangent = (next - previous) / 6
        return PathVertex(points[i], inTangent: -tangent, outTangent: tangent)
    }
    return PathContour(vertices: vertices, isClosed: closed)
}

// SplitMix64, Steele, Lea & Flood (OOPSLA 2014). Independent of Swift's process-randomized Hasher.
struct StableRandom {
    var seed: UInt64

    mutating func next() -> UInt64 {
        seed &+= 0x9e3779b97f4a7c15
        var value = seed
        value = (value ^ (value >> 30)) &* 0xbf58476d1ce4e5b9
        value = (value ^ (value >> 27)) &* 0x94d049bb133111eb
        return value ^ (value >> 31)
    }

    mutating func signedUnit() -> Double { Double(next() >> 11) * 0x1p-52 - 1 }
}
