// OWNER: Library workstream (O1). Shorthand for writing recipes as values: these only build the
// ordinary selectors, properties and keyframes a person could make by hand. No recipe-specific logic.
import Foundation

extension TextRangeSelector {
    /// A sequence selector with its properties spelled out. `spread`, `amount`, `damping` and
    /// `bounces` are the selector's own properties (percent, percent, ratio, cycles).
    static func sequence(_ name: String, _ unit: TextSelectorUnit, anchor: String, duration: Double, offset: Double = 0,
                         spread: Double, response: String, order: String = TextSequenceOrder.forward, seed: Double? = nil,
                         damping: Double? = nil, bounces: Double? = nil, amount: Double? = nil, polarity: String? = nil,
                         mode: String = TextSelectorMode.add) -> TextRangeSelector {
        var properties: [String: AnimatedProperty] = ["spread": .number(spread)]
        if let seed { properties["randomSeed"] = .number(seed) }
        if let damping { properties["dampingRatio"] = .number(damping) }
        if let bounces { properties["cycles"] = .number(bounces) }
        if let amount { properties["amount"] = .number(amount) }
        return .sequence(name: name, unit: unit,
                         timing: TextSequenceTiming(anchorID: anchor, duration: MediaTime(seconds: duration), offset: MediaTime(seconds: offset)),
                         orderID: order, responseID: response, polarityID: polarity, modeID: mode, properties: properties)
    }

    /// An entrance: units start fully selected and come to rest, from the layer's in point.
    static func arrive(_ unit: TextSelectorUnit, over duration: Double, delay: Double = 0, spread: Double,
                       response: String, order: String = TextSequenceOrder.forward, seed: Double? = nil, damping: Double? = nil,
                       bounces: Double? = nil, amount: Double? = nil, mode: String = TextSelectorMode.add,
                       name: String = "Arrive") -> TextRangeSelector {
        sequence(name, unit, anchor: TextSequenceAnchor.layerIn, duration: duration, offset: delay, spread: spread, response: response,
                 order: order, seed: seed, damping: damping, bounces: bounces, amount: amount, polarity: TextSequencePolarity.reveal, mode: mode)
    }

    /// An exit: units start at rest and end fully selected on the layer's last frame. `early` moves
    /// the gesture's end that many seconds before the last frame.
    static func leave(_ unit: TextSelectorUnit, over duration: Double, early: Double = 0, spread: Double,
                      response: String, order: String = TextSequenceOrder.forward, seed: Double? = nil, damping: Double? = nil,
                      bounces: Double? = nil, amount: Double? = nil, mode: String = TextSelectorMode.add,
                      name: String = "Leave") -> TextRangeSelector {
        sequence(name, unit, anchor: TextSequenceAnchor.layerOut, duration: duration, offset: -early, spread: spread, response: response,
                 order: order, seed: seed, damping: damping, bounces: bounces, amount: amount, polarity: TextSequencePolarity.apply, mode: mode)
    }

    /// A range selector with its properties spelled out (percent of the text).
    static func range(_ name: String, _ unit: TextSelectorUnit, shape: TextSelectorShape, start: AnimatedProperty = .number(0),
                      end: AnimatedProperty = .number(100), offset: AnimatedProperty = .number(0), amount: Double? = nil,
                      smoothness: Double? = nil, easeHigh: Double? = nil, easeLow: Double? = nil,
                      mode: String = TextSelectorMode.add) -> TextRangeSelector {
        var selector = TextRangeSelector(name: name, unit: unit, shape: shape,
                                         properties: ["start": start, "end": end, "offset": offset])
        if let amount { selector.properties["amount"] = .number(amount) }
        if let smoothness { selector.properties["smoothness"] = .number(smoothness) }
        if let easeHigh { selector.properties["easeHigh"] = .number(easeHigh) }
        if let easeLow { selector.properties["easeLow"] = .number(easeLow) }
        selector.modeID = mode
        return selector
    }

