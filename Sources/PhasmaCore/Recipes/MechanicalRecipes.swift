// OWNER: Library workstream (O1). Mechanical: hinges, stamps and hard stops.
//
// Scaling about a word's middle: `anchorPointEm` (0, −0.35) moves the word's pivot from its
// baseline to the middle of its lower-case letters. Hinges keep the baseline pivot on purpose.
import Foundation

enum MechanicalRecipes {
    static let all: [TextRecipe] = [baselineHinge, pressFit, guillotine, rubberStamp, registerShift, ratchet]

    static let spring = TextSequenceResponse.spring
    static let ease = TextSequenceResponse.ease
    static let linear = TextSequenceResponse.linear

    static let baselineHinge = TextRecipe(
        id: "mechanical.baselineHinge", version: 2, name: "Baseline Hinge", familyID: "mechanical", tags: ["flip", "hinge", "fold", "words", "bounce"],
        brief: "Words flip up from their baseline like hinged plates, overshoot and rebound once before locking flat.",
        animators: [
            TextAnimator(name: "Hinge", selectors: [.arrive(.words, over: 1.3, spread: 60, response: spring, damping: 0.42, bounces: 1.4)],
                         groupingID: TextAnimatorGrouping.word, properties: ["scale": .vec2(100, 0)]),
            TextAnimator(name: "Fade", selectors: [.arrive(.words, over: 1.3, spread: 60, response: spring, damping: 1, bounces: 3)],
                         properties: ["opacity": .number(0)]),
        ],
        previewDuration: .s(2), posterPhase: 0.35)

    static let pressFit = TextRecipe(
        id: "mechanical.pressFit", version: 2, name: "Press Fit", familyID: "mechanical", tags: ["stretch", "squash", "elastic", "characters", "spring"],
        brief: "Tall, narrow letters spring back to their true proportions, wobbling once as they seat.",
        animators: [
            TextAnimator(name: "Press", selectors: [.arrive(.charactersExcludingSpaces, over: 1.3, spread: 55, response: spring, damping: 0.38, bounces: 2)],
                         properties: ["scale": .vec2(35, 190), "anchorPointEm": .vec2(0.28, 0)]),
            TextAnimator(name: "Fade", selectors: [.arrive(.charactersExcludingSpaces, over: 1.3, spread: 55, response: spring, damping: 1, bounces: 3)],
                         properties: ["opacity": .number(0)]),
        ],
        previewDuration: .s(2), posterPhase: 0.3)

    static let guillotine = TextRecipe(
        id: "mechanical.guillotine", version: 2, name: "Guillotine", familyID: "mechanical", tags: ["drop", "lines", "clip", "hard", "fast"],
        brief: "Each line drops into its own slot at constant speed and stops dead, the next one already falling.",
        animators: [
            TextAnimator(name: "Drop", selectors: [.arrive(.lines, over: 0.75, spread: 45, response: linear)],
                         groupingID: TextAnimatorGrouping.line, clipID: TextAnimatorClip.originalLine,
                         properties: ["positionEm": .vec2(0, -1.35)]),
        ],
        previewDuration: .s(1.5), posterPhase: 0.4)

    static let rubberStamp = TextRecipe(
        id: "mechanical.rubberStamp", version: 2, name: "Rubber Stamp", familyID: "mechanical", tags: ["stamp", "punch", "scale", "words", "impact"],
        brief: "Each word slams down from oversized and slightly soft, squashes a touch below its size and springs back.",
        animators: [
            TextAnimator(name: "Stamp", selectors: [.arrive(.words, over: 1.2, spread: 62, response: spring, damping: 0.72, bounces: 1.6)],
                         groupingID: TextAnimatorGrouping.word,
                         properties: ["scale": .vec2(220, 220), "anchorPointEm": .vec2(0, -0.35), "blur": .vec2(5, 5)]),
            TextAnimator(name: "Fade", selectors: [.arrive(.words, over: 1.2, spread: 62, response: spring, damping: 1, bounces: 3.5)],
                         properties: ["opacity": .number(0)]),
        ],
        previewDuration: .s(2), posterPhase: 0.22)

    static let registerShift = TextRecipe(
        id: "mechanical.registerShift", name: "Register Shift", familyID: "mechanical", tags: ["skew", "slide", "lines", "italic", "snap"],
        brief: "Each line slides in sheared like a misfed plate, lands in register, then snaps upright.",
        animators: [
            TextAnimator(name: "Slide", selectors: [.arrive(.lines, over: 0.9, spread: 35, response: spring, damping: 1, bounces: 1.6)],
                         groupingID: TextAnimatorGrouping.line, properties: ["positionEm": .vec2(-0.9, 0), "opacity": .number(0)]),
            TextAnimator(name: "Straighten", selectors: [.arrive(.lines, over: 1.5, spread: 35, response: spring, damping: 0.45, bounces: 1.6)],
                         groupingID: TextAnimatorGrouping.line, properties: ["skew": .number(24)]),
        ],
        previewDuration: .s(2), posterPhase: 0.25)

    /// Two arrivals per word, the second a fixed beat after the first: two clicks of unequal
    /// length. Words come from the right in reading order, so a moving word never crosses one that
    /// has already landed.
    static let ratchet = TextRecipe(
        id: "mechanical.ratchet", version: 2, name: "Ratchet", familyID: "mechanical", tags: ["click", "step", "words", "mechanical", "snap"],
        brief: "Each word advances into place in two quick clicks, a long one then a short one, and locks.",
        animators: [
            TextAnimator(name: "First Click", selectors: [.arrive(.words, over: 0.8, spread: 70, response: spring, damping: 0.6, bounces: 2.2)],
                         groupingID: TextAnimatorGrouping.word, properties: ["positionEm": .vec2(0.6, 0), "opacity": .number(0)]),
            TextAnimator(name: "Second Click", selectors: [.arrive(.words, over: 0.8, delay: 0.28, spread: 70, response: spring, damping: 0.6, bounces: 2.2)],
                         groupingID: TextAnimatorGrouping.word, properties: ["positionEm": .vec2(0.35, 0)]),
        ],
        previewDuration: .s(1.6), posterPhase: 0.3)
}
