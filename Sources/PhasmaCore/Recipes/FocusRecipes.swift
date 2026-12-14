// OWNER: Library workstream (O1). Focus & Depth: blur that travels through the type.
//
// Blur radii are pixels (the renderer's unit, not ems): 8–14 px reads as out of focus from 24 px
// to 200 px type; on very large type it is a softening rather than a loss of the letters.
// A band (units inside a moving window) is two sequences of the same shape, the second a little
// later, combined by `difference`: |A − B| is 1 between the two fronts and 0 before and after.
import Foundation

enum FocusRecipes {
    static let all: [TextRecipe] = [rackFocus, lensPull, peripheralVision, heavyAir, echoFocus, focusCollapse]

    static let spring = TextSequenceResponse.spring
    static let ease = TextSequenceResponse.ease
    static let linear = TextSequenceResponse.linear

    /// A front that passes over the text from the in point (0 before it arrives, 1 after).
    static func front(_ name: String, _ unit: TextSelectorUnit, over duration: Double, delay: Double = 0, spread: Double,
                      response: String, mode: String = TextSelectorMode.add) -> TextRangeSelector {
        .sequence(name, unit, anchor: TextSequenceAnchor.layerIn, duration: duration, offset: delay, spread: spread, response: response,
                  polarity: TextSequencePolarity.apply, mode: mode)
    }

    static let rackFocus = TextRecipe(
        id: "focus.rackFocus", name: "Rack Focus", familyID: "focus", tags: ["blur", "focus", "soft", "characters", "cinematic"],
        brief: "The focus travels through the line in reading order, each letter sharpening out of a soft, dim haze.",
        animators: [
            TextAnimator(name: "Rack Focus", selectors: [.arrive(.charactersExcludingSpaces, over: 1.8, spread: 60, response: ease)],
                         properties: ["blur": .vec2(14, 14), "opacity": .number(30)]),
        ],
        previewDuration: .s(2.4), posterPhase: 0.3)

    static let lensPull = TextRecipe(
        id: "focus.lensPull", version: 2, name: "Lens Pull", familyID: "focus", tags: ["blur", "scale", "zoom", "words", "focus"],
        brief: "Soft, enlarged words contract about their centres and pull into sharp focus, one after another.",
        animators: [
            TextAnimator(name: "Pull", selectors: [.arrive(.words, over: 1.6, spread: 50, response: spring, damping: 1, bounces: 1.2)],
                         groupingID: TextAnimatorGrouping.word,
                         properties: ["scale": .vec2(140, 140), "anchorPointEm": .vec2(0, -0.35), "blur": .vec2(12, 12)]),
            TextAnimator(name: "Fade", selectors: [.arrive(.words, over: 1.6, spread: 50, response: spring, damping: 1, bounces: 1.6)],
                         properties: ["opacity": .number(0)]),
        ],
        previewDuration: .s(2.2), posterPhase: 0.32)

    /// Soft everywhere, sharp inside a band that crosses in reading order; the softness itself
    /// fades over the whole gesture so the line ends sharp.
    static let peripheralVision = TextRecipe(
        id: "focus.peripheralVision", name: "Peripheral Vision", familyID: "focus", tags: ["blur", "band", "scan", "characters", "reading"],
        brief: "A narrow band of sharpness reads across a soft, dim line; the rest of the line slowly comes into focus behind it.",
        animators: [
            TextAnimator(name: "Soft Field", selectors: [
                .arrive(.lines, over: 2.2, spread: 0, response: ease, name: "Field"),
                front("Band Lead", .charactersExcludingSpaces, over: 1.5, spread: 80, response: ease, mode: TextSelectorMode.subtract),
                front("Band Tail", .charactersExcludingSpaces, over: 1.5, delay: 0.25, spread: 80, response: ease),
            ], properties: ["blur": .vec2(9, 9), "opacity": .number(40)]),
        ],
        previewDuration: .s(2.6), posterPhase: 0.3)

    /// Two clocks: a slow float and a faster focus wave that starts later and catches up.
    static let heavyAir = TextRecipe(
        id: "focus.heavyAir", name: "Heavy Air", familyID: "focus", tags: ["float", "rise", "blur", "characters", "slow", "dreamy"],
        brief: "Letters float up slowly through thick air while a quicker wave of focus catches them before they land.",
        animators: [
            TextAnimator(name: "Float", selectors: [.arrive(.charactersExcludingSpaces, over: 2.6, spread: 45, response: ease)],
                         properties: ["positionEm": .vec2(0, 0.55), "opacity": .number(0)]),
            TextAnimator(name: "Focus Wave", selectors: [.arrive(.charactersExcludingSpaces, over: 2.1, delay: 0.5, spread: 70, response: ease)],
                         properties: ["blur": .vec2(11, 11)]),
        ],
        previewDuration: .s(3.2), posterPhase: 0.35)

    /// Two blur bands, the second fainter and later, each its own animator so their blurs add.
    static let echoFocus = TextRecipe(
        id: "focus.echoFocus", name: "Echo Focus", familyID: "focus", tags: ["blur", "band", "pulse", "accent", "characters"],
        brief: "A wave of defocus rolls through sharp text with a fainter echo chasing it; the line is crisp before and after.",
        animators: [
            TextAnimator(name: "Wave", selectors: [
                front("Lead", .charactersExcludingSpaces, over: 1.4, spread: 70, response: ease),
                front("Tail", .charactersExcludingSpaces, over: 1.4, delay: 0.3, spread: 70, response: ease, mode: TextSelectorMode.difference),
            ], properties: ["blur": .vec2(10, 10), "opacity": .number(55)]),
            TextAnimator(name: "Echo", selectors: [
                front("Lead", .charactersExcludingSpaces, over: 1.4, delay: 0.55, spread: 70, response: ease),
                front("Tail", .charactersExcludingSpaces, over: 1.4, delay: 0.8, spread: 70, response: ease, mode: TextSelectorMode.difference),
            ], properties: ["blur": .vec2(5, 5), "opacity": .number(80)]),
        ],
        previewDuration: .s(2.6), posterPhase: 0.32)

    /// Outside in: a forward and a reverse sequence combined by `max`, so both ends go first.
    static let focusCollapse = TextRecipe(
        id: "focus.focusCollapse", version: 2, name: "Focus Collapse", familyID: "focus", tags: ["exit", "blur", "shrink", "words", "outside in"],
        brief: "The outer words soften and shrink away first, the collapse closing in until the centre word goes last.",
        animators: [
            TextAnimator(name: "Collapse", selectors: [
                .leave(.words, over: 1.3, spread: 70, response: ease, name: "From Start"),
                .leave(.words, over: 1.3, spread: 70, response: ease, order: TextSequenceOrder.reverse, mode: TextSelectorMode.max, name: "From End"),
            ], groupingID: TextAnimatorGrouping.word,
                         properties: ["scale": .vec2(72, 72), "anchorPointEm": .vec2(0, -0.35), "blur": .vec2(12, 12)]),
            TextAnimator(name: "Fade", selectors: [
                .leave(.words, over: 1.3, spread: 70, response: ease, name: "From Start"),
                .leave(.words, over: 1.3, spread: 70, response: ease, order: TextSequenceOrder.reverse, mode: TextSelectorMode.max, name: "From End"),
            ], properties: ["opacity": .number(0)]),
        ],
        previewDuration: .s(2.2), posterPhase: 0.55)
}
