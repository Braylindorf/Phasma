// OWNER: Library workstream (T1). Emphasis (runs once from the in point, after its Delay) and Loops
// (repeat for ever, seamlessly).
//
// A *bump* (a unit leaves its pose and comes back) is two selectors on parts of the same window:
// the first rises 0 → 1, the second, subtracted, rises over the rest, so the weight goes 0 → 1 → 0
// smoothly and is exactly 0 outside the window.
//
// Loops run on `repeat` clocks (forwards, then backwards: one period is two durations) or looping
// wiggly selectors (a whole number of wiggles per period). Every clock in a loop divides its
// period, so value and velocity agree at the seam.
import Foundation

enum EmphasisEffects {
    static let all: [TextEffectEntry] = [highlight, punch, ripple, shake]

    static let family = TextEffectFamily.emphasis

    /// 0 → 1 → 0 within each unit's window, peaking at `peak` of it.
    static func bump(_ gesture: TextGesture, peak: Double, up: TextCurve = .swell, down: TextCurve = .swell) -> [TextRangeSelector] {
        [gesture.window(0, peak).selector("Rise", up, polarity: TextSequencePolarity.apply),
         gesture.window(peak, 1).selector("Return", down, polarity: TextSequencePolarity.apply, mode: TextSelectorMode.subtract)]
    }

    /// Read-along timing: a long gesture on purpose (1.2 s); the colour stays (it is the point).
    static let highlight = TextEffectEntry.make(
        "text.emphasis.highlight", "Highlight", family: family, motion: .emphasis,
        summary: "Words take an accent colour one after another, as if read aloud, and keep it.",
        parameters: [.duration(1.2), .accent(RGBAColor(red: 1, green: 0.74, blue: 0.24)), .stagger(80), .delay(0), .basedOn(1)]) { v in
            let units = v.units, gesture = v.gesture(.emphasis)
            return [.effect("Highlight", [gesture.selector("Light", .fade, polarity: TextSequencePolarity.apply)], grouping: units.grouping,
                            ["fillColor": .color(v.color("color", RGBAColor(red: 1, green: 0.74, blue: 0.24)))])]
        }

    static let punch = TextEffectEntry.make(
        "text.emphasis.punch", "Punch", family: family, motion: .emphasis,
        summary: "Each word swells and lifts in turn, then settles back into the line.",
        parameters: [.duration(0.8), .scalePercent(125, "Peak Scale"), .stagger(55), .delay(0), .basedOn(1)]) { v in
            let units = v.units, gesture = v.gesture(.emphasis)
            let scale = v.number("scalePercent", 125, in: 0...1000)
            return [.effect("Punch", bump(gesture, peak: 0.3, up: .named(TextSequenceResponse.outCubic)), grouping: units.grouping,
                            ["scale": .vec2(Vec2(scale, scale)), "anchorPointEm": .vec2(units.centre),
                             "positionEm": .vec2(Vec2(0, -0.04 * (scale - 100) / 25))])]
        }

    static let ripple = TextEffectEntry.make(
        "text.emphasis.ripple", "Ripple", family: family, motion: .emphasis,
        summary: "A single wave runs along the line, lifting each letter as it passes.",
        parameters: [.duration(0.9), .distance(0.3, "Height (em)"), .stagger(70), .delay(0), .basedOn(0)]) { v in
            let units = v.units, gesture = v.gesture(.emphasis)
            return [.effect("Ripple", bump(gesture, peak: 0.45), grouping: units.grouping, ["positionEm": .vec2(Vec2(0, -v.distance))])]
        }

