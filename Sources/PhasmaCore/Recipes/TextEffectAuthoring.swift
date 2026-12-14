// OWNER: Library workstream (T1). Shorthand for writing text effects as values: the parameter
// vocabulary every definition shares, reading sampled parameters, the timing arithmetic that keeps a
// fade or a second beat inside each unit's own window, and the curves. These only build the ordinary
// selectors and animators a person could make by hand; no effect-specific logic lives here.
import Foundation

// MARK: - What kind of motion a definition is

/// What a definition does over time. It fixes the anchor: an entrance runs from the layer's in point
/// and comes to rest on the plain text, an exit leaves from the plain text and ends on the layer's
/// last frame, an emphasis runs once from the in point (after its delay), a loop repeats for ever.
enum TextEffectMotion: String, Sendable, CaseIterable {
    case entrance, exit, emphasis, loop
}

/// One built-in text effect with what the library knows about it beyond its definition.
struct TextEffectEntry: Sendable {
    var definition: TextEffectDefinition
    var motion: TextEffectMotion
    /// True when an animator clips to its line (the clip tests look at these).
    var clips: Bool

    var id: String { definition.descriptor.id }
}

/// The browser's folders for text effects, in the order they are listed.
enum TextEffectFamily {
    static let entrances = "Entrances", exits = "Exits", emphasis = "Emphasis", loops = "Loops"
    static let focus = "Focus & Blur", mechanical = "Mechanical", glitch = "Glitch & Flicker"
    static let all = [entrances, exits, emphasis, loops, focus, mechanical, glitch]
}

extension TextEffectEntry {
    /// A definition with its descriptor spelled out. `build` receives the sampled parameters.
    static func make(_ id: String, _ name: String, family: String, motion: TextEffectMotion, clips: Bool = false,
                     summary: String, parameters: [PropertySpec],
                     build: @escaping @Sendable (TextEffectValues) -> [TextAnimator]) -> TextEffectEntry {
        let descriptor = EffectDescriptor(id: id, name: name, category: TextEffects.category, kind: .text, parameters: parameters,
                                          group: family, summary: summary)
        return TextEffectEntry(definition: TextEffectDefinition(descriptor: descriptor) { build(TextEffectValues($0)) },
                               motion: motion, clips: clips)
    }
}

// MARK: - The parameter vocabulary (one id, one meaning, everywhere)

