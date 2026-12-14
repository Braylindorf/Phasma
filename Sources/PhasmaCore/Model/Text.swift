// OWNER: lead (contract). PhasmaVector lays text out and applies animators; the types are fixed here.
import Foundation

public enum TextJustification: String, Codable, Sendable, CaseIterable {
    case left, center, right
    /// Box text only: every line but the last stretched to the box, the last one aligned as named.
    case justifyLastLeft, justifyLastCenter, justifyLastRight, justifyAll
}

/// How a run of characters looks.
public struct TextStyle: Hashable, Codable, Sendable {
    /// The font's PostScript name ("HelveticaNeue-Bold"). A missing font falls back to the system
    /// font and the layer reports it.
    public var fontName: String
    /// In pixels of the layer.
    public var fontSize: Double
    /// Nil = no fill.
    public var fillColor: RGBAColor?
    /// Nil = no stroke.
    public var strokeColor: RGBAColor?
    public var strokeWidth: Double
    /// True draws the stroke on top of the fill; false draws the fill on top of the stroke.
    public var strokeOverFill: Bool
    /// Extra space between characters in thousandths of an em.
    public var tracking: Double
    /// Line spacing in pixels; nil = the font's own (120% of the size).
    public var leading: Double?
    /// Pixels above (positive) the baseline.
    public var baselineShift: Double
    /// Percent.
    public var horizontalScale: Double
    public var verticalScale: Double
    public var allCaps: Bool
    public var fauxBold: Bool
    public var fauxItalic: Bool

    public init(fontName: String = "HelveticaNeue", fontSize: Double = 72, fillColor: RGBAColor? = .white,
                strokeColor: RGBAColor? = nil, strokeWidth: Double = 0, strokeOverFill: Bool = false, tracking: Double = 0,
                leading: Double? = nil, baselineShift: Double = 0, horizontalScale: Double = 100, verticalScale: Double = 100,
                allCaps: Bool = false, fauxBold: Bool = false, fauxItalic: Bool = false) {
        self.fontName = fontName
        self.fontSize = fontSize
        self.fillColor = fillColor
        self.strokeColor = strokeColor
        self.strokeWidth = strokeWidth
        self.strokeOverFill = strokeOverFill
        self.tracking = tracking
        self.leading = leading
        self.baselineShift = baselineShift
        self.horizontalScale = horizontalScale
        self.verticalScale = verticalScale
        self.allCaps = allCaps
        self.fauxBold = fauxBold
        self.fauxItalic = fauxItalic
    }
}

/// A style that applies to part of the text.
public struct TextStyleRun: Hashable, Codable, Sendable {
    /// The first UTF-16 unit of the run in `TextDocument.text`.
    public var location: Int
    /// How many UTF-16 units it covers.
    public var length: Int
    public var style: TextStyle

    public init(location: Int, length: Int, style: TextStyle) {
        self.location = location
        self.length = length
        self.style = style
    }
}

/// A text layer's Source Text: the characters and how they are set. It is one property value, so the
/// words themselves can be keyframed (they hold between keyframes) and driven by expressions.
///
/// The text's origin is the layer's (0, 0): for point text that is the start of the first baseline
/// (left, centre or right end by justification); for box text it is the box's top-left corner.
public struct TextDocument: Hashable, Codable, Sendable {
    public var text: String
    /// The style of everything no run covers.
    public var style: TextStyle
    /// Per-range overrides, sorted by location, not overlapping.
    public var runs: [TextStyleRun]
    public var justification: TextJustification
    /// Nil = point text (lines break only at returns). Otherwise the box the text wraps in, in pixels.
    public var boxSize: Vec2?

    public init(text: String = "", style: TextStyle = TextStyle(), runs: [TextStyleRun] = [],
                justification: TextJustification = .left, boxSize: Vec2? = nil) {
        self.text = text
        self.style = style
        self.runs = runs
        self.justification = justification
        self.boxSize = boxSize
    }
}

// MARK: - Animators

/// What a range selector counts.
public enum TextSelectorUnit: String, Codable, Sendable, CaseIterable {
    /// One per extended grapheme cluster (what a person calls a character), spaces included.
    case characters
    case charactersExcludingSpaces
    case words
    case lines
}

