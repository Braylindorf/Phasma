import Foundation
import PhasmaCore
import simd

extension BezierPath {
    func strokeOutline(width: Double, cap: LineCap, join: LineJoin, miterLimit: Double,
                       dashes: [Double], dashOffset: Double) -> BezierPath {
        guard width > 0, width.isFinite else { return .empty }
        let radius = width * 0.5
        let pattern = DashPattern(dashes, offset: dashOffset)
        if cap == .butt && pattern?.hasPositiveDash == false { return .empty }
        var result: [PathContour] = []
        for source in contours {
            for contour in pattern?.cuts(in: source) ?? [source] {
                let curves = contour.drawableCurves
                guard let first = curves.first, let last = curves.last else {
                    if let p = contour.vertices.first?.point, contour.vertices.count > 1 || pattern != nil {
                        if cap == .round {
                            result += BezierPath.ellipse(in: Rect(x: p.x - radius, y: p.y - radius, width: width, height: width)).contours
                        } else if cap == .square {
                            result += BezierPath.rectangle(Rect(x: p.x - radius, y: p.y - radius, width: width, height: width)).contours
                        }
                    }
                    continue
                }
                let left = offsetSide(curves, closed: contour.isClosed, distance: radius, join: join, limit: miterLimit)
                let right = offsetSide(curves, closed: contour.isClosed, distance: -radius, join: join, limit: miterLimit)
                if contour.isClosed {
                    let clockwise = contour.signedArea >= 0
                    let outer = clockwise ? right : left.reversedCurves
                    let inner = clockwise ? left : right.reversedCurves
                    let outside = PathContour(curves: outer, closed: true)
                    let inside = PathContour(curves: inner, closed: true)
                    result.append(outside)
                    // Inward offsets can collapse or cross the medial axis. Keep only the
                    // surviving counter-boundary for a completely collapsed convex contour.
                    if inside.signedArea > 0 && contour.hasRoom(for: inside, radius: radius) {
                        result.append(contentsOf: BezierPath(contours: [inside]).reversed().contours)
                    }
                } else if let l0 = left.first?.a, let l1 = left.last?.d, let r0 = right.first?.a, let r1 = right.last?.d {
                    var outline = right
                    appendCap(cap, at: last.d, from: r1, to: l1, outward: last.tangent(1), radius: radius, into: &outline)
                    outline += left.reversedCurves
                    appendCap(cap, at: first.a, from: l0, to: r0, outward: -first.tangent(0), radius: radius, into: &outline)
                    result.append(PathContour(curves: outline, closed: true))
                }
            }
        }
        return BezierPath(contours: result)
    }

    /// Offsets closed contours outwards for positive distances and open ones to the left
    /// of their direction in y-down space (a left-to-right segment moves up).
    public func offset(by distance: Double, join: LineJoin = .miter, miterLimit: Double = 4) -> BezierPath {
        guard distance != 0, distance.isFinite else { return self }
        return BezierPath(contours: contours.compactMap { contour in
            let curves = contour.drawableCurves
            guard !curves.isEmpty else { return nil }
            let area = contour.signedArea
            let sign = !contour.isClosed || area >= 0 ? -1.0 : 1.0
            let offset = PathContour(curves: offsetSide(curves, closed: contour.isClosed, distance: sign * distance,
                                                         join: join, limit: miterLimit), closed: contour.isClosed)
            if distance < 0 && contour.isClosed,
               offset.signedArea * area <= 0 || !contour.hasRoom(for: offset, radius: -distance) { return nil }
            return offset
        })
    }
}

private extension PathContour {
    var drawableCurves: [Cubic] {
        (0..<segmentCount).compactMap {
            let curve = cubic($0)
            return curve.finite && !(curve.a == curve.b && curve.b == curve.c && curve.c == curve.d) ? curve : nil
        }
    }

    // Green's theorem. Three-point Gauss–Legendre integrates the degree-five
    // cross product of the cubic and its first derivative exactly.
    var signedArea: Double {
        guard let origin = vertices.first?.point else { return 0 }
        var area = 0.0
        for i in 0..<segmentCount {
            let c = cubic(i)
            let low = (1 - 0.7745966692414834) * 0.5
            let high = 1 - low
            area += (cross2(c.point(low) - origin, c.derivative(low)) + cross2(c.point(high) - origin, c.derivative(high))) * (5.0 / 36)
                + cross2(c.point(0.5) - origin, c.derivative(0.5)) * (2.0 / 9)
        }
        return area
    }

    func hasRoom(for inside: PathContour, radius: Double) -> Bool {
        let path = BezierPath(contours: [self])
        let box = path.bounds
        if min(box.width, box.height) <= radius * 2 { return false }
        // A simple convex inward offset has a point at least one radius from
        // the source. The same test also rejects reversed rings of acute triangles.
        guard vertices.count <= 16, let point = inside.vertices.first?.point else { return true }
        if containsNonConvexCorner { return true }
        let center = inside.vertices.reduce(Vec2.zero) { $0 + $1.point } / Double(inside.vertices.count)
        let candidate = center.x.isFinite ? center : point
        return path.contains(candidate) && (radius <= 0.01 || !path.hasEdge(closerThan: radius - 0.01, to: candidate))
    }