    /// A damped shake from sequences alone: a spring (oscillating about 1) minus a knock that reaches 1
    /// within the first eighth of the window leaves an oscillation about 0 that decays to exactly 0 by
    /// the window's end, so the text is at rest after it (and held frames stay free).
    static let shake = TextEffectEntry.make(
        "text.emphasis.shake", "Shake", family: family, motion: .emphasis,
        summary: "A short, sharp shake that dies away, as if the text were knocked.",
        parameters: [.duration(0.6), .distance(0.12), .rotation(4), .stagger(15), .delay(0), .basedOn(1)]) { v in
            let units = v.units, gesture = v.gesture(.emphasis)
            var spring = gesture.selector("Shake", .named(TextSequenceResponse.spring), polarity: TextSequencePolarity.apply)
            spring.properties["dampingRatio"] = .number(0.16)
            spring.properties["cycles"] = .number(3.2)
            let settle = gesture.window(0, 0.12).selector("Knock", .fade, polarity: TextSequencePolarity.apply, mode: TextSelectorMode.subtract)
            return [.effect("Shake", [spring, settle], grouping: units.grouping,
                            ["positionEm": .vec2(Vec2(v.distance, 0)), "rotation": .number(v.number("rotation", 4)),
                             "anchorPointEm": .vec2(units.centre)])]
        }
}

enum LoopEffects {
    static let all: [TextEffectEntry] = [wave, pulse, sway, jitter, float, relay]

    static let family = TextEffectFamily.loops

    /// A crest that runs forwards along the line and comes back as a trough: two `repeat` fronts a
    /// window apart, the later one subtracted. On the forward sweep the leading front is ahead (up);
    /// on the way back it falls first (down); at the ends the crest turns into the trough smoothly,
    /// as a wave reflects from a fixed end.
    static let wave = TextEffectEntry.make(
        "text.loop.wave", "Wave", family: family, motion: .loop,
        summary: "A smooth swell runs along the line and reflects back as a dip, for ever.",
        parameters: [.period(2.4), .distance(0.22, "Height (em)"), .stagger(75), .basedOn(0)]) { v in
            let units = v.units
            let lead = v.gesture(.loop)
            var tail = lead
            tail.offset = (1 - lead.spread / 100) * lead.duration
            return [.effect("Wave", [lead.selector("Lead", .swell), tail.selector("Tail", .swell, mode: TextSelectorMode.subtract)],
                            grouping: units.grouping, ["positionEm": .vec2(Vec2(0, -v.distance))])]
        }

    static let pulse = TextEffectEntry.make(
        "text.loop.pulse", "Pulse", family: family, motion: .loop,
        summary: "Words swell and relax about their centres in a steady breath, a little out of step.",
        parameters: [.period(1.6), .scalePercent(108, "Peak Scale"), .stagger(15), .basedOn(1)]) { v in
            let units = v.units, gesture = v.gesture(.loop)
            let scale = v.number("scalePercent", 108, in: 0...1000)
            return [.effect("Pulse", [gesture.selector("Breath", .swell)], grouping: units.grouping,
                            ["scale": .vec2(Vec2(scale, scale)), "anchorPointEm": .vec2(units.centre)])]
        }

    /// A pendulum: a `repeat` swell less a constant half, so the weight swings −½ … ½ and the
    /// rotation (twice the parameter) swings ± the parameter about the unit's baseline middle.
    static let sway = TextEffectEntry.make(
        "text.loop.sway", "Sway", family: family, motion: .loop,
        summary: "Words rock gently on their baselines like signs in a breeze, each a beat behind the last.",
        parameters: [.period(2.4), .rotation(6, "Angle"), .stagger(40), .basedOn(1)]) { v in
            let units = v.units, gesture = v.gesture(.loop)
            return [.effect("Sway", [gesture.selector("Swing", .swell), .constant("Centre", units.unit, amount: -50, mode: TextSelectorMode.add)],
                            grouping: units.grouping, ["rotation": .number(2 * v.number("rotation", 6))])]
        }

    static let jitter = TextEffectEntry.make(
        "text.loop.jitter", "Jitter", family: family, motion: .loop,
        summary: "Each letter trembles on its own, like cut paper in a draught.",
        parameters: [.period(2), .distance(0.025), .rotation(5), .rate(8), .seed(4), .basedOn(0)]) { v in
            let units = v.units
            let wiggle = TextRangeSelector.wiggle("Tremor", units.unit, rate: v.number("rate", 8, in: 0.1...30), period: v.period, seed: v.seed)
            return [.effect("Tremor", [wiggle], grouping: units.grouping,
                            ["positionEm": .vec2(Vec2(v.distance, v.distance * 1.4)), "rotation": .number(v.number("rotation", 5)),
                             "anchorPointEm": .vec2(units.centre)])]
        }