public enum TextSelectorShape: String, Codable, Sendable, CaseIterable {
    case square, rampUp, rampDown, triangle, round, smooth
}

/// Stable ids for the choices a selector and an animator store as strings. They are strings, not
/// enums, so an id this version doesn't know (a newer file) is kept and written back unchanged.
/// Anything that reads an id it doesn't know treats the selector as unsupported (see `TextRangeSelector`).
public enum TextSelectorKind {
    /// After Effects' Range Selector: start, end, offset, shape. The only kind before Round 5.
    public static let range = "range"
    /// Units arrive (or leave) one after another over a stretch of time: see `TextSequenceTiming`
    /// and `TextSequenceMath`.
    public static let sequence = "sequence"
    /// Seeded noise per unit over layer time: see `TextRangeSelector.wigglySpecs`.
    public static let wiggly = "wiggly"
    public static let all = [range, sequence, wiggly]
}

/// How a selector's weight combines with the weight of the selectors before it in the same animator.
/// With accumulator `a` and this selector's weight `b` (both signed fractions, 1 = 100%):
/// `add` a + b, `subtract` a − b, `intersect` a · b, `min`, `max`, `difference` |a − b|.
/// The first supported selector seeds the accumulator with its own weight whatever its mode.
/// Nothing is clamped while combining or afterwards: two 75% selectors move a glyph 150% of the
/// animator's position. Only a property's own physical limits clamp (opacity 0…1, blur ≥ 0).
public enum TextSelectorMode {
    public static let add = "add", subtract = "subtract", intersect = "intersect"
    public static let min = "min", max = "max", difference = "difference"
    public static let all = [add, subtract, intersect, min, max, difference]

    /// The combination itself. An id this version doesn't know combines as `add`.
    public static func combine(_ id: String, _ a: Double, _ b: Double) -> Double {
        switch id {
        case subtract: a - b
        case intersect: a * b
        case min: Swift.min(a, b)
        case max: Swift.max(a, b)
        case difference: abs(a - b)
        default: a + b
        }
    }
}

/// The order a sequence selector visits its units in. `forward` is logical (source) order, also for
/// right-to-left text; `reverse` is the opposite; `seeded` is a Fisher–Yates shuffle of the forward
/// order seeded by the selector's `randomSeed` (the same shuffle a range selector's
/// `randomizeOrder` uses).
public enum TextSequenceOrder {
    public static let forward = "forward", reverse = "reverse", seeded = "seeded"
    public static let all = [forward, reverse, seeded]
}

/// How one unit moves through its own window of a sequence: see `TextSequenceMath.response`.
public enum TextSequenceResponse {
    public static let linear = "linear", ease = "ease", spring = "spring"
    /// Round 5B: the curves motion designers reach for. `out…` starts fast and settles (an arrival),
    /// `in…` starts slow and leaves fast (a departure), `inOut…` both. `outBack` passes the end pose by
    /// the selector's `overshoot` and comes back once. `customBezier` is a cubic Bézier from (0, 0) to
    /// (1, 1) through the selector's `bezier1` and `bezier2` (CSS `cubic-bezier`).
    public static let inCubic = "inCubic", inQuart = "inQuart", inExpo = "inExpo"
    public static let outCubic = "outCubic", outQuart = "outQuart", outExpo = "outExpo"
    public static let inOutCubic = "inOutCubic", inOutQuart = "inOutQuart", inOutExpo = "inOutExpo"
    public static let outBack = "outBack", customBezier = "customBezier"
    public static let all = [linear, ease, spring, inCubic, inQuart, inExpo, outCubic, outQuart, outExpo,
                             inOutCubic, inOutQuart, inOutExpo, outBack, customBezier]
}

/// Which way a sequence runs. `reveal`: units start fully selected (the animator's values applied:
/// displaced, transparent, blurred) and come to rest as the sequence passes: an entrance. `apply`:
/// units start at rest and end fully selected: an exit. Changing a selector's anchor never changes
/// its polarity.
public enum TextSequencePolarity {
    public static let reveal = "reveal", apply = "apply"
    public static let all = [reveal, apply]
}

