// OWNER: Library workstream (O1). What the built-in text animations promise as data. (The pictures
// are checked with the real engine in Tests/PhasmaIntegrationTests/TextRecipeLibraryPictures.swift.)
import Foundation
import Testing
@testable import PhasmaCore

@Suite struct TextRecipeLibraryTests {
    private let recipes = TextRecipeCatalog.all

    private func sequences(_ recipe: TextRecipe) -> [TextRangeSelector] {
        recipe.animators.flatMap(\.selectors).filter { $0.kindID == TextSelectorKind.sequence }
    }

    /// A recipe that leaves (an exit, in any family) rather than arrives.
    private func isExit(_ recipe: TextRecipe) -> Bool { recipe.familyID == "exit" || recipe.tags.contains("exit") }

    @Test func sixFamiliesOfSixRecipes() {
        #expect(TextRecipeCatalog.families.map(\.id) == ["entrance", "mechanical", "focus", "exit", "organic", "light"])
        #expect(recipes.count == 36)
        for family in TextRecipeCatalog.families {
            #expect(TextRecipeCatalog.recipes(inFamily: family.id).count == 6, "\(family.id)")
        }
    }

    @Test func idsAreUniqueAndNamedByTheirFamily() throws {
        let pattern = try Regex("^[a-z]+\\.[a-z][A-Za-z0-9]*$")
        #expect(Set(recipes.map(\.id)).count == recipes.count)
        #expect(Set(recipes.map(\.name)).count == recipes.count, "names are unique too")
        for recipe in recipes {
            #expect(recipe.id.wholeMatch(of: pattern) != nil, "\(recipe.id)")
            #expect(recipe.id.hasPrefix(recipe.familyID + "."), "\(recipe.id) is in \(recipe.familyID)")
            #expect(!recipe.tags.isEmpty && recipe.tags.allSatisfy { $0 == $0.lowercased() }, "\(recipe.id)")
            #expect(recipe.brief.hasSuffix("."), "\(recipe.id): the brief is one sentence")
        }
    }

    /// Entrances arrive from the in point; exits leave on the last frame. The one exception is a
    /// clockless selector that only picks a unit out (Last Word's "last word" mask, a manual
    /// sequence held at a constant progress).
    @Test func entrancesRevealFromTheInPointAndExitsApplyOnTheOutPoint() {
        let masks: Set<String> = ["exit.lastWord/Last Word"]
        for recipe in recipes {
            for selector in sequences(recipe) {
                guard let timing = selector.timing else {
                    Issue.record("\(recipe.id): a sequence without timing")
                    continue
                }
                if masks.contains("\(recipe.id)/\(selector.name)") {
                    #expect(timing.anchorID == TextSequenceAnchor.manual && selector.properties["progress"]?.keyframes.isEmpty == true)
                    continue
                }
                if recipe.familyID == "entrance" {
                    #expect(timing.anchorID == TextSequenceAnchor.layerIn && selector.polarityID == TextSequencePolarity.reveal, "\(recipe.id)")
                }
                if isExit(recipe) {
                    #expect(timing.anchorID == TextSequenceAnchor.layerOut && selector.polarityID == TextSequencePolarity.apply, "\(recipe.id)")
                }
            }
            if isExit(recipe), recipe.keySpan > .zero {
                #expect(recipe.keyPlacementID == TextRecipeKeyPlacement.layerOut, "\(recipe.id): an exit's keys end on the last frame")
            }
        }
    }

    /// Everything that travels does so in ems, so the motion scales with the type. (No exceptions.)
    @Test func distancesAreInEms() {
        let pixelProperties: Set<String> = ["position", "anchorPoint", "lineSpacing"]
        let allowed: [String: String] = [:]
        for recipe in recipes {
            for animator in recipe.animators {
                for id in animator.properties.keys where pixelProperties.contains(id) {
                    #expect(allowed["\(recipe.id)/\(id)"] != nil, "\(recipe.id) uses pixel \(id); use positionEm")
                }
            }
        }
    }

    /// A word-grouped animator is timed by words, so each word arrives or leaves as one beat with
    /// its punctuation (words are split at white space). The exception is a selector that only
    /// picks units out (Last Word's slip: a lines clock, masked to the last word).
    @Test func wordGroupsAreTimedByWords() {
        let allowed: Set<String> = ["exit.lastWord/Slip"]
        for recipe in recipes {
            for animator in recipe.animators where animator.groupingID == TextAnimatorGrouping.word {
                if allowed.contains("\(recipe.id)/\(animator.name)") { continue }
                for selector in animator.selectors where selector.kindID == TextSelectorKind.sequence {
                    #expect(selector.unit == .words, "\(recipe.id): \(animator.name) is word-grouped but timed by \(selector.unit)")
                }
            }
        }
    }

