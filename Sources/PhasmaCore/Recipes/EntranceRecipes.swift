// OWNER: Library workstream (O1). Editorial Entrances: calm arrivals for titles and captions.
//
// A critically damped spring (`damping` 1) is the library's ease-out: fast away, long soft
// settle, never past the pose. Word motion is timed by a words sequence with word grouping: each
// word arrives as one beat, and punctuation (words are split at white space) travels with it.
import Foundation

enum EntranceRecipes {
    static let all: [TextRecipe] = [baselineRise, softLanding, marginCall, measuredType, closeSet, headlineAssemble]

    static let spring = TextSequenceResponse.spring
    static let ease = TextSequenceResponse.ease
    static let linear = TextSequenceResponse.linear

    static let baselineRise = TextRecipe(
        id: "entrance.baselineRise", version: 2, name: "Baseline Rise", familyID: "entrance", tags: ["rise", "reveal", "words", "clip", "mask", "editorial"],
        brief: "Words rise into place from inside their own line, one after another, and settle softly on the baseline.",
        animators: [
            TextAnimator(name: "Rise", selectors: [.arrive(.words, over: 1.3, spread: 60, response: spring, damping: 1, bounces: 1.5)],
                         groupingID: TextAnimatorGrouping.word, clipID: TextAnimatorClip.originalLine,
                         properties: ["positionEm": .vec2(0, 1.25)]),
        ],
        previewDuration: .s(2), posterPhase: 0.36)

    static let softLanding = TextRecipe(
        id: "entrance.softLanding", name: "Soft Landing", familyID: "entrance", tags: ["drop", "settle", "bounce", "characters", "gentle"],
        brief: "Letters drift down onto the baseline, dip once just past it and settle, clearing from transparent faster than they fall.",
        animators: [
            TextAnimator(name: "Descend", selectors: [.arrive(.charactersExcludingSpaces, over: 1.5, spread: 68, response: spring, damping: 0.5, bounces: 1.1)],
                         properties: ["positionEm": .vec2(0, -0.32)]),
            TextAnimator(name: "Clear", selectors: [.arrive(.charactersExcludingSpaces, over: 1.5, spread: 68, response: spring, damping: 1, bounces: 2.2)],
                         properties: ["opacity": .number(0)]),
        ],
        previewDuration: .s(2.2), posterPhase: 0.3)

    static let marginCall = TextRecipe(
        id: "entrance.marginCall", version: 2, name: "Margin Call", familyID: "entrance", tags: ["slide", "lines", "tracking", "left", "editorial"],
        brief: "Each line glides in from the left margin with its letters spaced wide, the spacing closing up as the line comes to rest.",
        animators: [
            TextAnimator(name: "Glide", selectors: [.arrive(.lines, over: 1.4, spread: 35, response: spring, damping: 1, bounces: 1.3)],
                         groupingID: TextAnimatorGrouping.line,
                         properties: ["positionEm": .vec2(-1.4, 0), "tracking": .number(220), "opacity": .number(0)]),
        ],
        previewDuration: .s(2.2), posterPhase: 0.26)

    static let measuredType = TextRecipe(
        id: "entrance.measuredType", version: 2, name: "Measured Type", familyID: "entrance", tags: ["typewriter", "type on", "characters", "steps", "caption"],
        brief: "Characters arrive in strict reading order at an even pace, each onset softened by a short fade and lift.",
        animators: [
            TextAnimator(name: "Type", selectors: [.arrive(.charactersExcludingSpaces, over: 1.6, spread: 94, response: ease)],
                         properties: ["opacity": .number(0), "positionEm": .vec2(0, 0.08)]),
        ],
        previewDuration: .s(2.2), posterPhase: 0.55)

    static let closeSet = TextRecipe(
        id: "entrance.closeSet", version: 2, name: "Close Set", familyID: "entrance", tags: ["tracking", "focus", "blur", "words", "elegant"],
        brief: "Wide-spaced type draws together into its set width while each word comes into focus.",
        animators: [
            TextAnimator(name: "Close Up", selectors: [.arrive(.lines, over: 2, spread: 20, response: spring, damping: 1, bounces: 1)],
                         properties: ["tracking": .number(340)]),
            TextAnimator(name: "Focus", selectors: [.arrive(.words, over: 1.6, spread: 45, response: ease)],
                         properties: ["blur": .vec2(10, 10), "opacity": .number(0)]),
        ],
        previewDuration: .s(2.6), posterPhase: 0.3)

    /// Each letter's direction comes from a frozen wiggly selector (a signed random amount per
    /// letter) multiplied into the arrival, so letters come from either side on shallow diagonals.
    static let headlineAssemble = TextRecipe(
        id: "entrance.headlineAssemble", name: "Headline Assemble", familyID: "entrance", tags: ["assemble", "random", "diagonal", "characters", "headline"],
        brief: "Letters converge from shallow diagonals on either side in a shuffled order and lock into the headline together.",
        animators: [
            TextAnimator(name: "Converge", selectors: [
                .arrive(.charactersExcludingSpaces, over: 1.2, spread: 30, response: spring, order: TextSequenceOrder.seeded, seed: 7, damping: 1, bounces: 1.4),
                .wiggle("Direction", .charactersExcludingSpaces, perSecond: 0, seed: 11, mode: TextSelectorMode.intersect),
            ], properties: ["positionEm": .vec2(1.6, -0.45)]),
            TextAnimator(name: "Fade", selectors: [
                .arrive(.charactersExcludingSpaces, over: 1.2, spread: 30, response: spring, order: TextSequenceOrder.seeded, seed: 7, damping: 1, bounces: 2),
            ], properties: ["opacity": .number(0)]),
        ],
        previewDuration: .s(2), posterPhase: 0.25)
}