    var containsNonConvexCorner: Bool {
        var direction = 0.0
        for i in vertices.indices {
            let a = vertices[i].point
            let b = vertices[(i + 1) % vertices.count].point
            let c = vertices[(i + 2) % vertices.count].point
            let turn = cross2(b - a, c - b)
            if direction * turn < 0 { return true }
            if turn != 0 { direction = turn }
        }
        return false
    }
}

private struct DashPattern {
    let lengths: [Double]
    let period: Double
    let offset: Double
    let hasPositiveDash: Bool
    let hasPositiveGap: Bool

    init?(_ pattern: [Double], offset: Double) {
        var lengths = pattern.map { $0.isFinite ? max($0, 0) : 0 }
        if lengths.count % 2 != 0 { lengths += lengths }
        let period = lengths.reduce(0, +)
        guard period > 0, period.isFinite else { return nil }
        self.lengths = lengths
        self.period = period
        self.offset = wrap(offset.isFinite ? offset : 0, period: period)
        hasPositiveDash = stride(from: 0, to: lengths.count, by: 2).contains { lengths[$0] > 0 }
        hasPositiveGap = stride(from: 1, to: lengths.count, by: 2).contains { lengths[$0] > 0 }
    }

    func cuts(in source: PathContour) -> [PathContour] {
        if !hasPositiveGap { return [source] }
        let measure = MeasuredContour(source)
        guard measure.length > 0 else { return [] }
        // Below the subpixel period budget, emitting a contour per repetition can be
        // unbounded for user-entered tiny dash lengths. Treat the dense pattern as solid.
        if measure.length / period > 100_000 { return hasPositiveDash ? [source] : [] }
        var intervals: [Range<Double>] = []
        var dots: [PathContour] = []
        var position = -offset
        while position < measure.length {
            for (i, length) in lengths.enumerated() {
                let end = position + length
                if i % 2 == 0, length == 0, position >= 0, position < measure.length,
                   let point = measure.location(at: position)?.point {
                    dots.append(PathContour(vertices: [PathVertex(point)], isClosed: false))
                }
                if i % 2 == 0, end > max(position, 0), position < measure.length {
                    let lo = max(0, position), hi = min(end, measure.length)
                    if let last = intervals.last, last.upperBound == lo {
                        intervals[intervals.count - 1] = last.lowerBound..<hi
                    } else {
                        intervals.append(lo..<hi)
                    }
                }
                position = end
            }
            if position + period == position { break }
        }
        if intervals.count == 1, intervals[0] == 0..<measure.length { return [source] + dots }
        var result = intervals.map { measure.slice(from: $0.lowerBound, to: $0.upperBound) }
        if source.isClosed, result.count > 1, intervals.first?.lowerBound == 0, intervals.last?.upperBound == measure.length,
           let last = result.popLast() {
            result[0] = joined(last, result[0])
        }
        return result + dots
    }
}

private extension Array where Element == Cubic {
    var reversedCurves: [Cubic] { reversed().map { Cubic($0.d, $0.c, $0.b, $0.a) } }
}

private func offsetSide(_ curves: [Cubic], closed: Bool, distance: Double, join: LineJoin, limit: Double) -> [Cubic] {
    var output: [Cubic] = []
    output.reserveCapacity(curves.count * 2)
    for i in curves.indices {
        let curve = curves[i]
        curve.offset(distance, into: &output)
        if i + 1 < curves.count || closed {
            let next = curves[i + 1 == curves.count ? 0 : i + 1]
            appendJoin(at: curve.d, from: output.last?.d ?? curve.d, incoming: curve.tangent(1),
                       outgoing: next.tangent(0), distance: distance, join: join, limit: limit, into: &output)
        }
    }
    return output
}

private extension Cubic {
    // A polynomial parallel is generally not an exact offset of a cubic. Use cubic
    // Hermite interpolation of offset positions and derivatives and subdivide until
    // the deviation is subpixel. Offset formula: P + d·J(P')/|P'|.
    func offset(_ distance: Double, depth: Int = 0, into curves: inout [Cubic]) {
        let start = a + normal(tangent(0)) * distance
        let end = d + normal(tangent(1)) * distance
        if isLine { appendLine(from: start, to: end, into: &curves); return }
        let candidate = Cubic(start, start + offsetDerivative(0, distance) / 3,
                              end - offsetDerivative(1, distance) / 3, end)
        if depth == 14 || offsetFits(candidate, distance: distance) {
            curves.append(candidate)
        } else {
            let (left, right) = split(0.5)
            left.offset(distance, depth: depth + 1, into: &curves)
            if let end = curves.last?.d {
                let start = right.a + normal(right.tangent(0)) * distance
                if simd_distance_squared(start, end) > 1e-16 { appendLine(from: end, to: start, into: &curves) }
            }
            right.offset(distance, depth: depth + 1, into: &curves)
        }
    }

