// OWNER: lead (contract). The arithmetic of a sequence selector, fixed here so the evaluator, the
// vector text engine, the graph editor and "Convert Timing to Progress Keys" cannot disagree.
import Foundation

/// How a sequence selector (`TextSelectorKind.sequence`) turns a time into a weight per unit.
///
/// 1. `progress`: the whole gesture's progress `p` in 0…1 at a layer time, from the selector's
///    `TextSequenceTiming` (or its keyframed `progress` property with the `manual` anchor).
/// 2. `unitPhase`: each unit's own progress `u` in 0…1, later for later ranks, by `spread`.
/// 3. `response`: `u` shaped into `R` (linear, eased, or a spring that overshoots and settles at 1).
/// 4. `weight`: `R` turned into the selector's weight by polarity and `amount`.
///
/// The weight then combines with the animator's other selectors by `TextSelectorMode` and scales
/// the animator's properties exactly as a range selector's weight does.
public enum TextSequenceMath {
    /// The gesture's progress, 0…1, at layer time `layerTime`.
    ///
    /// `inPoint` is the layer's in point and `lastFrame` the start of its last visible frame
    /// (`outPoint` − one frame), both in **layer time** (minus `startTime`). With duration `D`,
    /// offset `o` and, for the two edge anchors, `d = min(D, max(0, lastFrame − inPoint))`:
    ///
    /// - `in`: `saturate((a − inPoint − o) / d)`
    /// - `out`: `saturate((a − (lastFrame + o − d)) / d)` — the last visible frame is the end pose
    /// - `layerTime`: `saturate((a − o) / D)`
    /// - `repeat`: `1 − |1 − mod(a − o, 2D) / D|` (forwards then backwards; Euclidean modulo, so
    ///   layer times before `o` continue the pattern)
    /// - `manual`: `manualProgress` (the `progress` property ÷ 100), clamped to 0…1
    ///
    /// A layer one frame long (`d = 0`) is at rest for the edge anchors: 1 for `reveal`, 0 for
    /// `apply`, so its text is readable. An anchor id this version doesn't know behaves as `manual`.
    /// Differences are taken in ticks; only the final ratio is a `Double`.
    public static func progress(_ timing: TextSequenceTiming, polarityID: String, layerTime a: MediaTime, inPoint: MediaTime,
                                lastFrame: MediaTime, manualProgress: Double) -> Double {
        let duration = max(timing.duration.ticks, 1)
        func ratio(_ ticks: Int64, _ span: Int64) -> Double { saturate(Double(ticks) / Double(span)) }
        switch timing.anchorID {
        case TextSequenceAnchor.layerIn, TextSequenceAnchor.layerOut:
            let d = min(duration, max(0, lastFrame.ticks - inPoint.ticks))
            guard d > 0 else { return polarityID == TextSequencePolarity.apply ? 0 : 1 }
            if timing.anchorID == TextSequenceAnchor.layerIn { return ratio(a.ticks - inPoint.ticks - timing.offset.ticks, d) }
            return ratio(a.ticks - (lastFrame.ticks + timing.offset.ticks - d), d)
        case TextSequenceAnchor.layerTime:
            return ratio(a.ticks - timing.offset.ticks, duration)
        case TextSequenceAnchor.repeat:
            let period = 2 * duration
            var m = (a.ticks - timing.offset.ticks) % period
            if m < 0 { m += period }
            return 1 - abs(1 - Double(m) / Double(duration))
        default:
            return saturate(manualProgress)
        }
    }

