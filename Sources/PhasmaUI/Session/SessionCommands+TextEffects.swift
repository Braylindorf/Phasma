// OWNER: Interface workstream (U1, Round 5B). What Effect Controls does to a text layer's animation:
// Convert to Animators (`Composition.convertTextEffectToAnimators`), a stored animator's switch, name,
// order and removal, the outline's removal, effects reordered within their kind (text effects among
// themselves, picture effects among themselves: text effects always act on the characters first), and
// a look written into an effect's parameters in one edit. Each is one undo step.
import Foundation
import PhasmaCore

enum TextEffectReason {
    static let needsText = "Text animations need a text layer."
    static let textActsFirst = "Text animations act on the characters before any picture effect, whatever their order."
}

extension EditorSession {
    // MARK: Convert to Animators

    /// Why the text effect can't become plain animators now, or nil (the contract's own refusals).
    func convertTextEffectProblem(_ effectID: UUID, of layerID: UUID) -> String? {
        guard var composition else { return CommandReason.noComposition }
        if composition.layer(layerID)?.switches.isLocked == true { return CommandReason.locked }
        do {
            try composition.convertTextEffectToAnimators(effect: effectID, layer: layerID)
            return nil
        } catch {
            return "\(error)"
        }
    }

    /// "Convert to Animators" in a text effect's menu: one undo step. Returns the reason it was
    /// refused, or nil when it converted. The new animators' rows are shown in the timeline.
    @discardableResult
    func convertTextEffectToAnimators(_ effectID: UUID, of layerID: UUID) -> String? {
        if let problem = convertTextEffectProblem(effectID, of: layerID) { return problem }
        let before = Set(composition?.layer(layerID)?.source.text?.animators.map(\.id) ?? [])
        let name = composition?.layer(layerID)?.effects.first { $0.id == effectID }?.name ?? "Animation"
        var failure: String?
        editComposition("Convert “\(name)” to Animators") { comp in
            do { try comp.convertTextEffectToAnimators(effect: effectID, layer: layerID) } catch { failure = "\(error)" }
        }
        if let failure { return failure }
        var next = selection
        next.effectIDs.remove(effectID)
        if next != selection { selection = next }
        let added = (composition?.layer(layerID)?.source.text?.animators ?? []).filter { !before.contains($0.id) }
        revealTextPaths(added.reduce(into: Set<PropertyPath>()) { $0.formUnion(Self.revealPaths(of: $1)) }, layers: [layerID])
        return nil
    }

    // MARK: Stored animators

    private func updateTextData(_ name: String, layer layerID: UUID, _ body: @escaping (inout TextLayerData) -> Void) {
        guard let layer = composition?.layer(layerID), !layer.switches.isLocked else {
            if composition?.layer(layerID)?.switches.isLocked == true { statusMessage = CommandReason.locked }
            return
        }
        editComposition(name) { comp in
            comp.updateLayer(layerID) { layer in
                guard case .text(var data) = layer.source else { return }
                body(&data)
                layer.source = .text(data)
            }
        }
    }

    func setTextAnimatorEnabled(_ animatorID: UUID, of layerID: UUID, enabled: Bool) {
        updateTextData(enabled ? "Animator On" : "Animator Off", layer: layerID) { data in
            if let i = data.animators.firstIndex(where: { $0.id == animatorID }) { data.animators[i].isEnabled = enabled }
        }
    }

    func renameTextAnimator(_ animatorID: UUID, of layerID: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        updateTextData("Rename Animator", layer: layerID) { data in
            if let i = data.animators.firstIndex(where: { $0.id == animatorID }) { data.animators[i].name = trimmed }
        }
    }

    func removeTextAnimator(_ animatorID: UUID, from layerID: UUID) {
        updateTextData("Delete Animator", layer: layerID) { data in data.animators.removeAll { $0.id == animatorID } }
    }

    /// Moves a stored animator up (−1) or down (+1) among the layer's animators.
    func moveTextAnimator(_ animatorID: UUID, of layerID: UUID, by step: Int) {
        guard let animators = composition?.layer(layerID)?.source.text?.animators,
              let from = animators.firstIndex(where: { $0.id == animatorID }), animators.indices.contains(from + step) else { return }
        updateTextData("Reorder Animators", layer: layerID) { data in
            guard let i = data.animators.firstIndex(where: { $0.id == animatorID }) else { return }
            data.animators.swapAt(i, i + step)
        }
    }

    /// The outline section's Remove Outline (this layer only).
    func removeTextOutline(from layerID: UUID) {
        updateTextData("Remove Outline", layer: layerID) { $0.outline = nil }
    }

    // MARK: Reordering within a kind

    /// Moves an effect in Effect Controls: dropped on `targetID`'s header, or by one step. On a text
    /// layer the list shows text effects above picture effects (text effects act first), so an effect
    /// only moves among its own kind: a picture effect dropped on a text effect goes to the top of the
    /// picture effects, a text effect dropped on a picture effect to the end of the text effects.
    func moveEffect(_ effectID: UUID, of layerID: UUID, onto targetID: UUID) {
        guard let effects = composition?.layer(layerID)?.effects,
              let index = EffectControlsModel.reorderIndex(moving: effectID, onto: targetID, in: effects) else { return }
        moveEffect(effectID, of: layerID, to: index)
    }

    /// ⌥↑ ⌥↓ and Move Up/Down in an effect's menu: one step among the effects of its kind.
    func moveEffectWithinKind(_ effectID: UUID, of layerID: UUID, by step: Int) {
        guard let effects = composition?.layer(layerID)?.effects, let effect = effects.first(where: { $0.id == effectID }) else { return }
        let isText = EffectControlsModel.isTextEffect(effect)
        let same = effects.filter { EffectControlsModel.isTextEffect($0) == isText }
        guard let position = same.firstIndex(where: { $0.id == effectID }), same.indices.contains(position + step) else { return }
        moveEffect(effectID, of: layerID, onto: same[position + step].id)
    }

    // MARK: Looks

    /// Writes a look's starting values into an effect's parameters, one undo step: each named
    /// parameter becomes a constant (its keyframes and expression go), every other stays as it is.
    func applyEffectLook(_ look: EffectLook, to effectID: UUID, of layerID: UUID) {
        guard let layer = composition?.layer(layerID), !layer.switches.isLocked,
              let effect = layer.effects.first(where: { $0.id == effectID }),
              let descriptor = EffectCatalog.descriptor(for: effect.typeID) else { return }
        editComposition("Look: \(look.name)") { comp in
            comp.updateLayer(layerID) { layer in
                guard let i = layer.effects.firstIndex(where: { $0.id == effectID }) else { return }
                for (id, value) in look.values {
                    guard let spec = descriptor.parameter(id) else { continue }
                    layer.effects[i].params[id] = AnimatedProperty(value.clamped(to: spec))
                }
            }
        }
    }
}
