// OWNER: Shell workstream (W8). Cut, Copy, Paste and Paste Attributes through `PhasmaPasteboard`.
// Copy takes the most specific part of the selection: keyframes, then effects, then masks, then
// whole properties, then layers. Paste puts back whatever the clipboard holds where After Effects would:
// keyframes at the playhead on the selected layers, effects and masks onto the selected layers,
// layers above the selection (or at the top).
import AppKit
import Foundation
import PhasmaCore

/// What Paste Attributes copies from the clipboard's first layer onto the selected layers.
public struct PasteAttributes: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let transform = Self(rawValue: 1 << 0)
    public static let effects = Self(rawValue: 1 << 1)
    public static let masks = Self(rawValue: 1 << 2)
    public static let switches = Self(rawValue: 1 << 3)
    public static let blending = Self(rawValue: 1 << 4)
    public static let all: Self = [.transform, .effects, .masks, .switches, .blending]
}

extension EditorSession {
    var clipboard: NSPasteboard { PhasmaClipboard.shared.pasteboard }

    /// What Copy would take now, in words ("3 keyframes"), or nil when nothing is selected.
    public var copyProblem: String? {
        guard composition != nil else { return CommandReason.noComposition }
        if !selectedKeyframeLocators.isEmpty || !selectedEffects.isEmpty || !selectedMasks.isEmpty
            || !selectedPropertyAddresses.isEmpty || !selectedLayers.isEmpty { return nil }
        return "Select layers, keyframes, effects or masks first."
    }

    public func copySelection() {
        guard let composition else { return }
        let keys = selectedKeyframeLocators
        if !keys.isEmpty {
            PhasmaPasteboard.copy(composition.copyKeyframes(keys), as: PhasmaPasteboard.keyframes, to: clipboard)
            statusMessage = "Copied \(keys.count) \(keys.count == 1 ? "keyframe" : "keyframes")."
            return
        }
        let effects = selectedEffects.map(\.effect)
        if !effects.isEmpty {
            PhasmaPasteboard.copy(effects, as: PhasmaPasteboard.effects, to: clipboard)
            return
        }
        let masks = selectedMasks.map(\.mask)
        if !masks.isEmpty {
            PhasmaPasteboard.copy(masks, as: PhasmaPasteboard.masks, to: clipboard)
            return
        }
        let properties = selectedPropertyAddresses
        if let lead = properties.first?.layerID, let layer = composition.layer(lead) {
            var copied: [PropertyPath: AnimatedProperty] = [:]
            for address in properties where address.layerID == lead { copied[address.path] = layer.property(at: address.path) }
            PhasmaPasteboard.copy(PhasmaPasteboard.PropertyClipboard(properties: copied), as: PhasmaPasteboard.properties, to: clipboard)
            return
        }
        let layers = selectedLayers
        guard !layers.isEmpty else { return }
        PhasmaPasteboard.copy(PhasmaPasteboard.LayerClipboard(compositionID: composition.id, layers: layers), as: PhasmaPasteboard.layers, to: clipboard)
    }

    public func cutSelection() {
        guard copyProblem == nil else { return }
        copySelection()
        deleteSelection()
    }

    public var pasteProblem: String? {
        guard composition != nil else { return CommandReason.noComposition }
        guard let kind = PhasmaPasteboard.clipboardKind(of: clipboard) else { return CommandReason.nothingToPaste }
        switch kind {
        case PhasmaPasteboard.keyframes, PhasmaPasteboard.effects, PhasmaPasteboard.masks, PhasmaPasteboard.properties:
            return editableLayers.isEmpty ? "Select the layers to paste onto first." : nil
        default:
            return nil
        }
    }

