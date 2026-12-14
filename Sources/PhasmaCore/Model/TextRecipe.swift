// OWNER: lead (contract). What a built-in text animation is and how it is applied. The recipes
// themselves are values in `Sources/PhasmaCore/Recipes/` (the Library workstream's).
import Foundation

/// A family in the text animation browser.
public struct TextRecipeFamily: Hashable, Sendable, Identifiable {
    /// Stable: recipes name their family by it.
    public var id: String
    public var name: String
    /// One line under the family's name in the browser.
    public var summary: String

    public init(id: String, name: String, summary: String) {
        self.id = id
        self.name = name
        self.summary = summary
    }
}

/// Where a recipe's own keyframes go on the layer it is applied to. (Sequence selectors need no
/// placement: their clock is anchored by `TextSequenceTiming`.)
public enum TextRecipeKeyPlacement {
    /// The recipe's time 0 is the layer's in point.
    public static let layerIn = "in"
    /// The recipe's last keyframe lands on the layer's last visible frame.
    public static let layerOut = "out"
    /// The recipe's time 0 is the playhead.
    public static let playhead = "playhead"
}

/// A built-in text animation or look: ordinary animators, selectors, outline values and effects.
///
/// Applying a recipe copies them onto the layer with new ids. Nothing in the project refers back to
/// the recipe: what was applied is fully editable, and renaming, changing or removing a recipe later
/// changes no project. A recipe is data only: every recipe uses the same evaluator, with no
/// per-recipe code.
///
/// Authoring rules (the Library workstream's): distances in ems (`positionEm`, `widthEm`) so the
/// motion scales with the type; timing by sequence selectors anchored to the layer's in or out point
/// so it adapts to the text's length and the layer's trims; keyframes only where a property itself
/// must change over time, in recipe time starting at 0.
public struct TextRecipe: Hashable, Sendable, Identifiable {
    /// Stable once shipped, dotted lower camel case: "entrance.baselineRise".
    public var id: String
    /// Raised whenever the recipe's values change (the browser's preview cache is keyed by it).
    public var version: Int
    public var name: String
    /// A `TextRecipeFamily.id`.
    public var familyID: String
    /// Lower-case search words beyond the name ("typewriter", "bounce", "neon").
    public var tags: [String]
    /// One sentence saying what the motion does, shown in the browser.
    public var brief: String
    /// Appended to the layer's animators, in order.
    public var animators: [TextAnimator]
    /// Outline values by `TextOutlineAppearance.specs` id. Nil leaves the layer's outline alone;
    /// otherwise the layer gets an outline if it has none and these entries replace its entries.
    public var outline: [String: AnimatedProperty]?
    /// Appended to the layer's effects, in order.
    public var effects: [EffectInstance]
    /// A `TextRecipeKeyPlacement` id, for the recipe's own keyframes.
    public var keyPlacementID: String
    /// How long the browser's preview layer is.
    public var previewDuration: MediaTime
    /// Where in the preview the still picture is taken, 0…1 (the most telling moment, not the rest pose).
    public var posterPhase: Double

    public init(id: String, version: Int = 1, name: String, familyID: String, tags: [String] = [], brief: String,
                animators: [TextAnimator] = [], outline: [String: AnimatedProperty]? = nil, effects: [EffectInstance] = [],
                keyPlacementID: String = TextRecipeKeyPlacement.layerIn, previewDuration: MediaTime = MediaTime(seconds: 2),
                posterPhase: Double = 0.35) {
        self.id = id
        self.version = version
        self.name = name
        self.familyID = familyID
        self.tags = tags
        self.brief = brief
        self.animators = animators
        self.outline = outline
        self.effects = effects
        self.keyPlacementID = keyPlacementID
        self.previewDuration = previewDuration
        self.posterPhase = posterPhase
    }

    /// The latest time any of the recipe's own keyframes sits at (recipe time), or zero.
    public var keySpan: MediaTime {
        var latest = MediaTime.zero
        forEachProperty { property in
            if let last = property.keyframes.map(\.time).max() { latest = max(latest, last) }
        }
        return latest
    }

    private func forEachProperty(_ visit: (AnimatedProperty) -> Void) {
        for animator in animators {
            animator.properties.values.forEach(visit)
            for selector in animator.selectors { selector.properties.values.forEach(visit) }
        }
        outline?.values.forEach(visit)
        for effect in effects { effect.params.values.forEach(visit) }
    }
}

