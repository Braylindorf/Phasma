// OWNER: Library workstream (O1). Organic & Rhythm: tremor, flicker, breath and loops.
//
// Loops: a wiggly selector repeats every `loopEvery` wiggles, a `repeat` sequence every twice its
// duration; each loop here has every clock dividing one period, so its seam is invisible.
import Foundation

enum OrganicRecipes {
    static let all: [TextRecipe] = [paperTremor, faultWindow, neonStarter, breath, relay, badRegistration]

    static let spring = TextSequenceResponse.spring
    static let ease = TextSequenceResponse.ease
    static let linear = TextSequenceResponse.linear

    /// A unit window moving forwards then backwards for ever: two `repeat` sequences, `difference`.
    static func pingPongBand(_ unit: TextSelectorUnit, over duration: Double, lag: Double, spread: Double) -> [TextRangeSelector] {
        [
            .sequence("Band Lead", unit, anchor: TextSequenceAnchor.repeat, duration: duration, spread: spread, response: ease,
                      polarity: TextSequencePolarity.apply),
            .sequence("Band Tail", unit, anchor: TextSequenceAnchor.repeat, duration: duration, offset: lag, spread: spread, response: ease,
                      polarity: TextSequencePolarity.apply, mode: TextSelectorMode.difference),
        ]
    }

    static let paperTremor = TextRecipe(
        id: "organic.paperTremor", version: 2, name: "Paper Tremor", familyID: "organic", tags: ["wiggle", "jitter", "hand made", "loop", "characters"],
        brief: "Each letter trembles on its own like cut paper in a draught, over a slower drift the whole line shares. Loops every 2 seconds.",
        animators: [
            TextAnimator(name: "Tremor", selectors: [.wiggle("Tremor", .charactersExcludingSpaces, perSecond: 6, seed: 4, loopEvery: 12)],
                         properties: ["rotation": .number(4.5), "positionEm": .vec2(0.012, 0.02), "anchorPointEm": .vec2(0.28, -0.35)]),
            TextAnimator(name: "Drift", selectors: [.wiggle("Drift", .charactersExcludingSpaces, perSecond: 1, correlation: 100, seed: 8, loopEvery: 2)],
                         properties: ["rotation": .number(1.2), "positionEm": .vec2(0.025, 0.03)]),
        ],
        previewDuration: .s(4), posterPhase: 0.28)

    static let faultWindow = TextRecipe(
        id: "organic.faultWindow", name: "Fault Window", familyID: "organic", tags: ["glitch", "jitter", "band", "loop", "characters"],
        brief: "A narrow window of interference travels along a still line and back, letters inside it jittering out of shape. Loops every 2.8 seconds.",
        animators: [
            TextAnimator(name: "Interference", selectors: pingPongBand(.charactersExcludingSpaces, over: 1.4, lag: 0.3, spread: 80) + [
                .wiggle("Jitter", .charactersExcludingSpaces, perSecond: 20, seed: 17, loopEvery: 56, mode: TextSelectorMode.intersect),
            ], properties: ["positionEm": .vec2(0.4, 0.1), "scale": .vec2(100, 170), "skew": .number(20)]),
        ],
        previewDuration: .s(2.8), posterPhase: 0.3)

    /// The flicker is a wiggly selector multiplied into the arrival: while a letter is arriving, its
    /// opacity jumps between dim and full; once arrived it burns steadily.
    static let neonStarter = TextRecipe(
        id: "organic.neonStarter", name: "Neon Starter", familyID: "organic", tags: ["neon", "flicker", "glow", "sign", "look", "characters"],
        brief: "The sign stutters on in flickering, correlated clusters, then burns steadily in its own glow.",
        animators: [
            TextAnimator(name: "Ignite", selectors: [.arrive(.charactersExcludingSpaces, over: 1.6, spread: 55, response: linear)],
                         properties: ["opacity": .number(0)]),
            TextAnimator(name: "Flicker", selectors: [
                .arrive(.charactersExcludingSpaces, over: 1.6, spread: 55, response: linear),
                .wiggle("Flicker", .charactersExcludingSpaces, perSecond: 14, correlation: 55, seed: 31, mode: TextSelectorMode.intersect),
            ], properties: ["opacity": .number(0)]),
        ],
        effects: [.energyHalo(tint: RGBAColor(red: 1, green: 0.3, blue: 0.55), falloff: 0.7, radius: .number(32), intensity: .number(260))],
        previewDuration: .s(2.4), posterPhase: 0.3)

    static let breath = TextRecipe(
        id: "organic.breath", version: 2, name: "Breath", familyID: "organic", tags: ["pulse", "swell", "lines", "loop", "calm"],
        brief: "Each line slowly swells about its middle and opens its spacing, then relaxes, the lines breathing a little out of step. Loops every 3.2 seconds.",
        animators: [
            TextAnimator(name: "Breath", selectors: [
                .sequence("Breath", .lines, anchor: TextSequenceAnchor.repeat, duration: 1.6, spread: 35, response: ease, polarity: TextSequencePolarity.apply),
            ], groupingID: TextAnimatorGrouping.line, properties: ["scale": .vec2(108, 108), "anchorPointEm": .vec2(0, -0.35), "tracking": .number(40)]),
        ],
        previewDuration: .s(3.2), posterPhase: 0.5)

    static let relay = TextRecipe(
        id: "organic.relay", version: 2, name: "Relay", familyID: "organic", tags: ["highlight", "accent", "words", "loop", "colour"],
        brief: "An accent — a lift, a slight swell and a warm colour — passes from word to word to the end of the text and back. Loops every 3.6 seconds.",
        animators: [
            TextAnimator(name: "Accent", selectors: pingPongBand(.words, over: 1.8, lag: 0.3, spread: 85),
                         groupingID: TextAnimatorGrouping.word,
                         properties: ["scale": .vec2(108, 108), "anchorPointEm": .vec2(0, -0.35), "positionEm": .vec2(0, -0.07),
                                      "fillColor": .color(1, 0.45, 0.22)]),
        ],
        previewDuration: .s(3.6), posterPhase: 0.3)

    /// Hold keys on two range selectors' amounts: a three-frame and a two-frame jump. Placed at the
    /// playhead: drop it where the cut is.
    static let badRegistration = TextRecipe(
        id: "organic.badRegistration", name: "Bad Registration", familyID: "organic", tags: ["glitch", "jump", "accent", "misprint", "characters"],
        brief: "A patch of letters jumps out of register for three frames and snaps back; a smaller one follows. Place it at the playhead.",
        animators: [
            TextAnimator(name: "Jump", selectors: [
                TextRangeSelector.range("Patch", .charactersExcludingSpaces, shape: .square, start: .number(30), end: .number(62), smoothness: 0)
                    .withAmount(.keyed([RecipeKey(0, 0, hold: true), RecipeKey(0.3, 100, hold: true), RecipeKey(0.4, 0, hold: true)])),
            ],
                         properties: ["positionEm": .vec2(0.3, -0.12), "skew": .number(-10)]),
            TextAnimator(name: "Echo Jump", selectors: [
                TextRangeSelector.range("Patch", .charactersExcludingSpaces, shape: .square, start: .number(8), end: .number(24), smoothness: 0)
                    .withAmount(.keyed([RecipeKey(0, 0, hold: true), RecipeKey(0.9, 100, hold: true), RecipeKey(0.9667, 0, hold: true)])),
            ],
                         properties: ["positionEm": .vec2(-0.35, 0.08)]),
        ],
        keyPlacementID: TextRecipeKeyPlacement.playhead, previewDuration: .s(1.4), posterPhase: 0.24)
}