    /// A wiggly selector with its properties spelled out.
    static func wiggle(_ name: String, _ unit: TextSelectorUnit, perSecond: Double, min: Double = -100, max: Double = 100,
                       amount: Double? = nil, correlation: Double = 0, phase: Double = 0, seed: Double, loopEvery: Double = 0,
                       mode: String = TextSelectorMode.add) -> TextRangeSelector {
        var properties: [String: AnimatedProperty] = [
            "wigglesPerSecond": .number(perSecond), "minAmount": .number(min), "maxAmount": .number(max),
            "correlation": .number(correlation), "temporalPhase": .number(phase), "randomSeed": .number(seed),
            "loopKnots": .number(loopEvery),
        ]
        if let amount { properties["amount"] = .number(amount) }
        return .wiggly(name: name, unit: unit, modeID: mode, properties: properties)
    }
}

extension TextRangeSelector {
    /// A copy combining by `mode`.
    func combining(_ mode: String) -> TextRangeSelector {
        var copy = self
        copy.modeID = mode
        return copy
    }

    /// A copy whose amount is `amount` (keyframed or not).
    func withAmount(_ amount: AnimatedProperty) -> TextRangeSelector {
        var copy = self
        copy.properties["amount"] = amount
        return copy
    }

    /// A copy with one property set to a constant.
    func with(_ id: String, _ value: Double) -> TextRangeSelector {
        var copy = self
        copy.properties[id] = .number(value)
        return copy
    }
}

extension AnimatedProperty {
    static func color(_ red: Double, _ green: Double, _ blue: Double, _ alpha: Double = 1) -> AnimatedProperty {
        AnimatedProperty(.color(RGBAColor(red: red, green: green, blue: blue, alpha: alpha)))
    }

    /// Keyframes in recipe time (seconds from 0). Each key is (time, value, how it leaves, how it arrives).
    static func keyed(_ keys: [RecipeKey]) -> AnimatedProperty {
        let frames = keys.map { key in
            Keyframe(time: MediaTime(seconds: key.time), value: key.value,
                     interpolationIn: key.easeIn == nil ? .linear : .bezier, interpolationOut: key.hold ? .hold : (key.easeOut == nil ? .linear : .bezier),
                     easeIn: [key.easeIn ?? TemporalEase()], easeOut: [key.easeOut ?? TemporalEase()])
        }
        return AnimatedProperty(keys.first?.value ?? .number(0), keyframes: frames)
    }
}

/// One keyframe of a recipe, in recipe seconds.
struct RecipeKey {
    var time: Double
    var value: PropertyValue
    /// Nil = linear into this key.
    var easeIn: TemporalEase?
    /// Nil = linear out of this key.
    var easeOut: TemporalEase?
    /// True holds this key's value until the next key.
    var hold = false

    init(_ time: Double, _ value: Double, in easeIn: TemporalEase? = nil, out easeOut: TemporalEase? = nil, hold: Bool = false) {
        self.time = time
        self.value = .number(value)
        self.easeIn = easeIn
        self.easeOut = easeOut
        self.hold = hold
    }

    init(_ time: Double, _ value: PropertyValue, in easeIn: TemporalEase? = nil, out easeOut: TemporalEase? = nil, hold: Bool = false) {
        self.time = time
        self.value = value
        self.easeIn = easeIn
        self.easeOut = easeOut
        self.hold = hold
    }
}

extension TemporalEase {
    /// Leaves or arrives at `speed` units per second, the handle reaching `influence` of the interval.
    static func ease(_ influence: Double, speed: Double = 0) -> TemporalEase { TemporalEase(influence: influence, speed: speed) }
}

extension EffectInstance {
    /// The Energy Halo (`stylize.energyHalo`, Render's), with the values a recipe sets.
    static func energyHalo(core: RGBAColor = .white, tint: RGBAColor, falloff: Double, radius: AnimatedProperty,
                           intensity: AnimatedProperty) -> EffectInstance {
        EffectInstance(typeID: "stylize.energyHalo", name: "Energy Halo", params: [
            "coreColor": AnimatedProperty(.color(core)), "tint": AnimatedProperty(.color(tint)),
            "falloff": .number(falloff), "radius": radius, "intensity": intensity,
        ])
    }
}

extension MediaTime {
    static func s(_ seconds: Double) -> MediaTime { MediaTime(seconds: seconds) }
}