/// What a sequence selector's clock is tied to.
public enum TextSequenceAnchor {
    /// Starts at the layer's in point (plus `offset`). Trimming the in point moves it.
    public static let layerIn = "in"
    /// Ends on the layer's last visible frame (plus `offset`). Trimming the out point moves it.
    public static let layerOut = "out"
    /// Starts at layer time `offset`: it moves with the layer and a trim uncovers a different part.
    public static let layerTime = "layerTime"
    /// As `layerTime`, running forwards then backwards for ever; one full period is twice `duration`.
    public static let `repeat` = "repeat"
    /// No clock: the selector's `progress` property (0…100%) is the progress. Keyframe it.
    public static let manual = "manual"
    public static let all = [layerIn, layerOut, layerTime, `repeat`, manual]
}

/// A sequence selector's clock: how long the whole gesture lasts (first unit starting to last unit
/// settled) and where it sits. Plain stored values in ticks, edited as time fields: not animated
/// properties. `TextSequenceMath.progress` turns them into the gesture's progress at a layer time.
public struct TextSequenceTiming: Hashable, Codable, Sendable {
    /// A `TextSequenceAnchor` id.
    public var anchorID: String
    /// At least one tick. Shortened to the layer's visible length for the `in` and `out` anchors.
    public var duration: MediaTime
    /// Signed. Delays (positive) or advances the whole gesture; for `layerTime` and `repeat` it is
    /// the layer time the gesture starts at.
    public var offset: MediaTime

    public init(anchorID: String = TextSequenceAnchor.layerIn, duration: MediaTime = MediaTime(seconds: 0.6), offset: MediaTime = .zero) {
        self.anchorID = anchorID
        self.duration = duration
        self.offset = offset
    }

    enum CodingKeys: String, CodingKey { case anchorID, duration, offset }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(anchorID: try c.value(.anchorID, or: TextSequenceAnchor.layerIn),
                  duration: try c.value(.duration, or: MediaTime(seconds: 0.6)), offset: try c.value(.offset, or: .zero))
    }
}

