// OWNER: Interface workstream (O2, Round 5). The text part of a saved animation preset. Core's
// `AnimationPreset` stores properties by path, and a text animator's paths contain the animator's own
// id, so such a preset could only re-apply to the layer it came from. A saved preset therefore also
// keeps the source layer's whole animators (their selectors, stored choices and keys) and outline,
// and applying it appends copies with new ids to any text layer. Presets saved before this keep
// working: they have no text part and apply exactly as before.
import Foundation
import PhasmaCore

nonisolated struct SavedTextAnimation: Hashable, Sendable, Codable {
    /// Keys relative to the preset's first key (the time that lands on the playhead).
    var animators: [TextAnimator]
    /// Nil leaves the target's outline alone; otherwise it replaces the target's outline.
    var outline: TextOutlineAppearance?

    /// The animators and outline of `layer` to save: every animator, or only those with a selected
    /// row when some are selected. Keys are shifted by `-earliest`.
    static func capture(from layer: Layer, chosenPaths: Set<PropertyPath>, earliest: MediaTime) -> SavedTextAnimation? {
        guard case .text(let data) = layer.source else { return nil }
        let chosenAnimators = Set(chosenPaths.compactMap(EditorSession.animatorID(in:)))
        let outlineChosen = chosenPaths.contains { $0.components.starts(with: ["text", "outline"]) }
        let animators = data.animators.filter { chosenPaths.isEmpty || chosenAnimators.contains($0.id) }
        let outline = chosenPaths.isEmpty || outlineChosen ? data.outline : nil
        guard !animators.isEmpty || outline != nil else { return nil }
        func shift(_ property: inout AnimatedProperty) {
            for k in property.keyframes.indices { property.keyframes[k].time = property.keyframes[k].time - earliest }
        }
        var saved = SavedTextAnimation(animators: animators.map { animator in
            var copy = animator
            copy.editAllProperties(shift)
            return copy
        }, outline: outline)
        saved.outline?.properties.editAll(shift)
        return saved
    }

    /// Appends the animators (new animator, selector and key ids; keys from `time`) and sets the
    /// outline on the text layer `layerID`. Other layers are left alone.
    func apply(to layerID: UUID, in composition: inout Composition, at time: MediaTime) {
        let rate = composition.frameRate
        let time = rate.round(time)
        composition.updateLayer(layerID) { layer in
            guard case .text(var data) = layer.source else { return }
            let start = layer.startTime
            func timed(_ property: inout AnimatedProperty) {
                var byTime: [MediaTime: Keyframe] = [:]
                for old in property.keyframes {
                    var key = old
                    key.id = UUID()
                    key.time = rate.round(time + key.time) - start
                    byTime[key.time] = key
                }
                property.keyframes = byTime.values.sorted { $0.time < $1.time }
            }
            for var animator in animators {
                animator.id = UUID()
                for s in animator.selectors.indices { animator.selectors[s].id = UUID() }
                animator.editAllProperties(timed)
                data.animators.append(animator)
            }
            if var outline {
                outline.properties.editAll(timed)
                data.outline = outline
            }
            layer.source = .text(data)
        }
    }
}

nonisolated extension TextAnimator {
    /// Every property the animator and its selectors store.
    mutating func editAllProperties(_ edit: (inout AnimatedProperty) -> Void) {
        properties.editAll(edit)
        for s in selectors.indices { selectors[s].properties.editAll(edit) }
    }
}

nonisolated extension Dictionary where Value == AnimatedProperty {
    mutating func editAll(_ edit: (inout AnimatedProperty) -> Void) {
        for key in Array(keys) { if var value = self[key] { edit(&value); self[key] = value } }
    }
}

nonisolated extension Layer {
    /// True when the layer is text with animators or an outline (a preset can be saved from it even
    /// with no keyframes: sequence selectors time themselves).
    var hasTextAnimation: Bool {
        guard case .text(let data) = source else { return false }
        return !data.animators.isEmpty || data.outline != nil
    }
}