extension PropertySpec {
    /// The whole gesture, first unit starting to last unit settled, in seconds.
    static func duration(_ seconds: Double) -> PropertySpec {
        .number("duration", "Duration", default: seconds, min: 0.05, max: 30, slider: 0.1...3, unit: .seconds)
    }
    /// The share of the gesture spent between the first and the last unit starting.
    static func stagger(_ percent: Double) -> PropertySpec {
        .number("stagger", "Stagger", default: percent, min: 0, max: 100, unit: .percent)
    }
    /// Seconds after the in point before the gesture starts.
    static func delay(_ seconds: Double) -> PropertySpec {
        .number("delay", "Delay", default: seconds, min: 0, max: 30, slider: 0...2, unit: .seconds)
    }
    /// How far the units travel, in ems of their own type.
    static func distance(_ em: Double, _ name: String = "Distance (em)") -> PropertySpec {
        .number("distanceEm", name, default: em, min: 0, max: 10, slider: 0...3)
    }
    /// The side the motion comes from (an entrance) or goes to (an exit).
    static func direction(_ choices: [String], _ index: Int) -> PropertySpec {
        .choice("direction", "Direction", choices, default: index)
    }
    static func rotation(_ degrees: Double, _ name: String = "Rotation") -> PropertySpec {
        .number("rotation", name, default: degrees, min: -1080, max: 1080, slider: -180...180, unit: .degrees)
    }
    static func scalePercent(_ percent: Double, _ name: String) -> PropertySpec {
        .number("scalePercent", name, default: percent, min: 0, max: 1000, slider: 0...300, unit: .percent)
    }
    static func blur(_ pixels: Double) -> PropertySpec {
        .number("blur", "Blur", default: pixels, min: 0, max: 200, slider: 0...40, unit: .pixels)
    }
    static func startOpacity(_ percent: Double) -> PropertySpec {
        .number("startOpacity", "Start Opacity", default: percent, min: 0, max: 100, unit: .percent)
    }
    static func endOpacity(_ percent: Double) -> PropertySpec {
        .number("endOpacity", "End Opacity", default: percent, min: 0, max: 100, unit: .percent)
    }
    /// Extra letter spacing in thousandths of an em.
    static func tracking(_ amount: Double, _ name: String) -> PropertySpec {
        .number("tracking", name, default: amount, min: -500, max: 3000, slider: -200...1200)
    }
    /// How far a landing passes its rest pose before settling: a true peak, percent of the travel.
    static func overshoot(_ percent: Double, _ name: String = "Overshoot") -> PropertySpec {
        .number("overshoot", name, default: percent, min: 0, max: 30, unit: .percent)
    }
    static func basedOn(_ index: Int) -> PropertySpec {
        .choice("basedOn", "Based On", TextUnits.choices, default: index)
    }
    static func order(_ index: Int) -> PropertySpec {
        .choice("order", "Order", ["Forward", "Reverse", "Random"], default: index)
    }
    static func seed(_ value: Double) -> PropertySpec {
        .number("seed", "Random Seed", default: value, min: 0, max: 10_000, slider: 0...100)
    }
    static func clipToLine(_ on: Bool) -> PropertySpec { .toggle("clipToLine", "Clip to Line", default: on) }
    /// One full cycle of a loop, in seconds.
    static func period(_ seconds: Double) -> PropertySpec {
        .number("period", "Period", default: seconds, min: 0.2, max: 30, slider: 0.4...8, unit: .seconds)
    }
    static func accent(_ color: RGBAColor) -> PropertySpec { .color("color", "Color", default: color) }
    /// New random values per second.
    static func rate(_ perSecond: Double) -> PropertySpec {
        .number("rate", "Rate (per second)", default: perSecond, min: 0.1, max: 30, slider: 0.25...24)
    }
    /// A bounce's height, percent of the fall.
    static func bounce(_ percent: Double) -> PropertySpec {
        .number("bounce", "Bounce", default: percent, min: 0, max: 60, unit: .percent)
    }
    /// The share of each unit's turn spent fading (0 = a hard cut).
    static func softness(_ percent: Double) -> PropertySpec {
        .number("softness", "Softness", default: percent, min: 0, max: 90, unit: .percent)
    }
    static func skew(_ amount: Double) -> PropertySpec { .number("skew", "Skew", default: amount, min: -70, max: 70) }
    /// How strong an effect without a distance is, percent.
    static func amount(_ percent: Double, _ name: String = "Amount") -> PropertySpec {
        .number("amount", name, default: percent, min: 0, max: 100, unit: .percent)
    }
}

/// Every parameter id a text effect may use, so one id means one thing across the library.
enum TextEffectVocabulary {
    static let ids: Set<String> = [
        "duration", "stagger", "delay", "distanceEm", "direction", "rotation", "scalePercent", "blur",
        "startOpacity", "endOpacity", "tracking", "overshoot", "basedOn", "order", "seed", "clipToLine", "period",
        "color", "rate", "bounce", "softness", "skew", "amount",
    ]
    /// Ids that say how the effect is organised rather than how it moves: listed after the others.
    static let structural: Set<String> = ["basedOn", "order", "seed", "clipToLine"]
}

// MARK: - Reading sampled parameters

/// What a text effect counts and turns about, from its Based On choice.
struct TextUnits: Sendable {
    static let choices = ["Characters", "Words", "Lines"]

    var unit: TextSelectorUnit
    var grouping: String
    /// The middle of the unit (its x-height middle), relative to its pivot, in ems: what it scales
    /// and turns about. A letter's pivot is its origin, so its middle is half a typical advance in.
    var centre: Vec2

    static func basedOn(_ index: Int) -> TextUnits {
        switch index {
        case 1: TextUnits(unit: .words, grouping: TextAnimatorGrouping.word, centre: Vec2(0, -0.35))
        case 2: TextUnits(unit: .lines, grouping: TextAnimatorGrouping.line, centre: Vec2(0, -0.35))
        default: TextUnits(unit: .charactersExcludingSpaces, grouping: TextAnimatorGrouping.character, centre: Vec2(0.28, -0.35))
        }
    }
}