/// Which part of the text an animator affects, and how strongly. (The type keeps its Round 1 name;
/// since Round 5 it is every kind of selector, told apart by `kindID`. The interface says "Selector".)
///
/// **Range** (`kindID` "range") property ids: `start`, `end`, `offset` (percent of the text, 0…100;
/// offset −100…100), `amount` (percent), `smoothness` (percent, square shape only), `easeHigh`,
/// `easeLow` (percent), `randomSeed` (number). `unit`, `shape` and `randomizeOrder` apply.
///
/// **Sequence** ("sequence") property ids: `progress` (percent, read only when the anchor is
/// `manual`), `spread`, `amount`, `randomSeed`, `dampingRatio`, `cycles`: see `sequenceSpecs`,
/// `TextSequenceTiming` and `TextSequenceMath`. `unit` says what is counted; `orderID`,
/// `responseID`, `polarityID` and `timing` apply; `shape` and `randomizeOrder` are ignored.
///
/// **Wiggly** ("wiggly") property ids: `minAmount`, `maxAmount`, `amount`, `wigglesPerSecond`,
/// `correlation`, `temporalPhase`, `randomSeed`, `loopKnots`: see `wigglySpecs`. `unit` applies.
///
/// A selector whose `kindID`, or whose `modeID`, this version doesn't know is **unsupported**: it is
/// kept and saved back untouched, shown in the outline, and skipped when drawing. An animator all of
/// whose selectors are unsupported affects nothing; an animator with no selectors at all affects the
/// whole text (as before).
public struct TextRangeSelector: Hashable, Codable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    /// A `TextSelectorKind` id.
    public var kindID: String
    /// A `TextSelectorMode` id.
    public var modeID: String
    public var unit: TextSelectorUnit
    public var shape: TextSelectorShape
    /// Range only. True shuffles which unit gets which position in the range.
    public var randomizeOrder: Bool
    /// Sequence only: a `TextSequenceOrder` id.
    public var orderID: String
    /// Sequence only: a `TextSequenceResponse` id.
    public var responseID: String
    /// Sequence only: a `TextSequencePolarity` id.
    public var polarityID: String
    /// Sequence only. Nil on other kinds; a sequence selector without one uses `TextSequenceTiming()`.
    public var timing: TextSequenceTiming?
    public var properties: [String: AnimatedProperty]

    var opaqueFields: [String: OpaqueProjectValue] = [:]
    var opaqueProperties: [String: OpaqueProjectValue] = [:]
    /// The file's unit or shape name when this version doesn't know it.
    var unknownUnit: String?
    var unknownShape: String?

    public init(id: UUID = UUID(), name: String = "Range Selector 1", unit: TextSelectorUnit = .characters,
                shape: TextSelectorShape = .square, randomizeOrder: Bool = false, properties: [String: AnimatedProperty] = [:]) {
        self.id = id
        self.name = name
        self.kindID = TextSelectorKind.range
        self.modeID = TextSelectorMode.add
        self.unit = unit
        self.shape = shape
        self.randomizeOrder = randomizeOrder
        self.orderID = TextSequenceOrder.forward
        self.responseID = TextSequenceResponse.ease
        self.polarityID = TextSequencePolarity.reveal
        self.timing = nil
        self.properties = properties
    }

    /// A sequence selector. `polarityID` defaults to `apply` for the `out` anchor and `reveal` otherwise.
    public static func sequence(id: UUID = UUID(), name: String = "Sequence Selector 1", unit: TextSelectorUnit = .characters,
                                timing: TextSequenceTiming = TextSequenceTiming(), orderID: String = TextSequenceOrder.forward,
                                responseID: String = TextSequenceResponse.ease, polarityID: String? = nil,
                                modeID: String = TextSelectorMode.add, properties: [String: AnimatedProperty] = [:]) -> TextRangeSelector {
        var selector = TextRangeSelector(id: id, name: name, unit: unit, properties: properties)
        selector.kindID = TextSelectorKind.sequence
        selector.modeID = modeID
        selector.orderID = orderID
        selector.responseID = responseID
        selector.polarityID = polarityID ?? (timing.anchorID == TextSequenceAnchor.layerOut ? TextSequencePolarity.apply : TextSequencePolarity.reveal)
        selector.timing = timing
        return selector
    }

    /// A wiggly selector.
    public static func wiggly(id: UUID = UUID(), name: String = "Wiggly Selector 1", unit: TextSelectorUnit = .characters,
                              modeID: String = TextSelectorMode.add, properties: [String: AnimatedProperty] = [:]) -> TextRangeSelector {
        var selector = TextRangeSelector(id: id, name: name, unit: unit, properties: properties)
        selector.kindID = TextSelectorKind.wiggly
        selector.modeID = modeID
        return selector
    }

    /// True when this version can draw the selector (it knows the kind and the mode).
    public var isSupported: Bool {
        TextSelectorKind.all.contains(kindID) && TextSelectorMode.all.contains(modeID) && unknownUnit == nil && unknownShape == nil
    }

    /// The properties this selector has: by its kind. An unknown kind has none.
    public var specs: [PropertySpec] { Self.specs(forKind: kindID) }

    public static func specs(forKind kindID: String) -> [PropertySpec] {
        switch kindID {
        case TextSelectorKind.range: specs
        case TextSelectorKind.sequence: sequenceSpecs
        case TextSelectorKind.wiggly: wigglySpecs
        default: []
        }
    }

    /// The stored property, or the spec's default. Nil when the kind has no such property.
    public func property(_ id: String) -> AnimatedProperty? {
        properties[id] ?? specs.first { $0.id == id }?.makeProperty()
    }

    /// The range selector's properties (the name is Round 1's: every project stores these ids).
    public static let specs: [PropertySpec] = [
        .number("start", "Start", default: 0, min: 0, max: 100, unit: .percent),
        .number("end", "End", default: 100, min: 0, max: 100, unit: .percent),
        .number("offset", "Offset", default: 0, min: -100, max: 100, unit: .percent),
        .number("amount", "Amount", default: 100, min: -100, max: 100, unit: .percent),
        .number("smoothness", "Smoothness", default: 100, min: 0, max: 100, unit: .percent),
        .number("easeHigh", "Ease High", default: 0, min: -100, max: 100, unit: .percent),
        .number("easeLow", "Ease Low", default: 0, min: -100, max: 100, unit: .percent),
        .number("randomSeed", "Random Seed", default: 0, min: 0, max: 10_000),
    ]

    /// `progress`: the gesture's progress, read only with the `manual` anchor. `spread`: the share of
    /// the gesture spent staggering (0 = every unit moves together, 100 = hard steps one after
    /// another). `amount`: scales the weight. `dampingRatio` and `cycles` shape the `spring` response;
    /// `overshoot` (percent past the end pose) the `outBack` response; `bezier1`, `bezier2` the
    /// `customBezier` response (x clamped to 0…1, y free).
    public static let sequenceSpecs: [PropertySpec] = [
        .number("progress", "Progress", default: 0, min: 0, max: 100, unit: .percent),
        .number("spread", "Spread", default: 60, min: 0, max: 100, unit: .percent),
        .number("amount", "Amount", default: 100, min: -100, max: 100, unit: .percent),
        .number("randomSeed", "Random Seed", default: 0, min: 0, max: 10_000),
        .number("dampingRatio", "Damping", default: 0.55, min: 0.1, max: 1),
        .number("cycles", "Bounces", default: 1.5, min: 0.25, max: 4),
        .number("overshoot", "Overshoot", default: 7, min: 0, max: 30, unit: .percent),
        .vec2("bezier1", "Curve Handle 1", default: Vec2(0.22, 1)),
        .vec2("bezier2", "Curve Handle 2", default: Vec2(0.36, 1)),
    ]

    /// `minAmount`…`maxAmount`: the range the noise maps onto. `wigglesPerSecond`: new random values
    /// per second of layer time (0 freezes it). `correlation`: 0 = every unit on its own, 100 = all
    /// together. `temporalPhase`: degrees, 360 = one wiggle. `loopKnots`: 0 = never repeats;
    /// n ≥ 2 = the noise repeats every n wiggles (a seamless loop).
    public static let wigglySpecs: [PropertySpec] = [
        .number("minAmount", "Min Amount", default: -100, min: -100, max: 100, unit: .percent),
        .number("maxAmount", "Max Amount", default: 100, min: -100, max: 100, unit: .percent),
        .number("amount", "Amount", default: 100, min: -100, max: 100, unit: .percent),
        .number("wigglesPerSecond", "Wiggles/Second", default: 2, min: 0, max: 30),
        .number("correlation", "Correlation", default: 0, min: 0, max: 100, unit: .percent),
        .number("temporalPhase", "Temporal Phase", default: 0, unit: .degrees),
        .number("randomSeed", "Random Seed", default: 0, min: 0, max: 10_000),
        .number("loopKnots", "Loop Every (wiggles)", default: 0, min: 0, max: 64),
    ]
}