    /// Only effects the app registers, with the parameter ids of their contract.
    @Test func effectsAreTheRegisteredHalo() {
        let halo: Set<String> = ["coreColor", "tint", "falloff", "radius", "intensity"]
        for recipe in recipes {
            for effect in recipe.effects {
                #expect(effect.typeID == "stylize.energyHalo", "\(recipe.id) names \(effect.typeID)")
                #expect(Set(effect.params.keys).isSubset(of: halo), "\(recipe.id)")
            }
        }
    }

    /// A loop's clocks all divide its preview, so the preview (and any layer that long) loops cleanly.
    @Test func loopsAreSeamless() {
        for recipe in recipes where recipe.tags.contains("loop") {
            let preview = recipe.previewDuration.seconds
            for selector in recipe.animators.flatMap(\.selectors) {
                if selector.kindID == TextSelectorKind.wiggly {
                    let rate = selector.properties["wigglesPerSecond"]?.base.number ?? 2
                    let knots = selector.properties["loopKnots"]?.base.number ?? 0
                    #expect(knots >= 2, "\(recipe.id): \(selector.name) repeats")
                    let cycles = preview * rate / knots
                    #expect(abs(cycles - cycles.rounded()) < 1e-9 && cycles >= 1, "\(recipe.id): \(selector.name) loops within the preview")
                }
                if selector.kindID == TextSelectorKind.sequence {
                    let timing = selector.timing ?? TextSequenceTiming()
                    #expect(timing.anchorID == TextSequenceAnchor.repeat, "\(recipe.id): a loop's sequences repeat")
                    let cycles = preview / (2 * timing.duration.seconds)
                    #expect(abs(cycles - cycles.rounded()) < 1e-9 && cycles >= 1, "\(recipe.id): \(selector.name) loops within the preview")
                }
            }
        }
    }

    private func layer(_ text: String, frames: Int?, in comp: Composition) -> Layer {
        var layer = Layer.text(TextDocument(text: text), in: comp)
        if let frames { layer.outPoint = layer.inPoint + MediaTime(ticks: comp.frameRate.frameDuration.ticks * Int64(frames)) }
        return layer
    }

    @Test func everyRecipeAppliesToOneLetterAndToOneFrame() throws {
        for recipe in recipes {
            for (text, frames) in [("x", nil), ("Two lines\nof text, here.", 1), ("x", 1), ("A title", 2)] as [(String, Int?)] {
                var comp = Composition(name: "C", size: .hd1080, duration: MediaTime(seconds: 4))
                let target = layer(text, frames: frames, in: comp)
                comp.layers = [target]
                try comp.applyTextRecipe(recipe, to: target.id, at: MediaTime(seconds: 1))
                var project = Project(name: "P")
                project.compositions = [comp]
                let errors = project.validate().filter { $0.severity == .error }
                #expect(errors.isEmpty, "\(recipe.id) on “\(text)”, \(frames.map { "\($0) frame(s)" } ?? "full length"): \(errors.map(\.message))")
                let data = try #require(comp.layers[0].source.text)
                #expect(data.animators.count == recipe.animators.count)
                if frames == 1 {
                    // A one-frame layer has no room for motion: every keyed property holds its last key.
                    #expect(recipe.keyPlacementID == TextRecipeKeyPlacement.playhead
                            || data.outline?.properties.values.allSatisfy(\.keyframes.isEmpty) ?? true, "\(recipe.id)")
                }
            }
        }
    }

    /// A one-frame layer is at rest: every entrance's sequence is settled (progress 1 → weight 0)
    /// and every exit's has not started (progress 0 → weight 0), so the text reads on that frame.
    @Test func aOneFrameLayerShowsThePlainText() {
        for recipe in recipes {
            for selector in sequences(recipe) {
                guard let timing = selector.timing, [TextSequenceAnchor.layerIn, TextSequenceAnchor.layerOut].contains(timing.anchorID) else { continue }
                let p = TextSequenceMath.progress(timing, polarityID: selector.polarityID, layerTime: .zero, inPoint: .zero,
                                                  lastFrame: .zero, manualProgress: 0)
                for rank in 0..<5 {
                    let u = TextSequenceMath.unitPhase(progress: p, rank: rank, count: 5, spread: (selector.properties["spread"]?.base.number ?? 60) / 100)
                    let r = TextSequenceMath.response(selector.responseID, phase: u)
                    let w = TextSequenceMath.weight(polarityID: selector.polarityID, response: r, amount: 1)
                    #expect(w == 0, "\(recipe.id): \(selector.name) is at rest on a one-frame layer")
                }
            }
        }
    }
}
