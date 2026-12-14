import Foundation
import PhasmaCore

extension SampledTextAnimator.Selector {
    /// Weight assigned to one unit at its selector index, before any randomization.
    /// Index zero is the first unit, and count is the total for the selector's unit kind.
    public func weight(at index: Int, count: Int) -> Double {
        guard index >= 0, index < count else { return 0 }
        return SelectorCurve(self)?.weight(at: index, count: count) ?? 0
    }

    fileprivate func number(_ name: String, default value: Double) -> Double {
        guard let result = values[name]?.number, result.isFinite else { return value }
        return result
    }

    fileprivate var seed: UInt64 { UInt64(boundedInteger(number("randomSeed", default: 0), max: 10_000)) }
}

private enum SelectorCurve {
    case range(TextSelectorCurve)
    case sequence(SequenceSelectorCurve)
    case wiggly(WigglySelectorCurve)

    init?(_ selector: SampledTextAnimator.Selector) {
        guard TextSelectorMode.all.contains(selector.modeID) else { return nil }
        switch selector.kindID {
        case TextSelectorKind.range: self = .range(TextSelectorCurve(selector))
        case TextSelectorKind.sequence: self = .sequence(SequenceSelectorCurve(selector))
        case TextSelectorKind.wiggly: self = .wiggly(WigglySelectorCurve(selector))
        default: return nil
        }
    }

    func weight(at index: Int, count: Int) -> Double {
        switch self {
        case .range(let curve): curve.weight(at: index, count: count)
        case .sequence(let curve): curve.weight(rank: index, count: count)
        case .wiggly(let curve): curve.weight(at: index)
        }
    }
}

private struct SequenceSelectorCurve {
    let progress: Double
    let spread: Double
    let response: String
    let polarity: String
    let amount: Double
    let dampingRatio: Double
    let cycles: Double
    let overshoot: Double
    let bezier1: Vec2
    let bezier2: Vec2

    init(_ selector: SampledTextAnimator.Selector) {
        overshoot = selector.number("overshoot", default: 7) / 100
        bezier1 = selector.values["bezier1"]?.vec2 ?? Vec2(0.22, 1)
        bezier2 = selector.values["bezier2"]?.vec2 ?? Vec2(0.36, 1)
        progress = selector.progress
        spread = selector.number("spread", default: 60) / 100
        response = selector.responseID
        polarity = selector.polarityID
        amount = min(max(selector.number("amount", default: 100) / 100, -1), 1)
        dampingRatio = selector.number("dampingRatio", default: 0.55)
        cycles = selector.number("cycles", default: 1.5)
    }

    func weight(rank: Int, count: Int) -> Double {
        let phase = TextSequenceMath.unitPhase(progress: progress, rank: rank, count: count, spread: spread)
        let shaped = TextSequenceMath.response(response, phase: phase, dampingRatio: dampingRatio, cycles: cycles,
                                               overshoot: overshoot, bezier1: bezier1, bezier2: bezier2)
        return TextSequenceMath.weight(polarityID: polarity, response: shaped, amount: amount)
    }
}

private struct WigglySelectorCurve {
    let seed: UInt64
    let knot: UInt64
    let next: UInt64
    let fraction: Double
    let correlation: Double
    let shared: Double
    let lower: Double
    let upper: Double
    let amount: Double

