import PhasmaCore
import simd

/// A location and unit tangent along a path in its own pixel space.
public struct PathLocation: Sendable {
    public var point: Vec2
    public var tangent: Vec2
    public var contour: Int
    public var segment: Int
    /// The cubic parameter, from 0 to 1.
    public var parameter: Double
}

extension BezierPath {
    /// Appends each flattened contour to caller-owned storage, with no duplicate closing point.
    /// The optional range buffer receives the corresponding absolute slices in `points`.
    public func flattened(tolerance: Double = 0.25, into points: inout [Vec2], contours ranges: inout [Range<Int>]) {
        let tolerance = max(tolerance.isFinite ? tolerance : 0.25, 1e-6)
        for contour in contours {
            let start = points.count
            contour.appendFlat(toleranceSquared: tolerance * tolerance, into: &points)
            ranges.append(start..<points.count)
        }
    }

    /// Appends flattened vertices contiguously. Use the range overload to retain contour boundaries.
    public func flattened(tolerance: Double = 0.25, into points: inout [Vec2]) {
        let tolerance = max(tolerance.isFinite ? tolerance : 0.25, 1e-6)
        for contour in contours {
            contour.appendFlat(toleranceSquared: tolerance * tolerance, into: &points)
        }
    }

    var curveBounds: Rect {
        var lower = Vec2(repeating: .infinity), upper = Vec2(repeating: -.infinity)
        for contour in contours {
            for vertex in contour.vertices {
                lower = simd_min(lower, vertex.point)
                upper = simd_max(upper, vertex.point)
            }
            for i in 0..<contour.segmentCount {
                let curve = contour.cubic(i)
                if curve.isLine { continue }
                for axis in 0...1 {
                    // Handles contained by the current bounds cannot expand them.
                    if min(curve.b[axis], curve.c[axis]) >= lower[axis],
                       max(curve.b[axis], curve.c[axis]) <= upper[axis] { continue }
                    let (first, last) = curve.extrema(axis)
                    if first > 0 && first < 1 {
                        let value = curve.point(first)[axis]
                        lower[axis] = min(lower[axis], value)
                        upper[axis] = max(upper[axis], value)
                    }
                    if last > 0 && last < 1 && last != first {
                        let value = curve.point(last)[axis]
                        lower[axis] = min(lower[axis], value)
                        upper[axis] = max(upper[axis], value)
                    }
                }
            }
        }
        guard lower.x.isFinite, lower.y.isFinite, upper.x.isFinite, upper.y.isFinite else { return .zero }
        return Rect(x: lower.x, y: lower.y, width: upper.x - lower.x, height: upper.y - lower.y)
    }

    /// Signed winding in y-down coordinates (clockwise is positive). Open contours close for filling.
    public func windingNumber(at point: Vec2) -> Int {
        var result = 0
        for contour in contours {
            for index in 0..<contour.segmentCount { result += contour.cubic(index).crossing(point) }
            if !contour.isClosed, contour.segmentCount > 0,
               let first = contour.vertices.first, let last = contour.vertices.last {
                result += Cubic(last.point, last.point, first.point, first.point).crossing(point)
            }
        }
        return result
    }

    /// Reverses the direction of each contour, keeping the first vertex of closed contours.
    public func reversed() -> BezierPath {
        BezierPath(contours: contours.map { contour in
            var vertices = contour.vertices.reversed().map {
                PathVertex($0.point, inTangent: $0.outTangent, outTangent: $0.inTangent)
            }
            if contour.isClosed, let first = vertices.popLast() { vertices.insert(first, at: 0) }
            return PathContour(vertices: vertices, isClosed: contour.isClosed)
        })
    }

    /// Inserts a vertex between the given segment's endpoints without changing the curve.
    /// Invalid indices and parameters at the endpoints leave the path unchanged.
    public func insertingVertex(contour index: Int, segment: Int, at t: Double) -> BezierPath {
        guard contours.indices.contains(index), (0..<contours[index].segmentCount).contains(segment),
              t > 0 && t < 1 else { return self }
        let (left, right) = contours[index].cubic(segment).split(t)
        var result = self
        let end = (segment + 1) % contours[index].vertices.count
        result.contours[index].vertices[segment].outTangent = left.b - left.a
        result.contours[index].vertices[end].inTangent = right.c - right.d
        result.contours[index].vertices.insert(PathVertex(left.d, inTangent: left.c - left.d, outTangent: right.b - right.a),
                                                at: segment + 1)
        return result
    }

