import PhasmaCore

/// A path's segment lengths and prefix sums, reusable for many queries on unchanged geometry.
public struct PathMeasure: Sendable {
    let contours: [MeasuredContour]
    let starts: [Double]

    /// Total drawn length, excluding gaps between contours.
    public var length: Double { starts.last ?? 0 }

    public init(_ path: BezierPath) {
        contours = path.contours.map(MeasuredContour.init)
        var sum = 0.0
        starts = [0] + contours.map {
            sum += $0.length
            return sum
        }
    }

    /// Evaluates the path at a distance in pixels, clamped to its drawn extent.
    public func location(at distance: Double) -> PathLocation? {
        guard distance.isFinite else { return nil }
        let target = min(max(distance, 0), length)
        if length == 0 {
            for (index, contour) in contours.enumerated() {
                if let first = contour.source.vertices.first {
                    return PathLocation(point: first.point, tangent: .zero, contour: index, segment: 0, parameter: 0)
                }
            }
        } else {
            var index = interval(in: starts, at: target)
            while index > 0 && contours[index].length == 0 { index -= 1 }
            return contours[index].location(at: target - starts[index], contour: index)
        }
        return nil
    }

    func slice(from start: Double, to end: Double) -> [PathContour] {
        guard end > start else { return [] }
        var output: [PathContour] = []
        var i = interval(in: starts, at: start)
        while i < contours.count && starts[i] < end {
            let contour = contours[i]
            let lo = max(start - starts[i], 0), hi = min(end - starts[i], contour.length)
            if hi > lo { output.append(contour.slice(from: lo, to: hi)) }
            i += 1
        }
        return output
    }
}

extension BezierPath {
    /// Evaluates the path at a distance in pixels. Use `PathMeasure` for repeated queries.
    public func location(at distance: Double) -> PathLocation? { PathMeasure(self).location(at: distance) }

    /// Splits the path at a distance in pixels, preserving exact cubic segments.
    public func split(at distance: Double) -> (before: BezierPath, after: BezierPath) {
        let measure = PathMeasure(self)
        if distance.isNaN || distance <= 0 { return (.empty, self) }
        if distance >= measure.length { return (self, .empty) }
        return (BezierPath(contours: measure.slice(from: 0, to: distance)),
                BezierPath(contours: measure.slice(from: distance, to: measure.length)))
    }

    /// Retains a fractional length interval, offset in turns and wrapped around the path.
    public func trimmed(start: Double, end: Double, offset: Double = 0) -> BezierPath {
        Self.trimmed([self], start: start, end: end, offset: offset, individually: false)[0]
    }

    /// Trims a set of paths. In Individual mode the paths share one length interval, in array
    /// order. In Simultaneous mode every path gets its own instance of the same interval.
    public static func trimmed(_ paths: [BezierPath], start: Double, end: Double, offset: Double = 0,
                               individually: Bool) -> [BezierPath] {
        guard start.isFinite, end.isFinite, offset.isFinite else { return paths }
        let span = abs(end - start)
        if span >= 1 { return paths }
        if span == 0 { return paths.map { _ in .empty } }
        let lo = wrap(wrap(min(start, end), period: 1) + wrap(offset, period: 1), period: 1)
        let hi = lo + span
        let measures = paths.map(PathMeasure.init)
        let total = individually ? measures.reduce(0) { $0 + $1.length } : 0
        var prefix = 0.0
        return measures.map { measure in
            let length = individually ? total : measure.length
            let start = lo * length - prefix, end = min(hi, 1) * length - prefix
            let first = measure.slice(from: max(start, 0), to: min(end, measure.length))
            let second = hi > 1 ? measure.slice(from: 0, to: min((hi - 1) * length - prefix, measure.length)) : []
            prefix += individually ? measure.length : 0
            if measure.contours.count == 1, measure.contours[0].source.isClosed,
               first.count == 1, second.count == 1, end >= measure.length, start > 0 {
                return BezierPath(contours: [joined(first[0], second[0])])
            }
            return BezierPath(contours: first + second)
        }
    }
}

extension PathContour {
    /// Splits one cubic at parameter t, returning two open contours with the same locus.
    public func splitSegment(_ index: Int, at t: Double) -> (before: PathContour, after: PathContour)? {
        guard (0..<segmentCount).contains(index), t.isFinite else { return nil }
        let (left, right) = cubic(index).split(min(max(t, 0), 1))
        return (PathContour(curves: [left]), PathContour(curves: [right]))
    }

    init(curves: [Cubic], closed: Bool = false) {
        guard let first = curves.first else { self.init(vertices: [], isClosed: closed); return }
        var vertices: [PathVertex] = []
        vertices.reserveCapacity(curves.count + 1)
        vertices.append(PathVertex(first.a))
        for curve in curves {
            vertices[vertices.count - 1].outTangent = curve.b - curve.a
            vertices.append(PathVertex(curve.d, inTangent: curve.c - curve.d))
        }
        if closed, vertices.last?.point == vertices.first?.point, let last = vertices.popLast() {
            vertices[0].inTangent = last.inTangent
        }
        self.init(vertices: vertices, isClosed: closed)
    }
}

struct MeasuredContour: Sendable {
    let source: PathContour
    let starts: [Double]
    var length: Double { starts.last ?? 0 }

    init(_ source: PathContour) {
        self.source = source
        var marks = [0.0]
        marks.reserveCapacity(source.segmentCount + 1)
        var total = 0.0
        for i in 0..<source.segmentCount {
            let curve = source.cubic(i)
            let length = curve.finite ? curve.length() : 0
            if length.isFinite { total += length }
            marks.append(total)
        }
        starts = marks
    }

    func location(at distance: Double, contour: Int = 0) -> PathLocation? {
        guard length > 0 else { return nil }
        var index = interval(in: starts, at: distance)
        while index > 0 && starts[index] == starts[index + 1] { index -= 1 }
        let curve = source.cubic(index)
        let t = curve.parameter(at: distance - starts[index], length: starts[index + 1] - starts[index])
        return PathLocation(point: curve.point(t), tangent: curve.tangent(t), contour: contour, segment: index, parameter: t)
    }

    func slice(from lo: Double, to hi: Double) -> PathContour {
        if lo <= 0 && hi >= length { return source }
        var parts: [Cubic] = []
        var i = interval(in: starts, at: lo)
        while i < source.segmentCount && starts[i] < hi {
            let start = starts[i], end = starts[i + 1], length = end - start
            if length > 0 {
                let curve = source.cubic(i)
                let a = lo <= start ? 0 : curve.parameter(at: lo - start, length: length)
                let b = hi >= end ? 1 : curve.parameter(at: hi - start, length: length)
                if b > a { parts.append(curve.slice(a, b)) }
            }
            i += 1
        }
        return PathContour(curves: parts)
    }
}

func joined(_ first: PathContour, _ second: PathContour) -> PathContour {
    guard let initial = second.vertices.first, !first.vertices.isEmpty else { return first }
    var vertices = first.vertices
    vertices[vertices.count - 1].outTangent = initial.outTangent
    vertices.append(contentsOf: second.vertices.dropFirst())
    return PathContour(vertices: vertices, isClosed: false)
}

private func interval(in marks: [Double], at distance: Double) -> Int {
    var lo = 0, hi = marks.count - 1
    while hi - lo > 1 {
        let mid = (lo + hi) / 2
        if marks[mid] <= distance { lo = mid } else { hi = mid }
    }
    return lo
}