    static let float = TextEffectEntry.make(
        "text.loop.float", "Float", family: family, motion: .loop,
        summary: "Words drift slowly and independently, like type resting on water.",
        parameters: [.period(4), .distance(0.07), .rotation(2), .rate(0.75), .seed(9), .basedOn(1)]) { v in
            let units = v.units
            let rate = v.number("rate", 0.75, in: 0.1...30)
            let drift = TextRangeSelector.wiggle("Drift", units.unit, rate: rate, period: v.period, seed: v.seed)
            let tilt = TextRangeSelector.wiggle("Tilt", units.unit, rate: rate, period: v.period, seed: v.seed + 31)
            return [
                .effect("Drift", [drift], grouping: units.grouping, ["positionEm": .vec2(Vec2(v.distance * 0.4, v.distance))]),
                .effect("Tilt", [tilt], grouping: units.grouping, ["rotation": .number(v.number("rotation", 2)), "anchorPointEm": .vec2(units.centre)]),
            ]
        }

    /// A band that only travels forwards: a leading `repeat` front times one minus a trailing front
    /// a window later (`intersect`). On the backward sweep the leading front falls while the trailing
    /// one is still full, so nothing shows: the accent runs to the end, rests, and starts again.
    static let relay = TextEffectEntry.make(
        "text.loop.relay", "Relay", family: family, motion: .loop,
        summary: "An accent — a colour, a lift and a slight swell — runs from word to word, rests, and runs again.",
        parameters: [.period(3), .accent(RGBAColor(red: 1, green: 0.5, blue: 0.25)), .scalePercent(104, "Peak Scale"), .stagger(70), .basedOn(1)]) { v in
            let units = v.units
            let lead = v.gesture(.loop)
            var tail = lead
            tail.offset = (1 - lead.spread / 100) * lead.duration * 1.1
            let scale = v.number("scalePercent", 104, in: 0...1000)
            return [.effect("Accent", [lead.selector("Lead", .swell),
                                       tail.selector("Tail", .swell, polarity: TextSequencePolarity.reveal, mode: TextSelectorMode.intersect)],
                            grouping: units.grouping,
                            ["fillColor": .color(v.color("color", RGBAColor(red: 1, green: 0.5, blue: 0.25))),
                             "scale": .vec2(Vec2(scale, scale)), "anchorPointEm": .vec2(units.centre), "positionEm": .vec2(Vec2(0, -0.06))])]
        }
}

enum GlitchEffects {
    static let all: [TextEffectEntry] = [flickerOn, flicker, scatter, faultWindow]

    static let family = TextEffectFamily.glitch

    /// Hard steps only, so the rest pose is exact and held frames stay free: each letter switches on
    /// at its own seeded moment, and two seeded dips (a step down and a step back up a few frames
    /// later) make some letters stutter after they light.
    static let flickerOn = TextEffectEntry.make(
        "text.glitch.flickerOn", "Flicker On", family: family, motion: .entrance,
        summary: "Letters stutter on like a sign warming up, some catching twice before they hold.",
        parameters: [.duration(0.8), .amount(85, "Flicker Depth"), .seed(5), .basedOn(0)]) { v in
            let units = v.units, d = v.duration, seed = v.seed, depth = v.number("amount", 85, in: 0...100)
            func steps(_ name: String, from: Double, over: Double, seed: Double, polarity: String, mode: String, amount: Double? = nil) -> TextRangeSelector {
                TextGesture(anchorID: TextSequenceAnchor.layerIn, duration: over, offset: v.delay + from, spread: 100, unit: units.unit,
                            orderID: TextSequenceOrder.seeded, seed: seed)
                    .selector(name, .linear, polarity: polarity, mode: mode, amount: amount)
            }
            let frame = 1.0 / 30
            return [.effect("Flicker On", [
                steps("Light", from: 0, over: d * 0.7, seed: seed, polarity: TextSequencePolarity.reveal, mode: TextSelectorMode.add),
                steps("Dip", from: d * 0.15, over: d * 0.7, seed: seed + 1, polarity: TextSequencePolarity.apply, mode: TextSelectorMode.add, amount: depth),
                steps("Recover", from: d * 0.15 + 2 * frame, over: d * 0.7, seed: seed + 1, polarity: TextSequencePolarity.apply,
                      mode: TextSelectorMode.subtract, amount: depth),
                steps("Dip", from: d * 0.3 - frame, over: d * 0.7, seed: seed + 2, polarity: TextSequencePolarity.apply, mode: TextSelectorMode.add, amount: depth * 0.7),
                steps("Recover", from: d * 0.3 + frame, over: d * 0.7, seed: seed + 2, polarity: TextSequencePolarity.apply,
                      mode: TextSelectorMode.subtract, amount: depth * 0.7),
            ], grouping: units.grouping, ["opacity": .number(0)])]
        }