/// An effect's sampled parameters, read defensively (a keyframe or an expression can produce any number).
struct TextEffectValues: Sendable {
    let values: [String: PropertyValue]

    init(_ values: [String: PropertyValue]) { self.values = values }

    func number(_ id: String, _ fallback: Double) -> Double {
        guard let value = values[id]?.number, value.isFinite else { return fallback }
        return value
    }

    func number(_ id: String, _ fallback: Double, in range: ClosedRange<Double>) -> Double {
        min(max(number(id, fallback), range.lowerBound), range.upperBound)
    }

    func choice(_ id: String, _ fallback: Int, of count: Int) -> Int {
        min(max(values[id]?.choice ?? fallback, 0), count - 1)
    }

    func flag(_ id: String, _ fallback: Bool) -> Bool { values[id]?.bool ?? fallback }

    func color(_ id: String, _ fallback: RGBAColor) -> RGBAColor { values[id]?.color ?? fallback }

    var duration: Double { number("duration", 0.6, in: 0.02...60) }
    var stagger: Double { number("stagger", 40, in: 0...100) }
    var delay: Double { number("delay", 0, in: 0...60) }
    var distance: Double { number("distanceEm", 1, in: 0...20) }
    var overshoot: Double { number("overshoot", 0, in: 0...30) / 100 }
    var period: Double { number("period", 2, in: 0.1...60) }
    var units: TextUnits { TextUnits.basedOn(choice("basedOn", 0, of: 3)) }
    var orderID: String {
        [TextSequenceOrder.forward, TextSequenceOrder.reverse, TextSequenceOrder.seeded][choice("order", 0, of: 3)]
    }
    var seed: Double { number("seed", 1, in: 0...10_000).rounded() }
    var clipID: String { flag("clipToLine", true) ? TextAnimatorClip.originalLine : TextAnimatorClip.none }

    /// The gesture an effect of this motion runs, from its timing parameters.
    func gesture(_ motion: TextEffectMotion, units: TextUnits? = nil, order: String? = nil) -> TextGesture {
        let units = units ?? self.units
        switch motion {
        case .entrance, .emphasis:
            return TextGesture(anchorID: TextSequenceAnchor.layerIn, duration: duration, offset: delay, spread: stagger,
                               unit: units.unit, orderID: order ?? orderID, seed: seed)
        case .exit:
            return TextGesture(anchorID: TextSequenceAnchor.layerOut, duration: duration, offset: 0, spread: stagger,
                               unit: units.unit, orderID: order ?? orderID, seed: seed)
        case .loop:
            // A `repeat` clock runs forwards then backwards: one period is two of its durations.
            return TextGesture(anchorID: TextSequenceAnchor.repeat, duration: period / 2, offset: 0, spread: stagger,
                               unit: units.unit, orderID: order ?? orderID, seed: seed)
        }
    }
}

// MARK: - Timing

/// A sequence clock: what the selectors of one gesture share.
struct TextGesture: Sendable {
    var anchorID: String
    /// Seconds.
    var duration: Double
    /// Seconds (an entrance's delay; negative ends an exit early).
    var offset: Double
    /// Percent: the selector's spread, which is exactly the Stagger parameter's meaning.
    var spread: Double
    var unit: TextSelectorUnit
    var orderID: String = TextSequenceOrder.forward
    var seed: Double = 0

    /// The same units, each moving only through the part of its own window from `from` to `to`
    /// (fractions of the window). With stagger `s` and duration `D`, every unit's window is `(1 − s)D`
    /// long and starts `sD · rank / (count − 1)` into the gesture; keeping `s'D' = sD` keeps the starts,
    /// so `D' = sD + (to − from)(1 − s)D`, `s' = sD / D'`, and the clock moves by `from` of a window
    /// (the `in` anchor) or ends `(1 − to)` of a window early (the `out` anchor). A fade that finishes
    /// before the travel settles, or a second beat after the first, stays on each unit whatever the
    /// count. (A single unit ignores stagger: its window is the whole gesture, so for one unit the
    /// part is approximate, still in order.)
    func window(_ from: Double, _ to: Double) -> TextGesture {
        let s = min(max(spread / 100, 0), 1), d = max(duration, 0.001)
        let w = (1 - s) * d
        let a = min(max(from, 0), 1), b = min(max(to, a), 1)
        var part = self
        part.duration = max(s * d + (b - a) * w, 0.001)
        part.spread = s >= 1 ? 100 : 100 * s * d / part.duration
        part.offset = anchorID == TextSequenceAnchor.layerOut ? offset - (1 - b) * w : offset + a * w
        return part
    }

