// OWNER: C4 (Separate Dimensions in the interface). After Effects' Separate Dimensions as a session
// command: Position becomes X, Y (and Z) number properties on the chosen layers, or is joined back, as
// one undo step. The conversion itself is Core's (`Composition.setPositionSeparated`, all or nothing);
// this adds the targets (the selected, unlocked layers), the refusal in the status bar and keeping the
// selection pointed at the rows that now exist. Also the Position read and write that the viewer and
// the commands share, whichever way Position is stored.
import Foundation
import PhasmaCore

extension EditorSession {
    /// Separate Dimensions for the selection: nil with no selected layer, true when every selected
    /// layer's Position is separated (the menu item shows a check), false otherwise.
    public var selectedPositionsSeparated: Bool? {
        let layers = selectedLayers
        guard !layers.isEmpty else { return nil }
        return layers.allSatisfy(\.isPositionSeparated)
    }

    /// Why Separate Dimensions can't run now, or nil.
    public var separateDimensionsProblem: String? {
        guard composition != nil else { return CommandReason.noComposition }
        if selectedLayers.isEmpty { return CommandReason.noLayer }
        if editableLayers.isEmpty { return CommandReason.locked }
        return nil
    }

    /// The menu command (Animation ▸ Separate Dimensions): separates Position on the selected layers,
    /// or joins it again when every selected layer's is separated already (the item is checked).
    @discardableResult
    public func toggleSeparateDimensions() -> Bool {
        if let problem = separateDimensionsProblem { statusMessage = problem; return false }
        return setPositionSeparated(!(selectedPositionsSeparated ?? false))
    }

    /// Separates (`true`) or joins Position on `layerIDs` (the selected layers when nil), skipping
    /// locked layers and layers already that way, as one undo step named "Separate Dimensions" or
    /// "Join Dimensions". All or nothing: when a layer can't be converted (an expression is on what
    /// would change) nothing changes, the reason goes to `statusMessage`, and this returns false.
    /// Selected Position rows follow the conversion (Position ⇄ X, Y and Z); selected keys of the
    /// properties that went away are deselected.
    @discardableResult
    public func setPositionSeparated(_ separated: Bool, layers layerIDs: Set<UUID>? = nil) -> Bool {
        guard let composition else { statusMessage = CommandReason.noComposition; return false }
        let ids = layerIDs ?? selection.layerIDs
        let chosen = composition.layers.filter { ids.contains($0.id) }
        guard !chosen.isEmpty else { statusMessage = CommandReason.noLayer; return false }
        let unlocked = chosen.filter { !$0.switches.isLocked }
        guard !unlocked.isEmpty else { statusMessage = CommandReason.locked; return false }
        let targets = unlocked.filter { $0.isPositionSeparated != separated }
        guard !targets.isEmpty else { return true }
        let targetIDs = Set(targets.map(\.id))
        var converted = composition
        do {
            try converted.setPositionSeparated(separated, of: targetIDs)
        } catch {
            // Name the layer when several were asked for, so the sentence says which one is in the way.
            if targets.count > 1, let layer = targets.first(where: { layer in
                var copy = layer
                do { if separated { try copy.separatePosition() } else { try copy.joinPosition() }; return false } catch { return true }
            }) {
                statusMessage = "\(layer.name): \(error)"
            } else {
                statusMessage = "\(error)"
            }
            return false
        }
        let name = separated ? "Separate Dimensions" : "Join Dimensions"
        guard editComposition(name, { $0 = converted }) else { return false }
        followPositionRows(of: targetIDs, in: converted)
        return true
    }

    /// Points selected Position rows of `layerIDs` at the rows that exist now, and drops selected keys
    /// of properties that are gone.
    private func followPositionRows(of layerIDs: Set<UUID>, in composition: Composition) {
        var next = selection
        let family: Set<PropertyPath> = [.position, .xPosition, .yPosition, .zPosition]
        for address in selection.properties where address.compositionID == composition.id && layerIDs.contains(address.layerID)
            && family.contains(address.path) {
            next.properties.remove(address)
            guard let layer = composition.layer(address.layerID) else { continue }
            for path in layer.positionPaths {
                next.properties.insert(PropertyAddress(compositionID: composition.id, layerID: address.layerID, path: path))
            }
        }
        next.keyframes = next.keyframes.filter { ref in
            guard ref.address.compositionID == composition.id, layerIDs.contains(ref.address.layerID) else { return true }
            return composition.layer(ref.address.layerID)?.property(at: ref.address.path)?.keyframe(id: ref.keyframeID) != nil
        }
        if next != selection { selection = next }
    }
}