    /// A fast wiggle gated by a slow one (`intersect`): letters dim in bursts, not constantly.
    static let flicker = TextEffectEntry.make(
        "text.glitch.flicker", "Flicker", family: family, motion: .loop,
        summary: "Letters dim and catch in random bursts, like a tired neon sign.",
        parameters: [.period(3), .amount(70, "Flicker Depth"), .rate(14), .seed(31), .basedOn(0)]) { v in
            let units = v.units, period = v.period
            let fast = TextRangeSelector.wiggle("Flicker", units.unit, rate: v.number("rate", 14, in: 0.1...30), period: period, seed: v.seed,
                                                low: 0, high: 100)
            let gate = TextRangeSelector.wiggle("Bursts", units.unit, rate: 2, period: period, seed: v.seed + 7, low: -100, high: 100,
                                                correlation: 40, mode: TextSelectorMode.intersect)
            return [.effect("Flicker", [fast, gate], grouping: units.grouping, ["opacity": .number(100 - v.number("amount", 70, in: 0...100))])]
        }

    /// Three short jolts in each letter's window add up to its full travel; a frozen wiggly selector
    /// gives every letter its own direction and distance. Gone on the third.
    static let scatter = TextEffectEntry.make(
        "text.glitch.scatter", "Scatter Cut", family: family, motion: .exit,
        summary: "Letters jolt sideways in three sharp bursts, each a different distance and direction, and are gone on the third.",
        parameters: [.duration(0.5), .stagger(30), .distance(2.4), .seed(3)]) { v in
            let units = TextUnits.basedOn(0)
            let gesture = v.gesture(.exit, units: units, order: TextSequenceOrder.seeded)
            let jolt = TextCurve.named(TextSequenceResponse.outExpo)
            return [
                .effect("Scatter", [
                    gesture.window(0, 0.14).selector("Burst 1", jolt, amount: 14),
                    gesture.window(0.42, 0.56).selector("Burst 2", jolt, amount: 22),
                    gesture.window(0.86, 1).selector("Burst 3", jolt, amount: 64),
                    .scatter("Direction", units.unit, seed: v.seed + 18),
                ], ["positionEm": .vec2(Vec2(v.distance, 0))]),
                .effect("Cut", [gesture.window(0.86, 1).selector("Cut", .named(TextSequenceResponse.outCubic))], ["opacity": .number(0)]),
            ]
        }

    /// A forward-only band (see Relay) times a fast looping jitter.
    static let faultWindow = TextEffectEntry.make(
        "text.glitch.faultWindow", "Fault Window", family: family, motion: .loop,
        summary: "A narrow window of interference runs along a still line, letters inside it jittering out of shape.",
        parameters: [.period(2.4), .distance(0.35), .rate(20), .stagger(80), .seed(17)]) { v in
            let units = TextUnits.basedOn(0)
            let lead = v.gesture(.loop, units: units, order: TextSequenceOrder.forward)
            var tail = lead
            tail.offset = (1 - lead.spread / 100) * lead.duration * 1.1
            let jitter = TextRangeSelector.wiggle("Jitter", units.unit, rate: v.number("rate", 20, in: 0.1...30), period: v.period, seed: v.seed,
                                                  mode: TextSelectorMode.intersect)
            return [.effect("Interference", [
                lead.selector("Band Lead", .swell),
                tail.selector("Band Tail", .swell, polarity: TextSequencePolarity.reveal, mode: TextSelectorMode.intersect),
                jitter,
            ], ["positionEm": .vec2(Vec2(v.distance, v.distance * 0.25)), "scale": .vec2(Vec2(100, 165)), "skew": .number(18)])]
        }
}
