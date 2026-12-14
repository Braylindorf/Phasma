// OWNER: Interface workstream (A1). Drops on the composition viewer, in the app's one pasteboard
// vocabulary (`PhasmaPasteboard`): footage and compositions from the Project panel (or files from the
// Finder) become layers centred where they are dropped; effects and animation presets from Effects &
// Presets apply to the top-most layer under the pointer, which is outlined while the drag is over it.
import AppKit
import PhasmaCore

extension ViewerController {
    /// The top-most layer under a view point that an effect or preset dropped there would apply to.
    func dropTarget(at point: CGPoint) -> UUID? {
        guard let composition = session.composition else { return nil }
        let p = mapping.composition(point)
        return LayerGeometry.layers(at: p, in: composition, evaluator: evaluator, at: time, cache: boundsCache).first
    }

    /// What a drag over `point` would do, showing the target; `[]` when the viewer can't take it.
    func dropUpdated(_ contents: PhasmaPasteboard.Contents, at point: CGPoint) -> NSDragOperation {
        guard let composition = session.composition else { return [] }
        if contents.appliesToLayer {
            let target = dropTarget(at: point)
            dropOutline = target.flatMap { id in composition.layer(id) }.map {
                LayerGeometry.pose(of: $0, in: composition, evaluator: evaluator, at: time, cache: boundsCache).corners
            }
            refresh()
            return target == nil ? [] : .copy
        }
        dropOutline = nil
        refresh()
        return contents.makesLayers || !contents.files.isEmpty ? .copy : []
    }

    func dropEnded() {
        guard dropOutline != nil else { return }
        dropOutline = nil
        refresh()
    }

    /// Performs a drop at a view point. Returns false when nothing happened.
    @discardableResult
    func performDrop(_ contents: PhasmaPasteboard.Contents, at point: CGPoint) -> Bool {
        defer { dropEnded() }
        guard session.composition != nil else { return false }
        if contents.appliesToLayer {
            guard let target = dropTarget(at: point) else { return false }
            for effect in contents.effects { session.applyEffect(effect, to: [target]) }
            for preset in contents.presets { session.applyAnimationPreset(preset, to: [target]) }
            return true
        }
        let position = mapping.composition(point)
        let items = contents.assets + contents.compositions
        if !items.isEmpty { return !session.addItemsAsLayers(items, position: position).isEmpty }
        guard !contents.files.isEmpty else { return false }
        let files = contents.files
        Task { @MainActor [session] in
            let sources = await session.importLayerSources(files)
            session.addItemsAsLayers(sources, position: position)
        }
        return true
    }
}

extension ViewerOverlayView {
    func registerForDrops() { registerForDraggedTypes(PhasmaPasteboard.dragTypes) }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        controller?.dropUpdated(PhasmaPasteboard.contents(of: sender.draggingPasteboard), at: convert(sender.draggingLocation, from: nil)) ?? []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { controller?.dropEnded() }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        controller?.performDrop(PhasmaPasteboard.contents(of: sender.draggingPasteboard), at: convert(sender.draggingLocation, from: nil)) ?? false
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) { controller?.dropEnded() }
}