    /// Finds the nearest point on the drawn segments (the implicit closing edge of an open fill is excluded).
    public func nearestPoint(to point: Vec2) -> PathLocation? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        var best: PathLocation?
        var distance = Double.infinity
        for (i, contour) in contours.enumerated() {
            if contour.segmentCount == 0, let vertex = contour.vertices.first {
                let squared = simd_distance_squared(point, vertex.point)
                if squared < distance {
                    distance = squared
                    best = PathLocation(point: vertex.point, tangent: .zero, contour: i, segment: 0, parameter: 0)
                }
            }
            for j in 0..<contour.segmentCount {
                let curve = contour.cubic(j)
                guard curve.finite else { continue }
                var parameter = 0.0
                let previous = distance
                curve.nearest(to: point, lower: 0, upper: 1, depth: 0, best: &distance, parameter: &parameter)
                if distance < previous {
                    best = PathLocation(point: curve.point(parameter), tangent: curve.tangent(parameter),
                                        contour: i, segment: j, parameter: parameter)
                }
            }
        }
        return best
    }

    func hasEdge(closerThan radius: Double, to point: Vec2) -> Bool {
        let limit = radius * radius
        for contour in contours {
            for i in 0..<contour.segmentCount {
                var squared = limit
                var parameter = 0.0
                contour.cubic(i).nearest(to: point, lower: 0, upper: 1, depth: 0, best: &squared, parameter: &parameter)
                if squared < limit { return true }
            }
        }
        return false
    }

    func mappedVertices(_ transform: (PathVertex) -> PathVertex) -> BezierPath {
        BezierPath(contours: contours.map {
            PathContour(vertices: $0.vertices.map(transform), isClosed: $0.isClosed)
        })
    }

    func translated(by delta: Vec2) -> BezierPath {
        if delta == .zero { return self }
        return mappedVertices { PathVertex($0.point + delta, inTangent: $0.inTangent, outTangent: $0.outTangent) }
    }
}

extension PathContour {
    @inline(__always)
    func appendFlat(toleranceSquared: Double, into points: inout [Vec2]) {
        guard let first = vertices.first, first.point.x.isFinite, first.point.y.isFinite else { return }
        let start = points.count
        points.append(first.point)
        let count = segmentCount
        for i in 0..<count {
            let curve = cubic(i)
            if curve.isLine {
                if !isClosed || i + 1 != count { points.append(curve.d) }
            } else if curve.finite {
                curve.appendFlattened(toleranceSquared, into: &points)
            }
        }
        if isClosed, points.count > start + 1, points.last == first.point { points.removeLast() }
    }
}

private extension Cubic {
    func crossing(_ point: Vec2) -> Int {
        guard point.y >= min(a.y, b.y, c.y, d.y), point.y <= max(a.y, b.y, c.y, d.y) else { return 0 }
        if isLine {
            let direction = crossingDirection(a.y, d.y, point.y)
            guard direction != 0 else { return 0 }
            let x = a.x + (d.x - a.x) * ((point.y - a.y) / (d.y - a.y))
            return x > point.x ? direction : 0
        }
        // Split at horizontal tangencies so each half-open crossing has one root.
        let (t0, t1) = extrema(1)
        let first = t0 > 0 && t0 < 1 ? t0 : 0
        let last = t1 > first && t1 < 1 ? t1 : 1
        return crossing(point, from: 0, to: first) + crossing(point, from: first, to: last)
            + crossing(point, from: last, to: 1)
    }

    func crossing(_ query: Vec2, from start: Double, to end: Double) -> Int {
        guard end > start else { return 0 }
        let direction = crossingDirection(point(start).y, point(end).y, query.y)
        guard direction != 0 else { return 0 }
        var lo = start, hi = end
        for _ in 0..<44 {
            let mid = (lo + hi) * 0.5
            if (point(mid).y > query.y) == (direction > 0) { hi = mid } else { lo = mid }
        }
        return point((lo + hi) * 0.5).x > query.x ? direction : 0
    }

    func crossingDirection(_ y0: Double, _ y1: Double, _ y: Double) -> Int {
        if y0 <= y && y < y1 { return 1 }
        if y1 <= y && y < y0 { return -1 }
        return 0
    }

    // Branch and bound over the control hull. Terminal chords are projected onto and their
    // parameters refined within the cubic leaf, with endpoint candidates retained.
    func nearest(to query: Vec2, lower: Double, upper: Double, depth: Int,
                 best: inout Double, parameter: inout Double) {
        let lo = simd_min(simd_min(a, b), simd_min(c, d))
        let hi = simd_max(simd_max(a, b), simd_max(c, d))
        let clamp = simd_clamp(query, lo, hi)
        guard simd_distance_squared(clamp, query) < best else { return }
        if isLine || depth == 16 || isFlat(1e-8) {
            let chord = d - a
            let squared = simd_length_squared(chord)
            let fraction = squared > 0 ? min(max(simd_dot(query - a, chord) / squared, 0), 1) : 0
            let chordLength = squared.squareRoot()
            var t = isLine ? self.parameter(at: fraction * chordLength, length: chordLength) : fraction
            if !isLine {
                for _ in 0..<4 {
                    let delta = point(t) - query
                    let velocity = derivative(t)
                    let acceleration = (c - b - (b - a)) * (6 * (1 - t)) + (d - c - (c - b)) * (6 * t)
                    let slope = simd_length_squared(velocity) + simd_dot(delta, acceleration)
                    if slope <= 0 { break }
                    t = min(max(t - simd_dot(delta, velocity) / slope, 0), 1)
                }
            }
            for candidate in [0, t, 1] {
                let distance = simd_distance_squared(point(candidate), query)
                if distance < best {
                    best = distance
                    parameter = lower + (upper - lower) * candidate
                }
            }
        } else {
            let (left, right) = split(0.5)
            let mid = (lower + upper) * 0.5
            left.nearest(to: query, lower: lower, upper: mid, depth: depth + 1, best: &best, parameter: &parameter)
            right.nearest(to: query, lower: mid, upper: upper, depth: depth + 1, best: &best, parameter: &parameter)
        }
    }
}
