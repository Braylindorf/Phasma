// OWNER: Library workstream (O1). Exits & Transitions: ways for text to leave on the layer's last frames.
// Every exit starts from the plain text and ends, on the layer's last visible frame, with nothing.
import Foundation

enum ExitRecipes {
    static let all: [TextRecipe] = [trapdoor, lineFold, looseTracking, sweepClean, scatterCut, lastWord]

    static let spring = TextSequenceResponse.spring
    static let ease = TextSequenceResponse.ease
    static let linear = TextSequenceResponse.linear

    static let trapdoor = TextRecipe(
        id: "exit.trapdoor", version: 2, name: "Trapdoor", familyID: "exit", tags: ["drop", "fall", "words", "clip", "reverse", "mask"],
        brief: "Starting from the last word, each word drops through the floor of its own line and is gone.",
        animators: [
            TextAnimator(name: "Drop", selectors: [.leave(.words, over: 1, spread: 60, response: ease, order: TextSequenceOrder.reverse)],
                         groupingID: TextAnimatorGrouping.word, clipID: TextAnimatorClip.originalLine,
                         properties: ["positionEm": .vec2(0, 1.25)]),
        ],
        previewDuration: .s(2), posterPhase: 0.7)

    /// Two clocks ending together: the squash finishes early, then the hairline closes.
    static let lineFold = TextRecipe(
        id: "exit.lineFold", version: 2, name: "Line Fold", familyID: "exit", tags: ["squash", "collapse", "lines", "tv off", "fold"],
        brief: "Each line flattens onto its baseline into a bright hairline, which then closes to its centre and goes.",
        animators: [
            TextAnimator(name: "Flatten", selectors: [.leave(.lines, over: 0.7, early: 0.3, spread: 35, response: ease)],
                         groupingID: TextAnimatorGrouping.line, properties: ["scale": .vec2(100, 5)]),
            TextAnimator(name: "Close", selectors: [.leave(.lines, over: 0.55, spread: 35, response: ease)],
                         groupingID: TextAnimatorGrouping.line, properties: ["scale": .vec2(0, 100)]),
        ],
        previewDuration: .s(2), posterPhase: 0.62)

    /// The spacing opens from each line's alignment edge (centred text stays centred) while the
    /// words fade in reading order, so the last word is the last to go.
    static let looseTracking = TextRecipe(
        id: "exit.looseTracking", name: "Loose Tracking", familyID: "exit", tags: ["tracking", "spacing", "fade", "words", "cinematic", "elegant"],
        brief: "The letter spacing slowly opens while the words fade one after another, the last word lingering a beat behind the rest.",
        animators: [
            TextAnimator(name: "Open", selectors: [.leave(.lines, over: 1.6, spread: 0, response: ease)],
                         properties: ["tracking": .number(320)]),
            TextAnimator(name: "Fade", selectors: [.leave(.words, over: 1.3, spread: 60, response: ease)],
                         properties: ["opacity": .number(0), "blur": .vec2(4, 4)]),
        ],
        previewDuration: .s(2.2), posterPhase: 0.6)

    /// The removal is hard steps; a skew band runs a fraction ahead of it (two fronts, `difference`).
    static let sweepClean = TextRecipe(
        id: "exit.sweepClean", version: 2, name: "Sweep Clean", familyID: "exit", tags: ["wipe", "skew", "characters", "fast", "clean"],
        brief: "A hard edge erases the line from left to right, a narrow band of letters leaning forward just ahead of it.",
        animators: [
            TextAnimator(name: "Lean", selectors: [
                .leave(.charactersExcludingSpaces, over: 0.8, early: 0.12, spread: 88, response: ease, name: "Ahead"),
                .leave(.charactersExcludingSpaces, over: 0.8, spread: 88, response: ease, mode: TextSelectorMode.difference, name: "Behind"),
            ], properties: ["skew": .number(30), "positionEm": .vec2(0.12, 0)]),
            TextAnimator(name: "Erase", selectors: [.leave(.charactersExcludingSpaces, over: 0.8, spread: 100, response: linear)],
                         properties: ["opacity": .number(0)]),
        ],
        previewDuration: .s(1.6), posterPhase: 0.62)

    /// Three short bursts add up to each letter's full travel; a frozen wiggly selector gives every
    /// letter its own direction and distance.
    static let scatterCut = TextRecipe(
        id: "exit.scatterCut", name: "Scatter Cut", familyID: "exit", tags: ["scatter", "random", "characters", "glitch", "burst"],
        brief: "Letters jolt sideways in three sharp bursts, each one a different distance and direction, and are gone on the third.",
        animators: [
            TextAnimator(name: "Scatter", selectors: [
                .leave(.charactersExcludingSpaces, over: 0.16, early: 0.5, spread: 30, response: ease, order: TextSequenceOrder.seeded, seed: 3,
                       amount: 18, name: "Burst 1"),
                .leave(.charactersExcludingSpaces, over: 0.16, early: 0.25, spread: 30, response: ease, order: TextSequenceOrder.seeded, seed: 5,
                       amount: 22, name: "Burst 2"),
                .leave(.charactersExcludingSpaces, over: 0.16, spread: 30, response: ease, order: TextSequenceOrder.seeded, seed: 9,
                       amount: 60, name: "Burst 3"),
                .wiggle("Direction", .charactersExcludingSpaces, perSecond: 0, seed: 21, mode: TextSelectorMode.intersect),
            ], properties: ["positionEm": .vec2(2.4, 0)]),
            TextAnimator(name: "Cut", selectors: [
                .leave(.charactersExcludingSpaces, over: 0.16, spread: 30, response: ease, order: TextSequenceOrder.seeded, seed: 9),
            ], properties: ["opacity": .number(0)]),
        ],
        previewDuration: .s(1.6), posterPhase: 0.8)

    /// "The last word" is a manual sequence held at 0.1% in reverse order with hard steps: it
    /// selects exactly the final word of any text with two or more words.
    static let lastWordOnly = TextRangeSelector.sequence("Last Word", .words, anchor: TextSequenceAnchor.manual, duration: 1, spread: 100,
                                                         response: TextSequenceResponse.linear, order: TextSequenceOrder.reverse,
                                                         polarity: TextSequencePolarity.apply).with("progress", 0.1)

    static let lastWord = TextRecipe(
        id: "exit.lastWord", version: 2, name: "Last Word", familyID: "exit", tags: ["emphasis", "words", "dim", "clip", "final"],
        brief: "Everything but the final word dims away; the last word holds alone for a beat, then slips down out of its line.",
        animators: [
            TextAnimator(name: "Dim", selectors: [
                .leave(.words, over: 0.9, early: 0.75, spread: 50, response: ease),
                lastWordOnly.combining(TextSelectorMode.subtract),
            ], properties: ["opacity": .number(18)]),
            TextAnimator(name: "Slip", selectors: [
                .leave(.lines, over: 0.45, spread: 0, response: ease),
                lastWordOnly.combining(TextSelectorMode.intersect),
            ], groupingID: TextAnimatorGrouping.word, clipID: TextAnimatorClip.originalLine,
                         properties: ["positionEm": .vec2(0, 1.25)]),
            TextAnimator(name: "Clear", selectors: [.leave(.lines, over: 0.45, spread: 0, response: ease)],
                         properties: ["opacity": .number(0)]),
        ],
        previewDuration: .s(2.4), posterPhase: 0.82)
}
