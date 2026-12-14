// OWNER: Shell workstream (W8). The facts every command validates with and the shared helpers the
// commands are built from. The commands themselves are `EditorSession` extensions in the
// `SessionCommands+*.swift` files, one undo step each with After Effects' action names, and headless:
// tests drive exactly the code the menus, the panels and the keyboard run.
import Foundation
import PhasmaCore
import PhasmaEngine

/// The sentences a disabled command shows (Aurora: disabled controls say why).
public enum CommandReason {
    public static let noComposition = "Open a composition first."
    public static let noLayer = "Select a layer first."
    public static let noProperty = "Select a property in the timeline or the effect controls first."
    public static let noKeyframe = "Select keyframes in the timeline first."
    public static let noEffect = "Select an effect in the effect controls first."
    public static let noMask = "Select a mask first."
    public static let noItem = "Select an item in the Project panel first."
    public static let emptyComposition = "The composition has no layers."
    public static let nothingToPaste = "Copy layers, keyframes, effects or masks first."
    public static let locked = "The selected layers are locked."
}

extension EditorSession {
    // MARK: Selection facts

    /// The selected layers of the active composition, top first.
    public var selectedLayers: [Layer] {
        guard let composition else { return [] }
        let ids = selection.layerIDs
        guard !ids.isEmpty else { return [] }
        return composition.layers.filter { ids.contains($0.id) }
    }

    /// The selected layers that aren't locked, top first: what edits change.
    public var editableLayers: [Layer] { selectedLayers.filter { !$0.switches.isLocked } }
    public var editableLayerIDs: Set<UUID> { Set(editableLayers.map(\.id)) }

    /// The layer the panels show when several are selected: the topmost selected one.
    public var leadLayer: Layer? { selectedLayers.first }

    /// The selected keyframes as Core's locators (only those that still exist).
    var selectedKeyframeLocators: [KeyframeLocator] {
        guard let composition else { return [] }
        return selection.keyframes.compactMap { ref in
            guard ref.address.compositionID == composition.id,
                  composition.layer(ref.address.layerID)?.property(at: ref.address.path)?.keyframe(id: ref.keyframeID) != nil else { return nil }
            return KeyframeLocator(layerID: ref.address.layerID, path: ref.address.path, keyframeID: ref.keyframeID)
        }
    }

    /// The selected properties that still exist on unlocked layers.
    public var selectedPropertyAddresses: [PropertyAddress] {
        guard let composition else { return [] }
        return selection.properties.filter { address in
            guard address.compositionID == composition.id, let layer = composition.layer(address.layerID), !layer.switches.isLocked else { return false }
            return layer.property(at: address.path) != nil
        }.sorted { $0.path.description < $1.path.description }
    }

    /// The selected effects as (layer, effect) pairs, in stack and effect order.
    public var selectedEffects: [(layerID: UUID, effect: EffectInstance)] {
        selectedLayers.flatMap { layer in layer.effects.filter { selection.effectIDs.contains($0.id) }.map { (layer.id, $0) } }
    }

    public var selectedMasks: [(layerID: UUID, mask: Mask)] {
        selectedLayers.flatMap { layer in layer.masks.filter { selection.maskIDs.contains($0.id) }.map { (layer.id, $0) } }
    }

    /// Why a command on the selected layers can't run now, or nil.
    public var layerProblem: String? {
        guard composition != nil else { return CommandReason.noComposition }
        guard !selection.layerIDs.isEmpty, !selectedLayers.isEmpty else { return CommandReason.noLayer }
        return editableLayers.isEmpty ? CommandReason.locked : nil
    }

    /// The playhead snapped to the active composition's frame grid.
    var playheadFrame: MediaTime {
        guard let composition else { return currentTime }
        return composition.frameRate.floor(currentTime)
    }

    // MARK: Helpers

    /// Replaces the selection with `layerIDs` (other parts of the selection go).
    public func selectLayers(_ layerIDs: some Sequence<UUID>) {
        var next = Selection()
        next.layerIDs = Set(layerIDs)
        if next != selection { selection = next }
    }

    /// Runs `body` on every editable selected layer as one undo step.
    @discardableResult
    func editSelectedLayers(_ name: String, _ body: (inout Layer, Composition) -> Void) -> Bool {
        let ids = editableLayerIDs
        guard !ids.isEmpty else { return false }
        return editComposition(name) { composition in
            let snapshot = composition
            for index in composition.layers.indices where ids.contains(composition.layers[index].id) {
                body(&composition.layers[index], snapshot)
            }
        }
    }

    /// Where a new layer goes: above the topmost selected layer, or at the top.
    var newLayerIndex: Int? {
        guard let composition, let top = selectedLayers.first else { return nil }
        return composition.layerIndex(top.id)
    }

    /// Adds `layer` (above the selection) as one step named `name`, and selects it.
    @discardableResult
    func insertNewLayer(_ layer: Layer, named name: String, at index: Int? = nil) -> Bool {
        let position = index ?? newLayerIndex
        guard editComposition(name, { $0.insertLayer(layer, at: position) }) else { return false }
        selectLayers([layer.id])
        return true
    }

    /// A unique name in the active composition, numbered as After Effects numbers them ("Solid 2").
    func uniqueLayerName(_ base: String) -> String {
        let names = Set(composition?.layers.map(\.name) ?? [])
        guard names.contains(base) else { return base }
        return Project.nextName(base, among: names)
    }

    /// A unique project item name ("Comp 2").
    func uniqueItemName(_ base: String) -> String {
        let names = Set(project.compositions.map(\.name) + project.assets.map(\.name) + project.folders.map(\.name))
        guard names.contains(base) else { return base }
        return Project.nextName(base, among: names)
    }

    /// The composition-space rectangle a layer covers at the playhead (its content bounds through its
    /// world matrix, expressions applied).
    func worldBounds(of layerID: UUID, at time: MediaTime? = nil) -> Rect? {
        guard let id = activeCompositionID else { return nil }
        let t = time ?? currentTime
        let evaluator = preview.evaluator
        let content = evaluator.contentBounds(of: layerID, in: id, at: t)
        guard !content.isEmpty else { return nil }
        return evaluator.worldMatrix(of: layerID, in: id, at: t).boundingBox(of: content)
    }
}
