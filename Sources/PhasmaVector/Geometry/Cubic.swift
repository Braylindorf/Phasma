import Foundation
import PhasmaCore
import simd

struct Cubic {
    var a: Vec2
    var b: Vec2
    var c: Vec2
    var d: Vec2

    init(_ a: Vec2, _ b: Vec2, _ c: Vec2, _ d: Vec2) {
        (self.a, self.b, self.c, self.d) = (a, b, c, d)
    }

    init(_ start: PathVertex, _ end: PathVertex) {
        self.init(start.point, start.point + start.outTangent, end.point + end.inTangent, end.point)
    }

    var isLine: Bool { a == b && c == d }
    var finite: Bool {
        a.x.isFinite && a.y.isFinite && b.x.isFinite && b.y.isFinite
            && c.x.isFinite && c.y.isFinite && d.x.isFinite && d.y.isFinite
    }

    @inline(__always)
    func point(_ t: Double) -> Vec2 {
        let u = 1 - t
        return a * (u * u * u) + b * (3 * u * u * t) + c * (3 * u * t * t) + d * (t * t * t)
    }

    func derivative(_ t: Double) -> Vec2 {
        let u = 1 - t
        return (b - a) * (3 * u * u) + (c - b) * (6 * u * t) + (d - c) * (3 * t * t)
    }

    func tangent(_ t: Double) -> Vec2 {
        if isLine { return normalized(d - a) }
        let v = derivative(t)
        if simd_length_squared(v) > 0 { return normalized(v) }
        let nearby = t == 1 ? max(0, t - 1e-6) : min(1, t + 1e-6)
        return normalized(derivative(nearby))
    }

    // de Casteljau's algorithm: each subdivision is itself the exact cubic on that interval.
    @inline(__always)
    func split(_ t: Double) -> (Cubic, Cubic) {
        let ab = lerp(a, b, t), bc = lerp(b, c, t), cd = lerp(c, d, t)
        let p = lerp(ab, bc, t), q = lerp(bc, cd, t)
        let m = lerp(p, q, t)
        return (Cubic(a, ab, p, m), Cubic(m, q, cd, d))
    }

    func slice(_ start: Double, _ end: Double) -> Cubic {
        let prefix = end == 1 ? self : split(end).0
        return start <= 0 ? prefix : prefix.split(start / end).1
    }

    // Convex-hull bound: both interior handles must lie within the chord's tolerance
    // capsule. Testing the finite chord also detects reversals on collinear curves.
    @inline(__always)
    func isFlat(_ toleranceSquared: Double) -> Bool {
        let chord = d - a
        let squared = simd_length_squared(chord)
        let u = b - a, v = c - a
        if squared == 0 {
            return max(simd_length_squared(u), simd_length_squared(v)) <= toleranceSquared
        }
        let p = simd_dot(u, chord), q = simd_dot(v, chord)
        return withinChord(u, p, chord, squared, toleranceSquared) && withinChord(v, q, chord, squared, toleranceSquared)
    }

    @inline(__always)
    private func withinChord(_ delta: Vec2, _ projection: Double, _ chord: Vec2, _ squared: Double, _ toleranceSquared: Double) -> Bool {
        if projection < 0 { return simd_length_squared(delta) <= toleranceSquared }
        if projection > squared { return simd_length_squared(delta - chord) <= toleranceSquared }
        let perpendicular = cross2(delta, chord)
        return perpendicular * perpendicular <= toleranceSquared * squared
    }

    @inline(__always)
    func appendFlattened(_ toleranceSquared: Double, into points: inout [Vec2]) {
        if isFlat(toleranceSquared) {
            points.append(d)
            return
        }

        let ab = b - a, bc = c - b, cd = d - c
        let u = bc - ab, v = cd - bc
        let chord = d - a
        let upper = max(simd_length_squared(u), simd_length_squared(v))
        let lower = min(simd_length_squared(u), simd_length_squared(v))
        // When the control polygon bends comparably at both ends, batches
        // of equally sized panels are cheaper than a subdivision tree. A chord's
        // interpolation error is bounded by max |P''| × h² / 8, and the two
        // second differences of the control polygon bound |P''| / 6.
        if lower >= upper * 0.16 && simd_dot(ab, chord) >= 0
            && simd_dot(bc, chord) > 0 && simd_dot(cd, chord) >= 0 {
            let panels = (upper * (0.5625 / toleranceSquared)).squareRoot().squareRoot().rounded(.up)
            if panels > 1 && panels <= 48 {
                appendUniform(Int(panels), first: ab, second: u, third: v - u, into: &points)
                return
            }
        }
        appendFlat(toleranceSquared, depth: 0, into: &points)
    }