    public func paste() {
        guard let composition, let kind = PhasmaPasteboard.clipboardKind(of: clipboard) else { return }
        let targets = editableLayerIDs
        switch kind {
        case PhasmaPasteboard.keyframes:
            guard let keys = PhasmaPasteboard.read(kind, as: KeyframeClipboard.self, from: clipboard), !targets.isEmpty else { return }
            let time = playheadFrame
            var pasted: [KeyframeLocator] = []
            guard editComposition("Paste Keyframes", { pasted = $0.pasteKeyframes(keys, at: time, onto: targets) }) else { return }
            var next = selection
            next.keyframes = Set(pasted.map { KeyframeRef(address: PropertyAddress(compositionID: composition.id, layerID: $0.layerID, path: $0.path), keyframeID: $0.keyframeID) })
            selection = next
            if pasted.isEmpty { statusMessage = "The selected layers don't have the copied properties." }
        case PhasmaPasteboard.effects:
            guard let effects = PhasmaPasteboard.read(kind, as: [EffectInstance].self, from: clipboard), !targets.isEmpty else { return }
            editComposition(effects.count == 1 ? "Paste Effect" : "Paste Effects") { comp in
                for id in targets {
                    for effect in effects {
                        var copy = effect
                        copy.id = UUID()
                        comp.addEffect(copy, to: id)
                    }
                }
            }
        case PhasmaPasteboard.masks:
            guard let masks = PhasmaPasteboard.read(kind, as: [Mask].self, from: clipboard), !targets.isEmpty else { return }
            editComposition(masks.count == 1 ? "Paste Mask" : "Paste Masks") { comp in
                for id in targets {
                    for mask in masks {
                        var copy = mask
                        copy.id = UUID()
                        comp.addMask(copy, to: id)
                    }
                }
            }
        case PhasmaPasteboard.properties:
            guard let copied = PhasmaPasteboard.read(kind, as: PhasmaPasteboard.PropertyClipboard.self, from: clipboard), !targets.isEmpty else { return }
            editComposition("Paste") { comp in
                for id in targets {
                    comp.updateLayer(id) { layer in
                        for (path, property) in copied.properties where layer.property(at: path)?.kind == property.kind {
                            var copy = property
                            for k in copy.keyframes.indices { copy.keyframes[k].id = UUID() }
                            layer.setProperty(copy, at: path)
                        }
                    }
                }
            }
        default:
            pasteLayers()
        }
    }

    private func pasteLayers() {
        guard let composition, let copied = PhasmaPasteboard.read(PhasmaPasteboard.layers, as: PhasmaPasteboard.LayerClipboard.self, from: clipboard) else { return }
        // Fresh ids; links among the pasted layers follow them, links to layers not here go.
        var mapping: [UUID: UUID] = [:]
        for layer in copied.layers { mapping[layer.id] = UUID() }
        var layers: [Layer] = copied.layers.map { original in
            var layer = original
            layer.id = mapping[original.id] ?? UUID()
            layer.refreshIDs()
            if let parent = layer.parentID { layer.parentID = mapping[parent] ?? (composition.layer(parent) != nil ? parent : nil) }
            if let matte = layer.matte {
                if let mapped = mapping[matte.layerID] { layer.matte?.layerID = mapped } else if composition.layer(matte.layerID) == nil { layer.matte = nil }
            }
            if case .footage(let asset) = layer.source, project.asset(asset) == nil { layer.source = .null }
            if case .precomp(let nested) = layer.source, project.composition(nested) == nil || project.nestingWouldCycle(nested: nested, container: composition.id) {
                layer.source = .null
            }
            return layer
        }
        if copied.compositionID != composition.id {
            // Into another composition: keep timing but stay inside it.
            for i in layers.indices where layers[i].inPoint >= composition.duration {
                let shift = layers[i].inPoint
                layers[i].startTime -= shift
                layers[i].inPoint -= shift
                layers[i].outPoint -= shift
            }
        }
        // Above the topmost original (same composition) or above the selection.
        let anchor = copied.compositionID == composition.id ? copied.layers.first.flatMap { composition.layerIndex($0.id) } : nil
        let index = anchor ?? newLayerIndex ?? 0
        guard editComposition(layers.count == 1 ? "Paste Layer" : "Paste Layers", { comp in
            for layer in layers.reversed() { comp.insertLayer(layer, at: index) }
        }) else { return }
        selectLayers(layers.map(\.id))
    }

    /// Edit ▸ Paste Attributes: the first copied layer's chosen attributes onto every selected layer.
    public func pasteAttributes(_ attributes: PasteAttributes) {
        guard let copied = PhasmaPasteboard.read(PhasmaPasteboard.layers, as: PhasmaPasteboard.LayerClipboard.self, from: clipboard),
              let source = copied.layers.first, !attributes.isEmpty else { return }
        editSelectedLayers("Paste Attributes") { layer, _ in
            if attributes.contains(.transform), layer.switches.is3D == source.switches.is3D, layer.source.camera == nil {
                layer.transform = source.transform
                layer.mapAnimatedProperties { property in for k in property.keyframes.indices { property.keyframes[k].id = UUID() } }
            }
            if attributes.contains(.effects) {
                layer.effects += source.effects.map { var e = $0; e.id = UUID(); return e }
            }
            if attributes.contains(.masks), layer.source.hasPicture {
                layer.masks += source.masks.map { var m = $0; m.id = UUID(); return m }
            }
            if attributes.contains(.switches) {
                var switches = source.switches
                switches.is3D = layer.switches.is3D
                switches.isLocked = layer.switches.isLocked
                layer.switches = switches
            }
            if attributes.contains(.blending) { layer.blendMode = source.blendMode }
        }
    }

    public var pasteAttributesProblem: String? {
        if let problem = layerProblem { return problem }
        return PhasmaPasteboard.read(PhasmaPasteboard.layers, as: PhasmaPasteboard.LayerClipboard.self, from: clipboard) == nil
            ? "Copy a layer first." : nil
    }
}