/// What an animator turns around and scales from. `character`: each character's own origin (the
/// first glyph origin of its cluster: Round 1's behaviour). `word`, `line`: every glyph of the word
/// (or line) shares one pivot — the midpoint of the group's advance on its visual line, on the
/// baseline — so the group moves as one rigid piece. A word broken across lines has one pivot per
/// piece. Grouping sets the pivot; the selector's unit sets the timing.
public enum TextAnimatorGrouping {
    public static let character = "character", word = "word", line = "line"
    public static let all = [character, word, line]
}

/// What an animator's glyphs are clipped to. `originalLine`: a stationary rectangle per line of the
/// text at rest (not moving with the animation), so text can rise into or drop out of its own line.
/// The rectangle is the union of the line's typographic box ([minX, maxX] × [baseline − ascent,
/// baseline + descent]) and its ink at rest (overhangs, accents, the styled stroke), grown by 1/32
/// of the line's largest font size on every side — and then, where there is a line above or below,
/// cut back vertically so it never reaches past the midpoint between its own ink at rest and that
/// neighbour's ink at rest (a line dropping into place must not show inside the line above it). It
/// is never cut into its own ink at rest. Text on a path ignores it (and says so).
public enum TextAnimatorClip {
    public static let none = "none", originalLine = "originalLine"
    public static let all = [none, originalLine]
}

