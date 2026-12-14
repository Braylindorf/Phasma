// OWNER: Authoring workstream (B2). SVG artwork straight into the composition being worked on: File ▸
// Import ▸ SVG As Shape Layers… reads the file at the active composition's frame rate and length and
// adds the artwork's layers to it — centred, top first in the artwork's paint order, above the
// selection — as one undoable step. (File ▸ Import and drops bring SVG in as its own composition:
// `runImport` in SessionCommands+Import.swift.)
import Foundation
import PhasmaCore
import PhasmaMedia

extension EditorSession {
    /// Why Import As Shape Layers can't run now, or nil.
    public var importAsShapeLayersProblem: String? {
        composition == nil ? "Open a composition to add the artwork's layers to." : nil
    }

    /// Reads the SVG at `url` and adds its layers to the active composition, centred in it, keeping
    /// their order (and any nested compositions the artwork needed), as one undoable step ("Import As
    /// Shape Layers"); selects them. Returns the new layers' ids, top first; empty when the file
    /// couldn't be read (the reason is in the status bar).
    @discardableResult
    public func importSVGAsShapeLayers(at url: URL) async -> [UUID] {
        guard let target = composition else { statusMessage = CommandReason.noComposition; return [] }
        guard Self.isSVG(url) else {
            statusMessage = "“\(url.lastPathComponent)” isn't an SVG file."
            return []
        }
        let timing = artworkTiming
        let reader = extras.svgReader
        let job = SessionJob(title: "Importing \(url.lastPathComponent)")
        extras.beginJob(job)
        defer { extras.endJob(job.id) }
        let result: Result<SVGImport, Error> = await Task.detached(priority: .userInitiated) {
            Result { try reader(url, timing.rate, timing.duration) }
        }.value
        let imported: SVGImport
        switch result {
        case .failure(let error):
            statusMessage = Self.importFailure(error, url: url)
            return []
        case .success(let value): imported = value
        }
        guard let main = imported.compositions.first(where: { $0.id == imported.compositionID }), !main.layers.isEmpty else {
            statusMessage = "“\(url.lastPathComponent)” has no artwork to import."
            return []
        }
        // Centre the artwork's frame in the composition: top-level layers move by the difference.
        let offset = Vec2((Double(target.size.width) - Double(main.size.width)) / 2,
                          (Double(target.size.height) - Double(main.size.height)) / 2)
        let ids = Set(main.layers.map(\.id))
        let layers = main.layers.map { layer -> Layer in
            guard layer.parentID.map(ids.contains) != true else { return layer }
            var moved = layer
            // Joined or separated (an imported layer may carry either), the whole animation moves.
            moved.transform.translatePosition(by: Vec3(offset.x, offset.y, 0))
            return moved
        }
        let nested = imported.compositions.filter { $0.id != main.id }
        let at = newLayerIndex
        let targetID = target.id
        guard edit("Import As Shape Layers", { project in
            for composition in nested { project.addComposition(composition) }
            project.updateComposition(targetID) { composition in
                for layer in layers.reversed() { composition.insertLayer(layer, at: at) }
            }
        }) else { return [] }
        selectLayers(layers.map(\.id))
        statusMessage = Self.importedSentence(url.deletingPathExtension().lastPathComponent, warnings: imported.warnings)
        return layers.map(\.id)
    }

}