    /// A sequence selector on this clock. `polarity` defaults to the anchor's: `reveal` for an
    /// entrance (units come to rest), `apply` otherwise.
    func selector(_ name: String, _ curve: TextCurve, polarity: String? = nil, mode: String = TextSelectorMode.add,
                  amount: Double? = nil) -> TextRangeSelector {
        var properties: [String: AnimatedProperty] = ["spread": .number(min(max(spread, 0), 100))]
        if orderID == TextSequenceOrder.seeded { properties["randomSeed"] = .number(seed) }
        if let amount { properties["amount"] = .number(min(max(amount, -100), 100)) }
        let response: String
        switch curve {
        case .named(let id):
            response = id
        case .bezier(let first, let second):
            response = TextSequenceResponse.customBezier
            properties["bezier1"] = AnimatedProperty(.vec2(first))
            properties["bezier2"] = AnimatedProperty(.vec2(second))
        }
        let timing = TextSequenceTiming(anchorID: anchorID, duration: MediaTime(seconds: max(duration, 0.001)),
                                        offset: MediaTime(seconds: offset))
        let polarity = polarity ?? (anchorID == TextSequenceAnchor.layerIn ? TextSequencePolarity.reveal : TextSequencePolarity.apply)
        return .sequence(name: name, unit: unit, timing: timing, orderID: orderID, responseID: response,
                         polarityID: polarity, modeID: mode, properties: properties)
    }
}

// MARK: - Curves

/// How one unit moves through its window.
enum TextCurve: Sendable {
    case named(String)
    /// A CSS-style cubic Bézier from (0, 0) to (1, 1) through two handles.
    case bezier(Vec2, Vec2)

    /// The library's arrival: fast away, decelerating hard into the pose (`outQuart`: 96% there at
    /// 55% of the window, still by its last two frames).
    static let arrive = TextCurve.named(TextSequenceResponse.outQuart)
    /// A long, very soft settle for spacing and focus, where the last few percent should glide.
    static let glide = TextCurve.named(TextSequenceResponse.outExpo)
    /// A fade: quick to reveal, gentle into full.
    static let fade = TextCurve.named(TextSequenceResponse.outCubic)
    /// A departure: leaves slowly, accelerates away.
    static let depart = TextCurve.named(TextSequenceResponse.inCubic)
    static let departHard = TextCurve.named(TextSequenceResponse.inQuart)
    /// A fade out: holds, then drops.
    static let fadeOut = TextCurve.named(TextSequenceResponse.inCubic)
    /// Smooth both ways: for bands and breaths, where a unit leaves and returns.
    static let swell = TextCurve.named(TextSequenceResponse.inOutCubic)
    static let linear = TextCurve.named(TextSequenceResponse.linear)
    /// Free fall: y = u² (handles (1/3, 0), (2/3, 1/3) make the Bézier exactly quadratic).
    static let gravity = TextCurve.bezier(Vec2(1.0 / 3, 0), Vec2(2.0 / 3, 1.0 / 3))
    /// Rising against gravity: y = 1 − (1 − u)².
    static let rebound = TextCurve.bezier(Vec2(1.0 / 3, 2.0 / 3), Vec2(2.0 / 3, 1))

    /// A landing that passes the pose by exactly `overshoot` (a fraction) and settles: handles
    /// (0.2, y₁) and (0, 1). With the second handle at height 1, `B_y − 1 = 3w²(1 − w)y₁ − 3w² + 2w³`
    /// (w = 1 − q) peaks at `w* = (2y₁ − 2)/(3y₁ − 2)` whatever the handles' x, so y₁ is solved
    /// from the peak in closed form (bisection on a monotone function). The peak comes at about a
    /// quarter of the window and the settle is quadratic, so the last frames are still. 0 is a plain,
    /// steep ease-out, and dragging the overshoot up from 0 changes the motion continuously.
    static func arrive(overshoot: Double) -> TextCurve {
        .bezier(Vec2(0.2, landingHandle(forOvershoot: overshoot)), Vec2(0, 1))
    }