/// A text animator: changes applied to the characters its selectors cover, each scaled by the
/// selector's amount for that character. Property ids (`properties`), all optional — an animator has
/// only the ones the person added: `anchorPoint` (vec2 px), `position` (vec2 px), `scale` (vec2 %),
/// `skew` (number), `skewAxis` (degrees), `rotation` (degrees), `opacity` (%), `fillColor`, `strokeColor`
/// (colour), `strokeWidth` (px), `tracking` (thousandths of an em), `lineSpacing` (vec2 px), `blur` (vec2 px),
/// `positionEm` (vec2, in ems of the glyph's own font size — for a word or line group, the size of
/// its first non-space character — added to `position`, so a preset travels in proportion to the type),
/// `anchorPointEm` (vec2, in the same ems, added to `anchorPoint`: with character grouping (0.5 × the
/// glyph's advance ÷ its font size, −0.35) is roughly a letter's middle; the pivot a rotation or scale
/// turns about, in proportion to the type).
public struct TextAnimator: Hashable, Codable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    public var selectors: [TextRangeSelector]
    /// A `TextAnimatorGrouping` id.
    public var groupingID: String
    /// A `TextAnimatorClip` id.
    public var clipID: String
    public var properties: [String: AnimatedProperty]

    var opaqueFields: [String: OpaqueProjectValue] = [:]
    var opaqueProperties: [String: OpaqueProjectValue] = [:]
    /// Selectors this version couldn't read at all, in file order after the readable ones.
    var opaqueSelectors: [OpaqueProjectValue] = []

    public init(id: UUID = UUID(), name: String = "Animator 1", isEnabled: Bool = true,
                selectors: [TextRangeSelector] = [TextRangeSelector()], groupingID: String = TextAnimatorGrouping.character,
                clipID: String = TextAnimatorClip.none, properties: [String: AnimatedProperty] = [:]) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.selectors = selectors
        self.groupingID = groupingID
        self.clipID = clipID
        self.properties = properties
    }

    /// True when the file held selectors and this version can draw none of them: the animator then
    /// affects nothing (it must not fall back to "no selectors = the whole text").
    public var hasOnlyUnsupportedSelectors: Bool {
        (!selectors.isEmpty || !opaqueSelectors.isEmpty) && !selectors.contains(where: \.isSupported)
    }

    /// Every property an animator can carry, in the order the Animate menu lists them.
    public static let specs: [PropertySpec] = [
        .vec2("anchorPoint", "Anchor Point", default: .zero, unit: .pixels),
        .vec2("anchorPointEm", "Anchor Point (em)", default: .zero),
        .vec2("position", "Position", default: .zero, unit: .pixels),
        .vec2("positionEm", "Position (em)", default: .zero),
        .vec2("scale", "Scale", default: Vec2(100, 100), unit: .percent),
        .number("skew", "Skew", default: 0, min: -70, max: 70),
        .number("skewAxis", "Skew Axis", default: 0, unit: .degrees),
        .number("rotation", "Rotation", default: 0, unit: .degrees),
        .number("opacity", "Opacity", default: 100, min: 0, max: 100, unit: .percent),
        .color("fillColor", "Fill Color", default: .white),
        .color("strokeColor", "Stroke Color", default: .black),
        .number("strokeWidth", "Stroke Width", default: 0, min: 0, max: 1000, unit: .pixels),
        .number("tracking", "Tracking Amount", default: 0, min: -1000, max: 1000),
        .vec2("lineSpacing", "Line Spacing", default: .zero, unit: .pixels),
        .vec2("blur", "Blur", default: .zero, unit: .pixels),
    ]
}

/// What a text layer holds besides the properties every layer has.
/// After Effects' Path Options: the text's baseline follows one of its own layer's masks.
///
/// Characters are placed along the mask's path by arc length, starting `firstMargin` pixels from the
/// path's start (its end when reversed); `lastMargin` moves the far end for right-aligned, centred
/// and force-aligned text. A mask that no longer exists leaves the text laid out as usual.
public struct TextPathOptions: Hashable, Codable, Sendable {
    /// The mask on the same layer whose path the text follows. (Give that mask the mode `.none` to
    /// use it as a path only, as After Effects does when text is put on a path.)
    public var maskID: UUID
    public var isReversed: Bool
    /// True = each character is turned to stand on the path; false = characters stay upright.
    public var isPerpendicular: Bool
    /// True = the first character sits at the first margin, the last at the last margin, and the
    /// rest are spread evenly between.
    public var forcesAlignment: Bool
    /// By `specs` id. A missing entry is the spec's default.
    public var properties: [String: AnimatedProperty]

