import PhasmaCore
import simd

// https://lottie.github.io/lottie-spec/latest/specs/properties/
struct LottieHandle: Equatable {
    var x: Double
    var y: Double

    static func read(_ raw: LottieObject?, axis: Int, fallback: Self) -> Self {
        func component(_ key: String) -> Double? {
            guard let numbers = lottieNumbers(raw?[key]), !numbers.isEmpty else { return nil }
            return numbers[min(axis, numbers.count - 1)]
        }
        return Self(x: min(1, max(0, component("x") ?? fallback.x)), y: component("y") ?? fallback.y)
    }

    func ease(span: Double, delta: Double, incoming: Bool, warn: LottieWarning) -> TemporalEase {
        var influence = incoming ? 1 - x : x
        let valueFraction = incoming ? 1 - y : y
        if influence == 0, valueFraction != 0, delta != 0 {
            warn("A vertical easing handle was approximated.")
            influence = 1e-9
        }
        let speed = influence == 0 ? 0 : (valueFraction / influence) * (delta / span)
        if !speed.isFinite { warn("An easing speed was too large and was replaced with zero.") }
        return TemporalEase(influence: influence, speed: speed.isFinite ? speed : 0)
    }
}

func lottieDeltas(_ left: Keyframe, _ right: Keyframe, spatial: Bool) -> [Double] {
    switch (left.value, right.value) {
    case let (.number(a), .number(b)): return [b - a]
    case (.vec2, .vec2), (.vec3, .vec3):
        guard let a = left.value.vec3, let b = right.value.vec3 else { return [1] }
        let delta = b - a
        if spatial {
            var out = left.spatialOut ?? .zero
            var into = right.spatialIn ?? .zero
            if left.value.kind == .vec2 { out.z = 0; into.z = 0 }
            if out == .zero && into == .zero { return [simd_length(delta)] }
            return [lottieArcLength(out, delta + into - out, -into)]
        }
        return left.value.kind == .vec2 ? [delta.x, delta.y] : [delta.x, delta.y, delta.z]
    default: return [1]
    }
}

/// Integrate |B′(t)| with five-point Gauss–Legendre quadrature, refining at high curvature.
/// Nodes and weights follow NIST DLMF §3.5(v) (https://dlmf.nist.gov/3.5).
private func lottieArcLength(_ a: Vec3, _ b: Vec3, _ c: Vec3) -> Double {
    func speed(_ t: Double) -> Double {
        let u = 1 - t
        return 3 * simd_length(a * (u * u) + b * (2 * u * t) + c * (t * t))
    }
    func integral(_ lo: Double, _ hi: Double) -> Double {
        let mid = (lo + hi) / 2, half = (hi - lo) / 2
        let x = half * 0.5384693101056831, y = half * 0.9061798459386640
        return half * (0.5688888888888889 * speed(mid)
            + 0.4786286704993665 * (speed(mid - x) + speed(mid + x))
            + 0.2369268850561891 * (speed(mid - y) + speed(mid + y)))
    }
    let tolerance = (simd_length(a) + simd_length(b) + simd_length(c)) * 1e-11
    guard tolerance.isFinite else { return .infinity }
    func refine(_ lo: Double, _ hi: Double, _ estimate: Double, _ depth: Int) -> Double {
        let mid = (lo + hi) / 2
        let left = integral(lo, mid), right = integral(mid, hi)
        if depth == 0 || abs(left + right - estimate) <= tolerance * (hi - lo) { return left + right }
        return refine(lo, mid, left, depth - 1) + refine(mid, hi, right, depth - 1)
    }
    return refine(0, 1, integral(0, 1), 14)
}