    /// The departure mirroring `arrive(overshoot:)` in time: it first moves back by exactly
    /// `anticipation` (a fraction), then accelerates away. Handles (1, 0) and (0.8, 1 − y₁).
    static func depart(anticipation: Double) -> TextCurve {
        .bezier(Vec2(1, 0), Vec2(0.8, 1 - landingHandle(forOvershoot: anticipation)))
    }

    /// y₁ for a peak of `overshoot` (clamped to 0…0.5) with the second handle at height 1.
    static func landingHandle(forOvershoot overshoot: Double) -> Double {
        let m = overshoot.isFinite ? min(max(overshoot, 0), 0.5) : 0
        guard m > 0 else { return 1 }
        func peak(_ y: Double) -> Double {
            let w = (2 * y - 2) / (3 * y - 2)
            return 3 * w * w * (1 - w) * y - 3 * w * w + 2 * w * w * w
        }
        var lo = 1.0, hi = 5.0
        for _ in 0..<48 {
            let y = (lo + hi) / 2
            if peak(y) < m { lo = y } else { hi = y }
        }
        return (lo + hi) / 2
    }
}

// MARK: - Animators

extension TextAnimator {
    /// An animator whose properties are constants, as a text effect's must be.
    static func effect(_ name: String, _ selectors: [TextRangeSelector], grouping: String = TextAnimatorGrouping.character,
                       clip: String = TextAnimatorClip.none, _ properties: [String: PropertyValue]) -> TextAnimator {
        TextAnimator(name: name, selectors: selectors, groupingID: grouping, clipID: clip,
                     properties: properties.mapValues { AnimatedProperty($0) })
    }
}

extension TextRangeSelector {
    /// A selector whose weight is `amount` (percent) for every unit: a manual sequence held at its end.
    static func constant(_ name: String, _ unit: TextSelectorUnit, amount: Double, mode: String) -> TextRangeSelector {
        .sequence(name: name, unit: unit, timing: TextSequenceTiming(anchorID: TextSequenceAnchor.manual, duration: MediaTime(seconds: 1)),
                  responseID: TextSequenceResponse.linear, polarityID: TextSequencePolarity.apply, modeID: mode,
                  properties: ["progress": .number(100), "spread": .number(0), "amount": .number(min(max(amount, -100), 100))])
    }

    /// A frozen wiggly selector: a fixed random amount per unit in `low`…`high` percent.
    static func scatter(_ name: String, _ unit: TextSelectorUnit, seed: Double, low: Double = -100, high: Double = 100,
                        mode: String = TextSelectorMode.intersect) -> TextRangeSelector {
        .wiggly(name: name, unit: unit, modeID: mode, properties: [
            "wigglesPerSecond": .number(0), "minAmount": .number(low), "maxAmount": .number(high), "randomSeed": .number(seed),
        ])
    }

    /// A looping wiggly selector: `rate` new values per second, repeating every `period` seconds
    /// exactly (the rate is rounded so a whole number of wiggles, 2…64, fits the period).
    static func wiggle(_ name: String, _ unit: TextSelectorUnit, rate: Double, period: Double, seed: Double,
                       low: Double = -100, high: Double = 100, correlation: Double = 0,
                       mode: String = TextSelectorMode.add) -> TextRangeSelector {
        let knots = min(max((rate * period).rounded(), 2), 64)
        return .wiggly(name: name, unit: unit, modeID: mode, properties: [
            "wigglesPerSecond": .number(knots / max(period, 0.001)), "minAmount": .number(low), "maxAmount": .number(high),
            "correlation": .number(correlation), "randomSeed": .number(seed), "loopKnots": .number(knots),
        ])
    }
}

extension Vec2 {
    /// The unit vector for a Direction choice listed as left, right, below, above (where the
    /// motion comes from, or goes to). Screen y is down.
    static func side(_ index: Int) -> Vec2 {
        [Vec2(-1, 0), Vec2(1, 0), Vec2(0, 1), Vec2(0, -1)][Swift.min(Swift.max(index, 0), 3)]
    }
}