    init(_ selector: SampledTextAnimator.Selector) {
        let rate = selector.number("wigglesPerSecond", default: 2)
        let clock = (rate == 0 ? 0 : selector.time * rate) + selector.number("temporalPhase", default: 0) / 360
        let q = clock.isFinite ? clock : 0
        let k = floor(q)
        let t = q - k
        let loop = boundedInteger(selector.number("loopKnots", default: 0), max: 64)
        let current: UInt64
        let next: UInt64
        if loop >= 2 {
            let remainder = Int64(k.truncatingRemainder(dividingBy: Double(loop)))
            current = UInt64(remainder < 0 ? remainder + Int64(loop) : remainder)
            next = (current + 1) % UInt64(loop)
        } else {
            if let signed = Int64(exactly: k) {
                current = UInt64(bitPattern: signed)
            } else {
                // A keyframed phase can exceed Int64. Only the low 64 bits feed SplitMix64.
                let remainder = k.truncatingRemainder(dividingBy: 0x1p64)
                current = remainder < 0 ? 0 &- UInt64(-remainder) : UInt64(remainder)
            }
            next = current &+ 1
        }
        let h = t * t * (3 - 2 * t)
        let correlation = unit(selector.number("correlation", default: 0) / 100)
        seed = selector.seed
        knot = current
        self.next = next
        fraction = h
        self.correlation = correlation
        shared = correlation > 0 ? Self.noise(-1, seed: seed, knot: current, next: next, fraction: h) : 0
        lower = selector.number("minAmount", default: -100)
        upper = selector.number("maxAmount", default: 100)
        amount = min(max(selector.number("amount", default: 100) / 100, -1), 1)
    }

    func weight(at index: Int) -> Double {
        let noise: Double
        if correlation == 1 {
            noise = shared
        } else {
            let own = Self.noise(index, seed: seed, knot: knot, next: next, fraction: fraction)
            noise = own + (shared - own) * correlation
        }
        return (lower + (upper - lower) * ((noise + 1) * 0.5)) * amount / 100
    }

    private static func noise(_ index: Int, seed: UInt64, knot: UInt64, next: UInt64, fraction: Double) -> Double {
        let channel = seed ^ (UInt64(bitPattern: Int64(index)) &* 0x9e3779b97f4a7c15)
        var first = StableRandom(seed: channel ^ (knot &* 0xbf58476d1ce4e5b9))
        var second = StableRandom(seed: channel ^ (next &* 0xbf58476d1ce4e5b9))
        let a = first.signedUnit()
        return a + (second.signedUnit() - a) * fraction
    }
}

private struct TextSelectorCurve {
    let shape: TextSelectorShape
    let low: Double
    let high: Double
    let smoothness: Double
    let easeHigh: Double
    let easeLow: Double
    let amount: Double

    init(_ selector: SampledTextAnimator.Selector) {
        func number(_ name: String, default value: Double) -> Double {
            selector.number(name, default: value)
        }
        let start = number("start", default: 0) / 100
        let end = number("end", default: 100) / 100
        let offset = number("offset", default: 0) / 100
        low = min(start, end) + offset
        high = max(start, end) + offset
        smoothness = unit(number("smoothness", default: 100) / 100)
        easeHigh = min(max(number("easeHigh", default: 0) / 100, -1), 1)
        easeLow = min(max(number("easeLow", default: 0) / 100, -1), 1)
        amount = min(max(number("amount", default: 100) / 100, -1), 1)
        shape = selector.shape
    }

    func weight(at index: Int, count: Int) -> Double {
        let center = (Double(index) + 0.5) / Double(count)
        let span = high - low
        let ramp = span > 0 ? unit((center - low) / span) : (center >= low ? 1 : 0)
        let peak = 1 - abs(2 * ramp - 1)
        let raw: Double
        switch shape {
        case .square:
            if span <= 0 { return 0 }
            if smoothness == 0 {
                raw = center >= low && center < high ? 1 : 0
            } else {
                // A fully smooth edge covers the fractional part of the character's
                // unit cell. Shrinking the transition approaches a hard cutoff.
                let half = smoothness / (2 * Double(count))
                raw = unit((min(center + half, high) - max(center - half, low)) / (2 * half))
            }
        case .rampUp:
            raw = ramp
        case .rampDown:
            raw = 1 - ramp
        case .triangle:
            raw = peak
        case .round:
            let x = 2 * ramp - 1
            raw = max(0, 1 - x * x).squareRoot()
        case .smooth:
            raw = 0.5 - 0.5 * cos(2 * .pi * ramp)
        }
        if raw == 0 || raw == 1 || (easeLow == 0 && easeHigh == 0) { return raw * amount }
        // Map the normalized amount through a unit Bézier with independent
        // endpoint ease controls. Positive ease flattens the respective end.
        let first = Vec2(max(easeLow, 0) / 3, max(-easeLow, 0) / 3)
        let last = Vec2(1 - max(easeHigh, 0) / 3, 1 - max(-easeHigh, 0) / 3)
        let curve = Cubic(.zero, first, last, Vec2(repeating: 1))
        var lo = 0.0, hi = 1.0
        for _ in 0..<20 {
            let t = (lo + hi) * 0.5
            if curve.point(t).x < raw { lo = t } else { hi = t }
        }
        return curve.point((lo + hi) * 0.5).y * amount
    }
}

