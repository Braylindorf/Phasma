// OWNER: Library workstream (O1). Contour & Light: outlines that draw on and glow.
//
// The outline (`TextOutlineAppearance`) belongs to the whole layer, so its draw-on is keyframed
// (placed from the in point, or ending on the last frame for the exit) and every contour of every
// letter draws at once. Outline widths are ems; the Energy Halo's radius is pixels (Render's unit).
import Foundation

enum LightRecipes {
    static let all: [TextRecipe] = [liveWire, draftToInk, travelingFilament, afterburn, glassEdge, etchedSignal]

    static let cool = RGBAColor(red: 0.25, green: 0.8, blue: 1.0)
    static let spring = TextSequenceResponse.spring
    static let ease = TextSequenceResponse.ease

    static let liveWire = TextRecipe(
        id: "light.liveWire", name: "Live Wire", familyID: "light", tags: ["neon", "outline", "write on", "glow", "energy", "look"],
        brief: "A bright filament writes around every letter and stays lit, the letterforms left hollow inside a cool glow.",
        outline: [
            "end": .keyed([RecipeKey(0, 0, out: .ease(0.3, speed: 90)), RecipeKey(1.8, 100, in: .ease(0.6))]),
            "widthEm": .number(0.03),
            "color": .color(1, 1, 1),
            "fillOpacity": .number(0),
        ],
        effects: [.energyHalo(tint: cool, falloff: 0.6, radius: .number(40),
                              intensity: .keyed([RecipeKey(0, 160, out: .ease(0.3)), RecipeKey(1.8, 440, in: .ease(0.4), out: .ease(0.4)),
                                                 RecipeKey(2.4, 360, in: .ease(0.5))]))],
        previewDuration: .s(2.6), posterPhase: 0.3)

    static let draftToInk = TextRecipe(
        id: "light.draftToInk", version: 2, name: "Draft to Ink", familyID: "light", tags: ["outline", "draw", "blueprint", "fill", "write on"],
        brief: "Fine blue construction lines trace every letter, then solid ink floods in and the lines withdraw.",
        animators: [
            TextAnimator(name: "Settle", selectors: [.arrive(.charactersExcludingSpaces, over: 1.8, spread: 40, response: ease)],
                         properties: ["positionEm": .vec2(0, 0.03)]),
        ],
        outline: [
            "end": .keyed([RecipeKey(0, 0, out: .ease(0.2, speed: 80)), RecipeKey(1.2, 100, in: .ease(0.5))]),
            "widthEm": .keyed([RecipeKey(0, 0.02), RecipeKey(1.3, 0.02, out: .ease(0.5)), RecipeKey(2.0, 0, in: .ease(0.6))]),
            "color": .color(0.25, 0.55, 1),
            "fillOpacity": .keyed([RecipeKey(0, 0), RecipeKey(1.0, 0, out: .ease(0.4)), RecipeKey(1.7, 100, in: .ease(0.6))]),
        ],
        previewDuration: .s(2.4), posterPhase: 0.5)

    static let travelingFilament = TextRecipe(
        id: "light.travelingFilament", name: "Traveling Filament", familyID: "light", tags: ["outline", "spark", "trace", "glow", "accent"],
        brief: "A short, hot filament runs once around every letter's contour over dimmed type, then the type comes back up and the glow dies.",
        outline: [
            "end": .keyed([RecipeKey(0.15, 0, out: .ease(0.3)), RecipeKey(1.75, 100, in: .ease(0.3))]),
            "start": .keyed([RecipeKey(0.4, 0, out: .ease(0.3)), RecipeKey(2.0, 100, in: .ease(0.3))]),
            "widthEm": .number(0.04),
            "color": .color(1, 0.97, 0.9),
            "fillOpacity": .keyed([RecipeKey(0, 100, out: .ease(0.5)), RecipeKey(0.35, 12, in: .ease(0.5)), RecipeKey(1.7, 12, out: .ease(0.5)),
                                   RecipeKey(2.2, 100, in: .ease(0.6))]),
        ],
        effects: [.energyHalo(tint: RGBAColor(red: 1, green: 0.62, blue: 0.25), falloff: 0.8, radius: .number(28),
                              intensity: .keyed([RecipeKey(0, 0, out: .ease(0.4)), RecipeKey(0.4, 300, in: .ease(0.4)), RecipeKey(1.8, 300, out: .ease(0.4)),
                                                 RecipeKey(2.2, 0, in: .ease(0.6))]))],
        previewDuration: .s(2.6), posterPhase: 0.4)