    @inline(__always)
    private func appendUniform(_ count: Int, first: Vec2, second: Vec2, third: Vec2, into points: inout [Vec2]) {
        // Forward differences of the cubic polynomial evaluated at t = k / count.
        let h = 1 / Double(count)
        let q = second * (3 * h * h), r = third * (h * h * h)
        var delta = first * (3 * h) + q + r
        var acceleration = q * 2 + r * 6
        let jerk = r * 6
        var point = a
        for _ in 1..<count {
            point += delta
            points.append(point)
            delta += acceleration
            acceleration += jerk
        }
        points.append(d)
    }

    private func appendFlat(_ toleranceSquared: Double, depth: Int, into points: inout [Vec2]) {
        if depth == 18 || isFlat(toleranceSquared) {
            points.append(d)
        } else {
            let (left, right) = split(0.5)
            left.appendFlat(toleranceSquared, depth: depth + 1, into: &points)
            right.appendFlat(toleranceSquared, depth: depth + 1, into: &points)
        }
    }

    // Five-point Gauss–Legendre on a panel (DLMF §3.5(v)); bisect until the two
    // half-panels agree with the full panel. Cusps can defeat a single fixed-order panel.
    private func quadrature(_ lo: Double, _ hi: Double) -> Double {
        let mid = (lo + hi) * 0.5, scale = (hi - lo) * 0.5
        let far = scale * 0.906179845938664
        let near = scale * 0.5384693101056831
        let farSum = simd_length(derivative(mid - far)) + simd_length(derivative(mid + far))
        let nearSum = simd_length(derivative(mid - near)) + simd_length(derivative(mid + near))
        return scale * (0.2369268850561891 * farSum + 0.4786286704993665 * nearSum
                        + 0.5688888888888889 * simd_length(derivative(mid)))
    }

    private func integrated(_ lo: Double, _ hi: Double, _ whole: Double, depth: Int) -> Double {
        let mid = (lo + hi) * 0.5
        let left = quadrature(lo, mid), right = quadrature(mid, hi)
        let sum = left + right
        if depth == 14 || abs(sum - whole) <= max(1e-9 * (hi - lo), sum * 1e-8) { return sum }
        return integrated(lo, mid, left, depth: depth + 1) + integrated(mid, hi, right, depth: depth + 1)
    }

    func length(to t: Double = 1) -> Double {
        if t <= 0 { return 0 }
        if isLine { return simd_length(d - a) * (t * t * (3 - 2 * t)) }
        return integrated(0, t, quadrature(0, t), depth: 0)
    }

    func parameter(at distance: Double, length total: Double) -> Double {
        if distance <= 0 || total <= 0 { return 0 }
        if distance >= total { return 1 }
        var t = distance / total
        var lo = 0.0, hi = 1.0
        for _ in 0..<24 {
            let error = length(to: t) - distance
            if abs(error) <= max(1e-9, total * 1e-10) { break }
            if error > 0 { hi = t } else { lo = t }
            let candidate = t - error / simd_length(derivative(t))
            t = candidate > lo && candidate < hi ? candidate : (lo + hi) * 0.5
        }
        return t
    }

    // Roots of the derivative on one axis. Use the stable form of the quadratic
    // formula (compute the second root from the product of roots).
    @inline(__always)
    func extrema(_ axis: Int) -> (Double, Double) {
        let u = b[axis] - a[axis], v = c[axis] - b[axis], w = d[axis] - c[axis]
        let p = u - 2 * v + w, q = 2 * (v - u)
        if p == 0 { return (q == 0 ? -1 : -u / q, -1) }
        let discriminant = q * q - 4 * p * u
        if discriminant < 0 { return (-1, -1) }
        let root = discriminant.squareRoot()
        let z = -0.5 * (q + (q < 0 ? -root : root))
        if z == 0 { return (-q / (2 * p), -1) }
        let t0 = z / p, t1 = u / z
        return (min(t0, t1), max(t0, t1))
    }
}

@inline(__always) func lerp(_ a: Vec2, _ b: Vec2, _ t: Double) -> Vec2 { a + (b - a) * t }
@inline(__always) func cross2(_ a: Vec2, _ b: Vec2) -> Double { a.x * b.y - a.y * b.x }
@inline(__always) func normal(_ v: Vec2) -> Vec2 { Vec2(-v.y, v.x) }

@inline(__always) func normalized(_ v: Vec2) -> Vec2 {
    let length = simd_length(v)
    return length > 0 ? v / length : .zero
}

func wrap(_ value: Double, period: Double) -> Double {
    let remainder = value.truncatingRemainder(dividingBy: period)
    return remainder < 0 ? remainder + period : remainder
}

extension PathContour {
    @inline(__always)
    func cubic(_ index: Int) -> Cubic {
        Cubic(vertices[index], vertices[index + 1 == vertices.count ? 0 : index + 1])
    }

    var arcLength: Double {
        (0..<segmentCount).reduce(0) { total, index in
            let curve = cubic(index)
            return curve.finite ? total + curve.length() : total
        }
    }
}