/// Every built-in recipe. The browser lists `families` in order with their recipes in catalog order.
public enum TextRecipeCatalog {
    public static var families: [TextRecipeFamily] { TextRecipeLibrary.families }
    public static var all: [TextRecipe] { TextRecipeLibrary.recipes }

    private static let byID: [String: TextRecipe] = Dictionary(TextRecipeLibrary.recipes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

    public static func recipe(_ id: String) -> TextRecipe? { byID[id] }

    public static func recipes(inFamily familyID: String) -> [TextRecipe] { all.filter { $0.familyID == familyID } }
}

extension Composition {
    /// Applies a recipe to a text layer: one pure edit (commit it through the session for one undo step).
    ///
    /// - The recipe's animators are appended after the layer's own, with new animator, selector and
    ///   keyframe ids. The source text, its style runs, path options, masks and existing animators
    ///   are untouched.
    /// - `outline`, when the recipe has one: the layer gets an outline if it has none, and the
    ///   recipe's entries replace the same-named entries; other entries stay.
    /// - The recipe's effects are appended with new ids.
    /// - The recipe's keyframes (recipe time from 0) are placed by `keyPlacementID`: `in` at the
    ///   layer's in point, `out` so the last one lands on the last visible frame, `playhead` at
    ///   `playhead` rounded to a frame. With the two edge placements, a recipe whose keys span more
    ///   than the layer's visible length is compressed to fit (times scaled, ease speeds divided);
    ///   on a one-frame layer every keyed property holds its last key's value (the settled pose).
    ///
    /// Throws when the layer is missing or isn't a text layer.
    public mutating func applyTextRecipe(_ recipe: TextRecipe, to layerID: UUID, at playhead: MediaTime) throws {
        guard let index = layerIndex(layerID) else { throw PhasmaError("The layer to animate is no longer in the composition.") }
        guard case .text(var data) = layers[index].source else {
            throw PhasmaError("“\(recipe.name)” animates text. Select a text layer to apply it.")
        }
        let layer = layers[index]
        let rate = frameRate
        let first = layer.inPoint - layer.startTime
        let last = layer.outPoint - rate.frameDuration - layer.startTime
        let visible = max(last.ticks - first.ticks, 0)
        let span = recipe.keySpan.ticks
        let edge = recipe.keyPlacementID != TextRecipeKeyPlacement.playhead
        let factor = edge && span > visible && span > 0 ? Double(visible) / Double(span) : 1
        let base: MediaTime
        switch recipe.keyPlacementID {
        case TextRecipeKeyPlacement.playhead: base = rate.round(playhead) - layer.startTime
        case TextRecipeKeyPlacement.layerOut: base = last - MediaTime(ticks: Int64((Double(span) * factor).rounded()))
        default: base = first
        }
        func place(_ property: inout AnimatedProperty) {
            guard !property.keyframes.isEmpty else { return }
            if factor == 0 {
                // No room for motion: the settled pose.
                if let settled = property.keyframes.max(by: { $0.time < $1.time }) { property.base = settled.value }
                property.keyframes = []
                return
            }
            property.keyframes = AnimatedProperty.sortedUnique(property.keyframes.map { old in
                var key = old
                key.id = UUID()
                key.time = base + key.time.scaled(by: factor)
                if factor != 1 {
                    key.easeIn = key.easeIn.map { TemporalEase(influence: $0.influence, speed: $0.speed / factor) }
                    key.easeOut = key.easeOut.map { TemporalEase(influence: $0.influence, speed: $0.speed / factor) }
                }
                return key
            })
        }
        for var animator in recipe.animators {
            animator.id = UUID()
            for i in animator.selectors.indices { animator.selectors[i].id = UUID() }
            animator.mapProperties(place)
            data.animators.append(animator)
        }
        if let patch = recipe.outline {
            var outline = data.outline ?? TextOutlineAppearance()
            for (id, value) in patch where TextOutlineAppearance.specs.contains(where: { $0.id == id }) {
                var property = value
                place(&property)
                outline.properties[id] = property
            }
            data.outline = outline
        }
        layers[index].source = .text(data)
        for var effect in recipe.effects {
            effect.id = UUID()
            effect.params.editValues(place)
            addEffect(effect, to: layerID)
        }
    }
}
