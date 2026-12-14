// OWNER: Shell workstream (W8). Effects (apply, remove, reorder, enable, reset, rename, duplicate), masks
// (new from a shape, invert, mode, lock, delete) and animation presets (save, apply, delete).
import Foundation
import PhasmaCore

public enum MaskShape: String, Sendable, CaseIterable {
    case rectangle, ellipse
}

extension EditorSession {
    // MARK: Effects

    /// Applies `descriptorID` to every editable selected layer (or `layerIDs`), after its existing effects.
    @discardableResult
    public func applyEffect(_ descriptorID: String, to layerIDs: Set<UUID>? = nil) -> [UUID] {
        guard let descriptor = EffectCatalog.descriptor(for: descriptorID) else {
            statusMessage = "That effect isn't available."
            return []
        }
        let chosen = layerIDs ?? editableLayerIDs
        var ids = chosen
        guard !ids.isEmpty, let composition else { return [] }
        // A text animation goes on text layers only; anything else is refused, with the reason.
        if descriptor.kind == .text {
            ids = ids.filter { composition.layer($0)?.source.text != nil }
            guard !ids.isEmpty else {
                statusMessage = TextEffectReason.needsText
                return []
            }
        }
        var created: [UUID] = []
        let ok = editComposition("Apply \(descriptor.name)") { comp in
            for id in comp.layers.map(\.id) where ids.contains(id) {
                guard let layer = comp.layer(id), !layer.switches.isLocked else { continue }
                var effect = descriptor.makeInstance()
                let siblings = layer.effects.filter { $0.typeID == descriptor.id }.count
                effect.name = siblings == 0 ? descriptor.name : "\(descriptor.name) \(siblings + 1)"
                comp.addEffect(effect, to: id)
                created.append(effect.id)
            }
        }
        guard ok, !created.isEmpty else { return [] }
        extras.noteRecentEffect(descriptor.id)
        var next = Selection()
        next.layerIDs = chosen.intersection(Set(composition.layers.map(\.id)))
        next.effectIDs = Set(created)
        selection = next
        // Effect Controls comes forward with the new effect's parameters (`WorkspaceState.follow`).
        extras.effectControlsRequest += 1
        return created
    }

    public func applyEffectProblem(_ descriptorID: String?) -> String? {
        if let descriptorID, EffectCatalog.descriptor(for: descriptorID)?.kind == .text, composition != nil {
            let text = selectedLayers.filter { $0.source.text != nil }
            if text.isEmpty { return TextEffectReason.needsText }
            return text.allSatisfy(\.switches.isLocked) ? CommandReason.locked : nil
        }
        if let problem = layerProblem { return problem }
        if let descriptorID, EffectCatalog.descriptor(for: descriptorID)?.kind == .audio,
           !editableLayers.contains(where: \.hasAudioProperties) {
            return "Audio effects apply to layers with sound."
        }
        return nil
    }

    /// Effect ▸ Remove All (⇧⌘E).
    public func removeAllEffects() {
        editSelectedLayers("Remove All Effects") { layer, _ in layer.effects.removeAll() }
        var next = selection
        next.effectIDs = []
        selection = next
    }

    public func removeSelectedEffects() {
        let pairs = selectedEffects
        guard !pairs.isEmpty else { return }
        editComposition(pairs.count == 1 ? "Delete Effect" : "Delete Effects") { comp in
            for (layerID, effects) in Dictionary(grouping: pairs, by: \.layerID) { comp.removeEffects(Set(effects.map(\.effect.id)), from: layerID) }
        }
        var next = selection
        next.effectIDs = []
        selection = next
    }

    public func removeEffect(_ effectID: UUID, from layerID: UUID) {
        editComposition("Delete Effect") { $0.removeEffects([effectID], from: layerID) }
    }

    func duplicateSelectedEffects() {
        let pairs = selectedEffects
        var created: Set<UUID> = []
        editComposition("Duplicate Effect") { comp in
            for (layerID, effect) in pairs {
                guard let index = comp.layer(layerID)?.effects.firstIndex(where: { $0.id == effect.id }) else { continue }
                var copy = effect
                copy.id = UUID()
                copy.name = Composition.duplicateEffectName(effect.name)
                comp.addEffect(copy, to: layerID, at: index + 1)
                created.insert(copy.id)
            }
        }
        var next = selection
        next.effectIDs = created
        selection = next
    }

    /// Moves an effect to `index` in its layer's list (drag in the effect controls; ⌥↑ ⌥↓).
    public func moveEffect(_ effectID: UUID, of layerID: UUID, to index: Int) {
        editComposition("Reorder Effects") { $0.moveEffect(effectID, to: index, in: layerID) }
    }

