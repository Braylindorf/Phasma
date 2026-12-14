// OWNER: lead (contract). These pin what `EditorSession` means. Don't edit; if one is wrong, say so in
// your report. Sessions here never open a sound device.
import Foundation
import Testing
import PhasmaCore
import PhasmaEngine
import PhasmaTestSupport
@testable import PhasmaUI

private func seconds(_ value: Double) -> MediaTime { MediaTime(seconds: value) }

@MainActor
@Suite struct SessionContract {
    private func session() throws -> EditorSession {
        let session = EditorSession(services: try EngineServices(), usesAudioDevice: false)
        session.addComposition(Composition(name: "Main", size: PixelSize(width: 400, height: 200), duration: seconds(4)))
        return session
    }

    @Test func editsAreUndoableStepsWithNames() throws {
        let session = try session()
        let composition = try #require(session.composition)
        #expect(session.activeCompositionID == composition.id && session.canUndo && session.undoName == "New Composition")
        session.addLayer(.solid(color: .white, in: composition))
        let layerID = try #require(session.composition?.layers.first?.id)
        #expect(session.selection.layerIDs == [layerID] && session.hasUnsavedChanges)
        #expect(session.undoName == "New Solid Layer")
        // An edit that changes nothing records nothing.
        let unchanged = session.editComposition("Nothing") { _ in }
        #expect(unchanged && session.undoName == "New Solid Layer")
        session.undo()
        #expect(session.composition?.layers.isEmpty == true && session.redoName == "New Solid Layer")
        #expect(session.selection.layerIDs.isEmpty) // the selection never names a layer that is gone
        session.redo()
        #expect(session.composition?.layers.count == 1 && !session.canRedo)
    }

    @Test func anEditThatBreaksTheDocumentIsRefused() throws {
        let session = try session()
        let composition = try #require(session.composition)
        let a = Layer.null(name: "A", in: composition), b = Layer.null(name: "B", in: composition)
        session.addLayer(a)
        session.addLayer(b)
        let ok = session.editComposition("Parent") { $0.updateLayer(a.id) { $0.parentID = b.id } }
        #expect(ok)
        let before = session.project
        let refused = session.editComposition("Loop") { $0.updateLayer(b.id) { $0.parentID = a.id } }
        #expect(!refused && session.project == before && session.undoName == "Parent")
        #expect(session.statusMessage?.isEmpty == false)
    }

    @Test func aDragIsOneUndoStepAndEscapeRestores() throws {
        let session = try session()
        let composition = try #require(session.composition)
        let layer = Layer.solid(color: .white, in: composition)
        session.addLayer(layer)
        let base = try #require(session.beginInteractiveEdit())
        #expect(session.isEditingInteractively)
        for step in 1...5 {
            var moved = base
            moved.setValue(.vec2(Vec2(Double(step) * 10, 0)), of: .position, layer: layer.id, at: .zero)
            session.previewInteractiveEdit(moved)
        }
        #expect(session.value(of: .position, layer: layer.id) == .vec2(Vec2(50, 0)))
        #expect(session.undoName == "New Solid Layer") // nothing recorded yet
        session.commitInteractiveEdit("Move")
        #expect(session.undoName == "Move" && !session.isEditingInteractively)
        session.undo()
        #expect(session.value(of: .position, layer: layer.id) == .vec2(Vec2(200, 100)))

        let again = try #require(session.beginInteractiveEdit())
        var moved = again
        moved.setValue(.vec2(Vec2(1, 1)), of: .position, layer: layer.id, at: .zero)
        session.previewInteractiveEdit(moved)
        session.cancelInteractiveEdit()
        #expect(session.value(of: .position, layer: layer.id) == .vec2(Vec2(200, 100)) && session.undoName == "New Solid Layer")
    }

    @Test func valuesAreSetAtThePlayhead() throws {
        let session = try session()
        let composition = try #require(session.composition)
        let layer = Layer.solid(color: .white, in: composition)
        session.addLayer(layer)
        session.editComposition("Stopwatch") { $0.setAnimated(true, of: .opacity, layer: layer.id, at: .zero) }
        session.preview.seek(to: seconds(2))
        #expect(session.currentTime == seconds(2))
        let set = session.setValue(.number(20), of: .opacity, layer: layer.id)
        #expect(set && session.undoName == "Change Opacity")
        #expect(session.composition?.layer(layer.id)?.transform.opacity.keyframes.count == 2)
        #expect(session.value(of: .opacity, layer: layer.id) == .number(20))
        session.preview.seek(to: seconds(1))
        #expect(session.value(of: .opacity, layer: layer.id) == .number(60))
    }

    @Test func projectsSaveAndReopen() throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = try session()
        session.addLayer(.text(TextDocument(text: "Saved"), in: try #require(session.composition)))
        let url = directory.appendingPathComponent("Test.phasma")
        try session.save(to: url)
        #expect(!session.hasUnsavedChanges && session.fileURL == url)
        let other = EditorSession(services: session.services, usesAudioDevice: false)
        try other.open(url)
        #expect(other.project == session.project && other.activeCompositionID == session.activeCompositionID)
        #expect(!other.canUndo && !other.hasUnsavedChanges)
    }

    @Test func footageMakesACompositionThatMatchesIt() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = EditorSession(services: try EngineServices(), usesAudioDevice: false)
        let url = try TestMedia.makeMovie(in: directory, size: PixelSize(width: 320, height: 180), frameRate: .fps24, frameCount: 24, audio: false)
        let assets = await session.importMedia([url])
        #expect(assets.count == 1 && session.project.assets.count == 1)
        session.addToComposition(assets.map(\.id))
        let composition = try #require(session.composition)
        #expect(composition.size == PixelSize(width: 320, height: 180) && composition.frameRate == .fps24)
        #expect(composition.layers.count == 1 && composition.layers[0].source.assetID == assets[0].id)
        let missing = await session.importMedia([directory.appendingPathComponent("nothing.mov")])
        #expect(missing.isEmpty && session.statusMessage?.isEmpty == false)
    }
}
