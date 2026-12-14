import simd

/// An arc-length map of a cubic Bézier. Construction uses 5-point Gauss–Legendre quadrature
/// (NIST DLMF §3.5(v)). A local Hermite interpolant uses the exact derivative |B′| at each end.
final class SpatialSegment: Sendable {
    private struct Knot: Sendable {
        var t: Double
        var distance: Double
        var speed: Double
    }

    private let origin: Vec3
    private let end: Vec3
    private let a: Vec3
    private let b: Vec3
    private let c: Vec3
    private let knots: [Knot]
    let length: Double
    private let fastTable: [DistanceSample]
    private let fastMask: UInt32
    private let fastScale: Double
    private let fastStep: Double

    private struct DistanceSample: Sendable {
        var point: Vec3
        var tangent: Vec3

        func interpolate(to end: Self, fraction t: Double, step: Double) -> Vec3 {
            let m = 1 - t
            return point + (end.point - point) * (t * t * (3 - 2 * t))
                + (tangent * m - end.tangent * t) * (t * m * step)
        }
    }

    static func between(_ first: Keyframe, _ last: Keyframe, reusing old: SpatialSegment?) -> SpatialSegment? {
        guard first.spatialOut != nil || last.spatialIn != nil,
              let start = first.value.vec3, let end = last.value.vec3, first.value.kind == last.value.kind else { return nil }
        var outgoing = first.spatialOut ?? .zero
        var incoming = last.spatialIn ?? .zero
        if first.value.kind == .vec2 { outgoing.z = 0; incoming.z = 0 }
        guard outgoing != .zero || incoming != .zero,
              [start, end, outgoing, incoming].allSatisfy({ simd_length_squared($0) < 1e290 }) else { return nil }
        let p1 = start + outgoing, p2 = end + incoming
        if let old, old.origin == start, old.end == end,
           old.c == (p1 - start) * 3, old.b == (p2 - p1) * 3 - old.c { return old }
        return SpatialSegment(start, p1, p2, end)
    }

    private init(_ p0: Vec3, _ p1: Vec3, _ p2: Vec3, _ p3: Vec3) {
        origin = p0
        end = p3
        let c = (p1 - p0) * 3
        let b = (p2 - p1) * 3 - c
        let a = p3 - p0 - b - c
        self.a = a; self.b = b; self.c = c

        func speed(_ t: Double) -> Double {
            simd_length((3 * a * t + 2 * b) * t + c)
        }
        func integrate(_ lo: Double, _ hi: Double) -> Double {
            let m = (lo + hi) * 0.5, h = (hi - lo) * 0.5
            let x = 0.5384693101056831 * h, y = 0.906179845938664 * h
            return h * (0.5688888888888889 * speed(m)
                + 0.4786286704993665 * (speed(m - x) + speed(m + x))
                + 0.2369268850561891 * (speed(m - y) + speed(m + y)))
        }
        let polygon = simd_length(p1 - p0) + simd_length(p2 - p1) + simd_length(p3 - p2)
        let tolerance = max(1e-12, polygon * 1e-8)
        var table = [Knot(t: 0, distance: 0, speed: speed(0))]
        var distance = 0.0
        func append(_ lo: Double, _ hi: Double, _ slo: Double, _ shi: Double, depth: Int) {
            let width = hi - lo
            let mid = (lo + hi) * 0.5
            let left = integrate(lo, mid), right = integrate(mid, hi)
            let length = left + right
            let hermiteMid = 0.5 * length + 0.125 * width * (slo - shi)
            if depth < 16 && (width > 1.0 / 32
                || abs(length - integrate(lo, hi)) > tolerance * width
                || abs(hermiteMid - left) > tolerance) {
                let smid = speed(mid)
                append(lo, mid, slo, smid, depth: depth + 1)
                append(mid, hi, smid, shi, depth: depth + 1)
            } else {
                distance += length
                table.append(Knot(t: hi, distance: distance, speed: shi))
            }
        }
        append(0, 1, speed(0), speed(1), depth: 0)
        knots = table
        length = distance

        // A uniform-distance Hermite table handles smooth spans in constant time. Keep the
        // quadrature/inversion path for bins that fail the positional error check, including cusps.
        let count = UInt32.bitWidth
        fastStep = distance / Double(count)
        fastScale = distance > 0 ? Double(count) / distance : 0
        let step = fastStep
        func reference(_ x: Double) -> DistanceSample {
            let t: Double
            if x <= 0 { t = 0 }
            else if x >= distance { t = 1 }
            else { t = Self.parameter(x, knots: table) }
            let direction = (3 * a * t + 2 * b) * t + c
            let normalized = Self.unit(direction, fallback: t == 0 ? b : -3 * a - b)
            let point = ((a * t + b) * t + c) * t + p0
            return DistanceSample(point: point, tangent: normalized)
        }
        let uniform = (0...count).map { reference(Double($0) * step) }
        let toleranceSquared = pow(min(0.001, polygon * 4e-7), 2)
        var mask: UInt32 = 0
        for i in 0..<count {
            let start = uniform[i], end = uniform[i + 1]
            guard simd_dot(start.tangent, end.tangent) > 0.9 else { continue }
            var accurate = true
            for probe in [0.125, 0.25, 0.375, 0.5, 0.625, 0.75, 0.875] {
                let estimate = start.interpolate(to: end, fraction: probe, step: step)
                if simd_length_squared(estimate - reference((Double(i) + probe) * step).point) > toleranceSquared {
                    accurate = false
                    break
                }
            }
            if accurate { mask |= 1 << i }
        }
        fastMask = mask
        fastTable = mask == 0 ? [] : uniform
    }