    /// One unit's progress through its own window, 0…1.
    ///
    /// `rank` is the unit's place in the selector's order (0 first), `count` the number of units of
    /// the selector's unit kind, `spread` 0…1. For `spread < 1`:
    /// `u = saturate((p − spread · rank / max(1, count − 1)) / (1 − spread))`: every unit's window is
    /// `1 − spread` of the gesture long and the last unit's ends at `p = 1`. At `spread = 1` units
    /// switch one after another with no overlap: `u = 1` when `p · count > rank`, else 0 (so `p = 0`
    /// is none and `p = 1` is all). One unit ignores `spread`.
    public static func unitPhase(progress p: Double, rank: Int, count: Int, spread: Double) -> Double {
        guard count > 1 else { return saturate(p) }
        let s = saturate(spread)
        if s >= 1 { return saturate(p) * Double(count) > Double(rank) ? 1 : 0 }
        return saturate((saturate(p) - s * Double(rank) / Double(count - 1)) / (1 - s))
    }

    /// A unit's phase shaped: 0 at `u = 0`, exactly 1 at `u = 1`.
    ///
    /// - `linear`: `u`.
    /// - `ease`: `u²(3 − 2u)`.
    /// - `spring`: the unit step response of `x″ + 2ζωx′ + ω²x = ω²` from rest, with
    ///   `ζ = dampingRatio` (clamped to 0.1…1) and `ω = 2π · cycles` (cycles clamped to 0.25…4):
    ///   for `ζ < 1`, `x = 1 − e^(−ζωu)·(cos(bu) + (ζω/b)·sin(bu))`, `b = ω√(1 − ζ²)`; at `ζ = 1`,
    ///   `x = 1 − (1 + ωu)·e^(−ωu)`. Then blended to exactly 1 over the last fifth:
    ///   `R = x + (1 − x)·smoothstep(0.8, 1, u)`, so the motion ends at rest on the authored pose.
    ///   **Not clamped**: it passes 1 (overshoot) and that is the point. Closed-form, so sampling
    ///   any time in any order (a seek, a shutter sample) gives the same pose.
    ///
    /// - `inCubic`, `inQuart`, `inExpo`: f(u) = u³, u⁴, (2^(10u) − 1) / 1023.
    /// - `outCubic`, `outQuart`, `outExpo`: 1 − f(1 − u).
    /// - `inOutCubic`, `inOutQuart`, `inOutExpo`: f(2u) / 2 below one half, else 1 − f(2 − 2u) / 2.
    /// - `outBack`: with v = u − 1, 1 + (s + 1)v³ + sv², where s ≥ 0 solves 4s³ / (27(s + 1)²) = m and
    ///   m = `overshoot` (a fraction, clamped to 0…0.3): the peak really is m past the end pose.
    ///   Not clamped.
    /// - `customBezier`: the cubic Bézier (0, 0), `bezier1`, `bezier2`, (1, 1): solve Bx(q) = u by
    ///   bisection and return By(q). The handles' x are clamped to 0…1; y is free, so it may overshoot.
    ///
    /// An id this version doesn't know behaves as `ease`.
    public static func response(_ responseID: String, phase: Double, dampingRatio: Double = 0.55, cycles: Double = 1.5,
                                overshoot: Double = 0.07, bezier1: Vec2 = Vec2(0.22, 1), bezier2: Vec2 = Vec2(0.36, 1)) -> Double {
        let u = saturate(phase)
        func cubic(_ x: Double) -> Double { x * x * x }
        func quart(_ x: Double) -> Double { x * x * x * x }
        func expo(_ x: Double) -> Double { (pow(2, 10 * x) - 1) / 1023 }
        func inOut(_ f: (Double) -> Double) -> Double { u < 0.5 ? f(2 * u) / 2 : 1 - f(2 - 2 * u) / 2 }
        switch responseID {
        case TextSequenceResponse.linear:
            return u
        case TextSequenceResponse.inCubic: return cubic(u)
        case TextSequenceResponse.inQuart: return quart(u)
        case TextSequenceResponse.inExpo: return expo(u)
        case TextSequenceResponse.outCubic: return 1 - cubic(1 - u)
        case TextSequenceResponse.outQuart: return 1 - quart(1 - u)
        case TextSequenceResponse.outExpo: return 1 - expo(1 - u)
        case TextSequenceResponse.inOutCubic: return inOut(cubic)
        case TextSequenceResponse.inOutQuart: return inOut(quart)
        case TextSequenceResponse.inOutExpo: return inOut(expo)
        case TextSequenceResponse.outBack:
            if u <= 0 { return 0 }
            if u >= 1 { return 1 }
            let s = backTension(forOvershoot: overshoot)
            let v = u - 1
            return 1 + (s + 1) * v * v * v + s * v * v
        case TextSequenceResponse.customBezier:
            if u <= 0 { return 0 }
            if u >= 1 { return 1 }
            let x1 = saturate(bezier1.x), x2 = saturate(bezier2.x)
            let y1 = bezier1.y.isFinite ? bezier1.y : 0, y2 = bezier2.y.isFinite ? bezier2.y : 1
            func bezier(_ a: Double, _ b: Double, _ q: Double) -> Double {
                let r = 1 - q
                return 3 * r * r * q * a + 3 * r * q * q * b + q * q * q
            }
            // Bx is monotone for handles' x in 0…1: bisection always converges.
            var lo = 0.0, hi = 1.0
            for _ in 0..<40 {
                let mid = (lo + hi) / 2
                if bezier(x1, x2, mid) < u { lo = mid } else { hi = mid }
            }
            return bezier(y1, y2, (lo + hi) / 2)
        case TextSequenceResponse.spring:
            if u <= 0 { return 0 }
            if u >= 1 { return 1 }
            let zeta = min(max(dampingRatio.isFinite ? dampingRatio : 0.55, 0.1), 1)
            let omega = 2 * Double.pi * min(max(cycles.isFinite ? cycles : 1.5, 0.25), 4)
            let x: Double
            if zeta >= 1 {
                x = 1 - (1 + omega * u) * exp(-omega * u)
            } else {
                let b = omega * (1 - zeta * zeta).squareRoot()
                x = 1 - exp(-zeta * omega * u) * (cos(b * u) + zeta * omega / b * sin(b * u))
            }
            let t = saturate((u - 0.8) / 0.2)
            return x + (1 - x) * (t * t * (3 - 2 * t))
        default:
            return u * u * (3 - 2 * u)
        }
    }