    public func moveEffect(_ effectID: UUID, of layerID: UUID, by step: Int) {
        guard let current = composition?.layer(layerID)?.effects.firstIndex(where: { $0.id == effectID }) else { return }
        moveEffect(effectID, of: layerID, to: current + step)
    }

    public func setEffectEnabled(_ effectID: UUID, of layerIDs: Set<UUID>, enabled: Bool) {
        editComposition(enabled ? "Effect On" : "Effect Off") { comp in
            for id in layerIDs {
                comp.updateLayer(id) { layer in
                    if let i = layer.effects.firstIndex(where: { $0.id == effectID }) { layer.effects[i].isEnabled = enabled }
                }
            }
        }
    }

    /// Every parameter back to its default (keys and expressions go).
    public func resetEffect(_ effectID: UUID, of layerID: UUID) {
        guard let effect = composition?.layer(layerID)?.effects.first(where: { $0.id == effectID }),
              let descriptor = EffectCatalog.descriptor(for: effect.typeID) else { return }
        editComposition("Reset \(effect.name.isEmpty ? descriptor.name : effect.name)") { comp in
            comp.updateLayer(layerID) { layer in
                guard let i = layer.effects.firstIndex(where: { $0.id == effectID }) else { return }
                layer.effects[i].params = descriptor.makeInstance().params
            }
        }
    }

    public func renameEffect(_ effectID: UUID, of layerID: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        editComposition("Rename Effect") { comp in
            comp.updateLayer(layerID) { layer in
                if let i = layer.effects.firstIndex(where: { $0.id == effectID }) { layer.effects[i].name = trimmed }
            }
        }
    }

    public var effectSelectionProblem: String? {
        guard composition != nil else { return CommandReason.noComposition }
        return selectedEffects.isEmpty ? CommandReason.noEffect : nil
    }

    // MARK: Masks

    /// Layer ▸ Mask ▸ New Mask: a mask over each selected layer's whole content (rectangle or ellipse).
    public func newMask(_ shape: MaskShape = .rectangle) {
        guard let compositionID = activeCompositionID else { return }
        let time = currentTime
        let evaluator = preview.evaluator
        var created: Set<UUID> = []
        editSelectedLayers("New Mask") { layer, _ in
            guard layer.source.hasPicture else { return }
            let bounds = evaluator.contentBounds(of: layer.id, in: compositionID, at: time)
            guard !bounds.isEmpty else { return }
            let path: BezierPath = shape == .rectangle ? .rectangle(bounds) : .ellipse(in: bounds)
            let mask = Mask(name: "Mask \(layer.masks.count + 1)", path: path)
            layer.masks.append(mask)
            created.insert(mask.id)
        }
        if !created.isEmpty {
            var next = selection
            next.maskIDs = created
            selection = next
        }
    }

    public var newMaskProblem: String? {
        if let problem = layerProblem { return problem }
        return editableLayers.contains(where: \.source.hasPicture) ? nil : "Nulls and cameras have no picture to mask."
    }

    /// The selected masks, or every mask of the selected layers when no mask is selected.
    private var targetMasks: [(layerID: UUID, mask: Mask)] {
        let chosen = selectedMasks
        return chosen.isEmpty ? editableLayers.flatMap { layer in layer.masks.map { (layer.id, $0) } } : chosen
    }

    private func updateMasks(_ name: String, _ body: @escaping (inout Mask) -> Void) {
        let targets = targetMasks
        guard !targets.isEmpty else { return }
        editComposition(name) { comp in
            for (layerID, mask) in targets {
                comp.updateLayer(layerID) { layer in
                    if let i = layer.masks.firstIndex(where: { $0.id == mask.id }) { body(&layer.masks[i]) }
                }
            }
        }
    }

    /// ⇧⌘I.
    public func toggleMaskInverted() {
        let invert = targetMasks.contains { !$0.mask.isInverted }
        updateMasks("Invert Mask") { $0.isInverted = invert }
    }

    public func setMaskMode(_ mode: MaskMode) { updateMasks("Mask Mode") { $0.mode = mode } }

    public func toggleMaskLocked() {
        let lock = targetMasks.contains { !$0.mask.isLocked }
        updateMasks(lock ? "Lock Mask" : "Unlock Mask") { $0.isLocked = lock }
    }

    public func removeSelectedMasks() {
        let targets = targetMasks.filter { !$0.mask.isLocked }
        guard !targets.isEmpty else { return }
        editComposition(targets.count == 1 ? "Delete Mask" : "Delete Masks") { comp in
            for (layerID, masks) in Dictionary(grouping: targets, by: \.layerID) { comp.removeMasks(Set(masks.map(\.mask.id)), from: layerID) }
        }
        var next = selection
        next.maskIDs = []
        selection = next
    }