    func offsetDerivative(_ t: Double, _ distance: Double) -> Vec2 {
        let v = derivative(t)
        let speed = simd_length(v)
        guard speed > 1e-10 else { return .zero }
        let acceleration = (c - b - (b - a)) * (6 * (1 - t)) + (d - c - (c - b)) * (6 * t)
        let curvature = cross2(v, acceleration) / (speed * speed * speed)
        return v * (1 - distance * curvature)
    }

    func offsetFits(_ curve: Cubic, distance: Double) -> Bool {
        let toleranceSquared = 0.003 * 0.003
        for t in [0.125, 0.25, 0.5, 0.75, 0.875] {
            let exact = point(t) + normal(tangent(t)) * distance
            if !(simd_distance_squared(exact, curve.point(t)) <= toleranceSquared) { return false }
        }
        return true
    }
}

private func appendJoin(at center: Vec2, from start: Vec2, incoming: Vec2, outgoing: Vec2, distance: Double,
                        join: LineJoin, limit: Double, into output: inout [Cubic]) {
    let end = center + normal(outgoing) * distance
    let turn = cross2(incoming, outgoing)
    let dot = simd_dot(incoming, outgoing)
    if abs(turn) < 1e-10 && dot >= 0 { appendLine(from: start, to: end, into: &output); return }
    let outer = turn * distance < 0 || abs(turn) < 1e-10
    if outer && join == .round {
        var angle = atan2(turn, dot)
        if abs(turn) < 1e-10 { angle = distance > 0 ? -.pi : .pi }
        appendArc(center: center, from: start, to: end, sweep: angle, into: &output)
        return
    }
    if abs(turn) > 1e-10 && (!outer || join == .miter) {
        let length = cross2(end - start, outgoing) / turn
        let intersection = start + incoming * length
        let ratio = simd_distance(intersection, center) / abs(distance)
        if (outer && ratio <= max(limit, 1)) || (!outer && ratio <= 8) {
            appendLine(from: start, to: intersection, into: &output)
            appendLine(from: intersection, to: end, into: &output)
            return
        }
    }
    appendLine(from: start, to: end, into: &output)
}

private func appendCap(_ cap: LineCap, at center: Vec2, from start: Vec2, to end: Vec2,
                       outward: Vec2, radius: Double, into output: inout [Cubic]) {
    switch cap {
    case .butt:
        appendLine(from: start, to: end, into: &output)
    case .round:
        appendArc(center: center, from: start, to: end, sweep: .pi, into: &output)
    case .square:
        let extensionVector = outward * radius
        appendLine(from: start, to: start + extensionVector, into: &output)
        appendLine(from: start + extensionVector, to: end + extensionVector, into: &output)
        appendLine(from: end + extensionVector, to: end, into: &output)
    }
}

private func appendLine(from start: Vec2, to end: Vec2, into output: inout [Cubic]) {
    if start != end { output.append(Cubic(start, start, end, end)) }
}

private func appendArc(center: Vec2, from start: Vec2, to end: Vec2, sweep: Double, into output: inout [Cubic]) {
    let radius = simd_distance(start, center)
    guard radius > 0 else { appendLine(from: start, to: end, into: &output); return }
    let direction = start - center
    let angle = atan2(direction.y, direction.x)
    let sections = max(1, Int(ceil(abs(sweep) / (.pi / 4))))
    let step = sweep / Double(sections)
    let k = (4.0 / 3) * tan(step / 4)
    var p = start
    for i in 1...sections {
        let a = angle + step * Double(i)
        let q = i == sections ? end : center + Vec2(cos(a), sin(a)) * radius
        output.append(Cubic(p, p + normal(p - center) * k, q - normal(q - center) * k, q))
        p = q
    }
}

extension BezierPath {
    func emboldened(by amount: Double) -> BezierPath {
        // Font outlines may globally use either winding convention, but holes wind
        // opposite their outer contour. Move both kinds toward the unfilled side.
        let areas = contours.map(\.signedArea)
        let largest = areas.max { abs($0) < abs($1) } ?? 0
        let distance = largest >= 0 ? -amount : amount
        return BezierPath(contours: contours.enumerated().compactMap { i, contour in
            let curves = contour.drawableCurves
            guard !curves.isEmpty else { return nil }
            let moved = PathContour(curves: offsetSide(curves, closed: contour.isClosed, distance: distance,
                                                       join: .round, limit: 4), closed: contour.isClosed)
            if areas[i] * largest < 0 && !contour.hasRoom(for: moved, radius: amount) { return nil }
            return moved
        })
    }
}