    /// The `outBack` tension s for a peak `overshoot` (a fraction) past the end pose: the root s ≥ 0
    /// of 4s³ / (27(s + 1)²) = overshoot, by bisection (the left side grows with s).
    public static func backTension(forOvershoot overshoot: Double) -> Double {
        let m = min(max(overshoot.isFinite ? overshoot : 0, 0), 0.3)
        guard m > 0 else { return 0 }
        var lo = 0.0, hi = 8.0
        for _ in 0..<50 {
            let s = (lo + hi) / 2
            if 4 * s * s * s / (27 * (s + 1) * (s + 1)) < m { lo = s } else { hi = s }
        }
        return (lo + hi) / 2
    }

    /// The selector's weight for a unit (a signed fraction; 1 = the animator's values in full).
    /// `reveal`: `(1 − R) · amount`. `apply` (and any other id): `R · amount`. `amount` is the
    /// property ÷ 100, −1…1.
    public static func weight(polarityID: String, response: Double, amount: Double) -> Double {
        (polarityID == TextSequencePolarity.reveal ? 1 - response : response) * amount
    }

    private static func saturate(_ x: Double) -> Double { x.isFinite ? min(max(x, 0), 1) : 0 }
}

/// How far a Gaussian blur of standard deviation `sigma` (layer pixels) can spread ink beyond its
/// source, in layer pixels: what Vector adds to a draw list's bounds for a `.blurred` node and what
/// Render pads a blurred picture by. One function so the two agree. It covers three standard
/// deviations and, above the level where the renderer blurs at reduced resolution, that filter's
/// extra footprint.
public enum GaussianSupport {
    public static func expansion(sigma: Double) -> Double {
        guard sigma.isFinite, sigma > 0 else { return 0 }
        guard sigma > 6 else { return ceil(sigma * 3) }
        return ceil(sigma * 3 + 3 * max(4, 2 * sigma / 6))
    }
}