    public init(maskID: UUID, isReversed: Bool = false, isPerpendicular: Bool = true, forcesAlignment: Bool = false,
                properties: [String: AnimatedProperty] = [:]) {
        self.maskID = maskID
        self.isReversed = isReversed
        self.isPerpendicular = isPerpendicular
        self.forcesAlignment = forcesAlignment
        self.properties = properties
    }

    public static let specs: [PropertySpec] = [
        .number("firstMargin", "First Margin", default: 0, unit: .pixels),
        .number("lastMargin", "Last Margin", default: 0, unit: .pixels),
    ]

    /// The stored property, or the spec's default.
    public func property(_ id: String) -> AnimatedProperty? {
        properties[id] ?? Self.specs.first { $0.id == id }?.makeProperty()
    }
}

/// An accent stroke that follows the contours of the text's own glyphs and can be drawn on along
/// them: the sharp core of a neon or energy look (pair it with the `stylize.energyHalo` effect).
///
/// Per glyph, every contour (counters included) is trimmed by arc length from `start` to `end`
/// (percent of that contour's length, measured from the contour's first vertex in its drawn
/// direction; `start` > `end` swaps them; equal = nothing), then stroked `widthEm` × the glyph's font
/// size wide with round joins and round caps, in `color`, before the animators' transforms, on top of
/// the glyph's own fill and stroke. A full interval (0…100) is the closed contour with no cap seam.
/// `fillOpacity` scales the glyph's own fill (and a colour glyph's picture); the styled stroke is
/// left alone. Colour glyphs (emoji) have no contour and get no accent.
/// Property paths: `text/outline/<spec id>`.
public struct TextOutlineAppearance: Hashable, Codable, Sendable {
    /// By `specs` id. A missing entry is the spec's default.
    public var properties: [String: AnimatedProperty]

    var opaqueFields: [String: OpaqueProjectValue] = [:]
    var opaqueProperties: [String: OpaqueProjectValue] = [:]

    public init(properties: [String: AnimatedProperty] = [:]) {
        self.properties = properties
    }

    public static let specs: [PropertySpec] = [
        .number("start", "Start", default: 0, min: 0, max: 100, unit: .percent),
        .number("end", "End", default: 100, min: 0, max: 100, unit: .percent),
        .number("widthEm", "Width (em)", default: 0, min: 0, max: 1),
        .color("color", "Color", default: .white),
        .number("fillOpacity", "Fill Opacity", default: 100, min: 0, max: 100, unit: .percent),
    ]

    /// The stored property, or the spec's default.
    public func property(_ id: String) -> AnimatedProperty? {
        properties[id] ?? Self.specs.first { $0.id == id }?.makeProperty()
    }
}

public struct TextLayerData: Hashable, Codable, Sendable {
    /// Kind `.text`. Keyframes hold.
    public var sourceText: AnimatedProperty
    public var animators: [TextAnimator]
    /// Nil = the text is laid out in lines or in its box. Property paths: `text/pathOptions/<spec id>`.
    public var pathOptions: TextPathOptions?
    /// Nil = no contour accent. Property paths: `text/outline/<spec id>`.
    public var outline: TextOutlineAppearance?

    var opaqueFields: [String: OpaqueProjectValue] = [:]
    /// Animators this version couldn't read at all.
    var opaqueAnimators: [OpaqueProjectValue] = []

    public init(_ document: TextDocument = TextDocument(), animators: [TextAnimator] = [], pathOptions: TextPathOptions? = nil,
                outline: TextOutlineAppearance? = nil) {
        sourceText = AnimatedProperty(.text(document))
        self.animators = animators
        self.pathOptions = pathOptions
        self.outline = outline
    }
}