    func duplicateSelectedMasks() {
        let targets = selectedMasks
        editComposition("Duplicate Mask") { comp in
            for (layerID, mask) in targets {
                var copy = mask
                copy.id = UUID()
                copy.name = Composition.duplicateEffectName(mask.name)
                comp.addMask(copy, to: layerID)
            }
        }
    }

    public var maskProblem: String? {
        if let problem = layerProblem { return problem }
        return targetMasks.isEmpty ? "The selected layers have no masks." : nil
    }

    // MARK: Presets

    /// Animation ▸ Save Animation Preset: the lead layer's selected properties (every animated property
    /// with none selected) with their keys and expressions, and its selected effects (all of them with
    /// none selected). From a text layer, its animators (those with a selected row, or all) and its
    /// outline are kept whole, so the preset re-creates them on any text layer.
    @discardableResult
    public func saveAnimationPreset(named name: String) -> UUID? {
        guard let layer = leadLayer else { return nil }
        let chosenPaths = Set(selectedPropertyAddresses.filter { $0.layerID == layer.id }.map(\.path))
        // Keys are kept relative to the layer's earliest key, which lands at the playhead when applied.
        let earliest = layer.animatedProperties().compactMap { $0.property.keyframes.first?.time }.min() ?? .zero
        func relative(_ property: AnimatedProperty) -> AnimatedProperty {
            var copy = property
            for k in copy.keyframes.indices { copy.keyframes[k].time = copy.keyframes[k].time - earliest }
            return copy
        }
        let candidates: [(PropertyPath, AnimatedProperty)] = chosenPaths.isEmpty
            ? layer.animatedProperties().map { ($0.path, $0.property) }
            : chosenPaths.compactMap { path in layer.property(at: path).map { (path, $0) } }
        var properties: [PropertyPath: AnimatedProperty] = [:]
        // A text animator's paths name the animator's own id: those travel as whole animators instead.
        let text = SavedTextAnimation.capture(from: layer, chosenPaths: chosenPaths, earliest: earliest)
        for (path, property) in candidates where path.first != "effects" && path.first != "masks" {
            if text != nil, path.first == "text", path.components.count > 1, ["animators", "outline"].contains(path.components[1]) { continue }
            properties[path] = relative(property)
        }
        let chosenEffects = layer.effects.filter { selection.effectIDs.contains($0.id) }
        let effects = (chosenEffects.isEmpty ? layer.effects : chosenEffects).map { effect -> EffectInstance in
            var copy = effect
            for (key, param) in copy.params { copy.params[key] = relative(param) }
            return copy
        }
        let masks = layer.masks.filter { selection.maskIDs.contains($0.id) }.map { mask -> Mask in
            var copy = mask
            copy.path = relative(copy.path)
            copy.feather = relative(copy.feather)
            copy.opacity = relative(copy.opacity)
            copy.expansion = relative(copy.expansion)
            return copy
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let preset = AnimationPreset(name: trimmed.isEmpty ? "\(layer.name) Preset" : trimmed, properties: properties, effects: effects, masks: masks)
        guard !preset.properties.isEmpty || !preset.effects.isEmpty || !preset.masks.isEmpty || text != nil else {
            statusMessage = "“\(layer.name)” has nothing animated to save."
            return nil
        }
        let saved = SavedAnimationPreset(preset: preset, text: text)
        extras.presets.append(saved)
        extras.savePresets()
        statusMessage = "Saved the preset “\(preset.name)”."
        return saved.id
    }

    /// Applies a preset (Core's `AnimationPreset.apply`) to every editable selected layer, its first key
    /// at the playhead.
    public func applyAnimationPreset(_ presetID: UUID, to layerIDs: Set<UUID>? = nil) {
        guard let saved = extras.presets.first(where: { $0.id == presetID }) else { return }
        let ids = layerIDs ?? editableLayerIDs
        guard !ids.isEmpty else { return }
        let time = playheadFrame
        editComposition("Apply Animation Preset") { comp in
            for id in ids {
                guard let layer = comp.layer(id), !layer.switches.isLocked else { continue }
                saved.preset.apply(to: id, in: &comp, at: time)
                saved.text?.apply(to: id, in: &comp, at: time)
            }
        }
    }

    public func deleteAnimationPreset(_ presetID: UUID) {
        extras.presets.removeAll { $0.id == presetID }
        extras.savePresets()
    }
}

extension Composition {
    /// "Blur" → "Blur 2", "Blur 2" → "Blur 3".
    static func duplicateEffectName(_ name: String) -> String {
        let parts = name.split(separator: " ", omittingEmptySubsequences: false)
        if let last = parts.last, let number = Int(last), parts.count > 1 { return parts.dropLast().joined(separator: " ") + " \(number + 1)" }
        return name + " 2"
    }
}