struct SelectorUnits {
    let graphemes: [Range<Int>]
    let nonspace: [Int]
    let words: [Int]
    let lines: [Int]
    let nonspaceCount: Int
    let wordCount: Int
    let lineCount: Int

    init(_ layout: TextLayout) {
        graphemes = layout.units.map(\.source)
        var nonspace = 0, wordCount = 0, line = 0
        var inWord = false
        var characterIndices: [Int] = [], wordIndices: [Int] = [], lineIndices: [Int] = []
        for unit in layout.units {
            // Animation counts runs of non-whitespace graphemes in source order. Editor word
            // selection still uses the system's linguistic boundaries in TextLayout.words.
            if unit.whitespace {
                characterIndices.append(-1)
                wordIndices.append(-1)
                inWord = false
            } else {
                characterIndices.append(nonspace)
                nonspace += 1
                if !inWord { wordCount += 1 }
                wordIndices.append(wordCount - 1)
                inWord = true
            }
            while line < layout.lines.count && layout.lines[line].range.upperBound <= unit.source.lowerBound { line += 1 }
            lineIndices.append(line < layout.lines.count && layout.lines[line].range.overlaps(unit.source) ? line : -1)
        }
        self.nonspace = characterIndices
        self.words = wordIndices
        self.lines = lineIndices
        nonspaceCount = nonspace
        self.wordCount = wordCount
        lineCount = layout.lines.count
    }

    func weights(for selectors: [SampledTextAnimator.Selector], into weights: inout [Double],
                 unitWeights: inout [Double]) {
        // With all selectors removed, the animator applies to the entire text.
        weights.removeAll(keepingCapacity: true)
        weights.append(contentsOf: repeatElement(selectors.isEmpty ? 1.0 : 0.0, count: graphemes.count))
        var seeded = false
        for selector in selectors {
            guard let curve = SelectorCurve(selector) else { continue }
            let count: Int
            let indices: [Int]?
            switch selector.unit {
            case .characters: count = graphemes.count; indices = nil
            case .charactersExcludingSpaces: count = nonspaceCount; indices = nonspace
            case .words: count = wordCount; indices = words
            case .lines: count = lineCount; indices = lines
            }
            unitWeights.removeAll(keepingCapacity: true)
            unitWeights.reserveCapacity(count)
            let sequence = selector.kindID == TextSelectorKind.sequence
            let reverse = sequence && selector.orderID == TextSequenceOrder.reverse
            for i in 0..<count {
                unitWeights.append(curve.weight(at: reverse ? count - 1 - i : i, count: count))
            }
            if sequence ? selector.orderID == TextSequenceOrder.seeded
                        : selector.kindID == TextSelectorKind.range && selector.randomizeOrder {
                var generator = StableRandom(seed: selector.seed)
                if count > 1 {
                    for last in stride(from: count - 1, through: 1, by: -1) {
                        unitWeights.swapAt(last, Int(generator.next() % UInt64(last + 1)))
                    }
                }
            }
            for i in weights.indices {
                let index = indices?[i] ?? i
                let weight = index >= 0 ? unitWeights[index] : 0
                weights[i] = seeded ? TextSelectorMode.combine(selector.modeID, weights[i], weight) : weight
            }
            seeded = true
        }
    }

    func interval(for range: Range<Int>) -> Range<Int> {
        let lo = index(containing: range.lowerBound)
        let hi = index(containing: range.upperBound - 1)
        return lo..<min(max(hi + 1, lo), graphemes.count)
    }

    private func index(containing offset: Int) -> Int {
        var lo = 0, hi = graphemes.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if graphemes[mid].upperBound <= offset { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }
}