// MARK: - Position either way

extension Composition {
    /// The keyframed value of `path` on a layer at composition time `time`, where `transform/position`
    /// reads Position whichever way it is stored (joined, or X, Y and Z while separated).
    func keyframedValue(of path: PropertyPath, layer layerID: UUID, at time: MediaTime) -> PropertyValue? {
        guard let layer = layer(layerID) else { return nil }
        let local = layer.layerTime(at: time)
        if path == .position { return layer.transform.positionValue(at: local) }
        return layer.property(at: path)?.value(at: local)
    }

    /// `setValue(_:of:layer:at:)`, where `transform/position` writes Position whichever way it is
    /// stored: separated, only the dimensions whose value changes are written (`setPositionValue`), so a
    /// horizontal move adds or changes keys on X alone. The same keyframing rule either way: a constant
    /// when a property isn't animated, a key at the playhead when it is.
    @discardableResult
    mutating func setLayerValue(_ value: PropertyValue, of path: PropertyPath, layer layerID: UUID, at time: MediaTime) -> Bool {
        guard path == .position, let index = layerIndex(layerID), layers[index].isPositionSeparated else {
            return setValue(value, of: path, layer: layerID, at: time)
        }
        guard (Int64.min / 4...Int64.max / 4).contains(time.ticks), value.components?.allSatisfy(\.isFinite) == true, value.kind == layers[index].transform.position.base.kind else { return false }
        let local = layers[index].layerTime(at: frameRate.round(time))
        layers[index].transform.setPositionValue(value, at: local)
        return true
    }
}

// MARK: - Pasting keys onto another property

extension EditorSession {
    /// Where Paste puts copied keys instead of their own property: when the clipboard holds keys of one
    /// property and exactly one other property of the same kind is selected (X Position's keys onto Y
    /// Position, Scale's onto another layer's Scale), as After Effects pastes onto the selected
    /// property. Nil when Paste works as usual.
    public var keyframePasteTarget: PropertyAddress? {
        guard let composition, PhasmaPasteboard.clipboardKind(of: clipboard) == PhasmaPasteboard.keyframes,
              let keys = PhasmaPasteboard.read(PhasmaPasteboard.keyframes, as: KeyframeClipboard.self, from: clipboard),
              let first = keys.items.first, keys.items.allSatisfy({ $0.path == first.path }) else { return nil }
        let selected = selectedPropertyAddresses
        guard selected.count == 1, let target = selected.first, let layer = composition.layer(target.layerID),
              let property = layer.property(at: target.path), property.kind == first.keyframe.value.kind,
              layer.spec(at: target.path)?.isAnimatable != false else { return nil }
        // Keys of the selected property itself paste the usual way (onto every selected layer).
        return target.path == first.path ? nil : target
    }

    /// Pastes the copied keys at the playhead onto `keyframePasteTarget` (one undo step) and selects them.
    /// Returns false, changing nothing, when there is no such target.
    @discardableResult
    public func pasteKeyframesOntoSelectedProperty() -> Bool {
        guard let composition, let target = keyframePasteTarget,
              let keys = PhasmaPasteboard.read(PhasmaPasteboard.keyframes, as: KeyframeClipboard.self, from: clipboard) else { return false }
        let retargeted = KeyframeClipboard(items: keys.items.map { KeyframeClipboard.Item(path: target.path, keyframe: $0.keyframe) })
        let time = playheadFrame
        var pasted: [KeyframeLocator] = []
        guard editComposition("Paste Keyframes", { pasted = $0.pasteKeyframes(retargeted, at: time, onto: [target.layerID]) }) else { return false }
        var next = selection
        next.keyframes = Set(pasted.map { KeyframeRef(address: PropertyAddress(compositionID: composition.id, layerID: $0.layerID, path: $0.path), keyframeID: $0.keyframeID) })
        selection = next
        return !pasted.isEmpty
    }
}