    /// An exit: keyed to end on the layer's last frame.
    static let afterburn = TextRecipe(
        id: "light.afterburn", name: "Afterburn", familyID: "light", tags: ["exit", "burn", "outline", "glow", "fire"],
        brief: "The ink burns out first, leaving a white-hot edge around each letter that cools to ember red as it erases from its tail.",
        outline: [
            "widthEm": .keyed([RecipeKey(0, 0), RecipeKey(0.25, 0.03, in: .ease(0.5)), RecipeKey(1.3, 0.022)]),
            "start": .keyed([RecipeKey(0.45, 0, out: .ease(0.5)), RecipeKey(1.3, 100, in: .ease(0.2, speed: 60))]),
            "color": AnimatedProperty(.color(.white), keyframes: [
                Keyframe(time: .s(0.2), value: .color(RGBAColor(red: 1, green: 0.95, blue: 0.8))),
                Keyframe(time: .s(0.7), value: .color(RGBAColor(red: 1, green: 0.55, blue: 0.15))),
                Keyframe(time: .s(1.3), value: .color(RGBAColor(red: 0.7, green: 0.08, blue: 0.04))),
            ]),
            "fillOpacity": .keyed([RecipeKey(0, 100, out: .ease(0.3)), RecipeKey(0.4, 0, in: .ease(0.5))]),
        ],
        effects: [.energyHalo(tint: RGBAColor(red: 1, green: 0.4, blue: 0.1), falloff: 0.7, radius: .number(32),
                              intensity: .keyed([RecipeKey(0, 0), RecipeKey(0.3, 380, in: .ease(0.4)), RecipeKey(1.3, 0, in: .ease(0.5))]))],
        keyPlacementID: TextRecipeKeyPlacement.layerOut, previewDuration: .s(2), posterPhase: 0.62)

    /// No per-letter opacity: a glyph with both a fill and an outline at partial opacity is drawn
    /// as its own group, which costs about 0.12 ms of encoding per letter. Scale from zero instead.
    static let glassEdge = TextRecipe(
        id: "light.glassEdge", version: 2, name: "Glass Edge", familyID: "light", tags: ["glass", "rim", "translucent", "words", "scale", "premium"],
        brief: "Words swell into place as translucent glass; a bright rim catches their edges as they settle, then fades as the glass turns solid.",
        animators: [
            TextAnimator(name: "Swell", selectors: [.arrive(.words, over: 1.3, spread: 50, response: spring, damping: 0.62, bounces: 1.4)],
                         groupingID: TextAnimatorGrouping.word, properties: ["scale": .vec2(0, 0), "anchorPointEm": .vec2(0, -0.35)]),
        ],
        outline: [
            "widthEm": .keyed([RecipeKey(0, 0.022), RecipeKey(1.4, 0.022, out: .ease(0.5)), RecipeKey(2.1, 0, in: .ease(0.6))]),
            "color": .color(1, 1, 1, 0.95),
            "fillOpacity": .keyed([RecipeKey(0, 22), RecipeKey(1.2, 22, out: .ease(0.5)), RecipeKey(2.0, 100, in: .ease(0.6))]),
        ],
        effects: [.energyHalo(tint: RGBAColor(red: 0.75, green: 0.88, blue: 1), falloff: 1, radius: .number(18),
                              intensity: .keyed([RecipeKey(0, 0), RecipeKey(0.9, 140, in: .ease(0.4), out: .ease(0.4)), RecipeKey(2.1, 0, in: .ease(0.6))]))],
        previewDuration: .s(2.6), posterPhase: 0.28)

    static let etchedSignal = TextRecipe(
        id: "light.etchedSignal", name: "Etched Signal", familyID: "light", tags: ["outline", "engrave", "glow", "resolve", "look"],
        brief: "A broad, dim inscription tightens into a fine, bright engraved line, the letters left as a faint plate inside it, glowing.",
        outline: [
            "widthEm": .keyed([RecipeKey(0, 0.14, out: .ease(0.2, speed: -0.2)), RecipeKey(1.8, 0.014, in: .ease(0.7))]),
            "color": AnimatedProperty(.color(.white), keyframes: [
                Keyframe(time: .zero, value: .color(RGBAColor(red: 0.55, green: 0.85, blue: 1, alpha: 0.18)), interpolationOut: .bezier, easeOut: [.ease(0.3)]),
                Keyframe(time: .s(1.8), value: .color(RGBAColor(red: 0.92, green: 0.98, blue: 1, alpha: 1)), interpolationIn: .bezier, easeIn: [.ease(0.7)]),
            ]),
            "fillOpacity": .keyed([RecipeKey(0, 0), RecipeKey(1.2, 0, out: .ease(0.5)), RecipeKey(2.0, 16, in: .ease(0.6))]),
        ],
        effects: [.energyHalo(tint: cool, falloff: 0.5, radius: .keyed([RecipeKey(0, 90, out: .ease(0.3)), RecipeKey(1.8, 30, in: .ease(0.7))]),
                              intensity: .keyed([RecipeKey(0, 40, out: .ease(0.3)), RecipeKey(1.8, 320, in: .ease(0.7))]))],
        previewDuration: .s(2.4), posterPhase: 0.35)
}