    private static func parameter(_ distance: Double, knots: [Knot]) -> Double {
        var lo = 0, hi = knots.count - 1
        while hi - lo > 1 {
            let mid = (hi + lo) / 2
            if knots[mid].distance <= distance { lo = mid } else { hi = mid }
        }
        let left = knots[lo], right = knots[hi]
        let span = right.distance - left.distance, width = right.t - left.t
        guard span > 0 else { return left.t }
        let x1 = min(1, left.speed * width / (3 * span))
        let x2 = max(0, 1 - right.speed * width / (3 * span))
        return left.t + width * KeyframeMath.solve(x1, x2, (distance - left.distance) / span)
    }

    private static func unit(_ candidate: Vec3, fallback: Vec3) -> Vec3 {
        let vector = simd_length_squared(candidate) > 1e-26 ? candidate : fallback
        let magnitude = simd_length(vector)
        return magnitude > 0 ? vector / magnitude : .zero
    }

    func tangent(atDistance distance: Double) -> Vec3 {
        if distance <= 0 { return Self.unit(c, fallback: Self.unit(b, fallback: a)) }
        if distance >= length {
            return Self.unit(3 * a + 2 * b + c, fallback: Self.unit(-3 * a - b, fallback: a))
        }
        let t = Self.parameter(distance, knots: knots)
        return Self.unit((3 * a * t + 2 * b) * t + c, fallback: Self.unit(3 * a * t + b, fallback: a))
    }

    func point(atDistance distance: Double) -> Vec3 {
        if !distance.isFinite { return distance > 0 ? end : origin }
        if distance <= 0 { return origin + tangent(atDistance: distance) * distance }
        if distance >= length { return end + tangent(atDistance: distance) * (distance - length) }
        return interiorPoint(distance: distance, bin: distance * fastScale)
    }

    /// Samples a linear-time segment with a normalized distance already in the interior.
    func point(atProgress fraction: Double) -> Vec3 {
        interiorPoint(distance: length * fraction, bin: fraction * Double(UInt32.bitWidth))
    }

    private func interiorPoint(distance: Double, bin: Double) -> Vec3 {
        if fastMask != 0 {
            let index = min(UInt32.bitWidth - 1, Int(bin))
            if fastMask & (1 << index) != 0 {
                return fastTable[index].interpolate(to: fastTable[index + 1], fraction: bin - Double(index), step: fastStep)
            }
        }
        let t = Self.parameter(distance, knots: knots)
        return ((a * t + b) * t + c) * t + origin
    }
}
