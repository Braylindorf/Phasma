// OWNER: Interface workstream (A1). The panels talking to each other through the session: drags as
// pasteboard round trips (Project panel → timeline and viewer, Effects & Presets → a layer), the
// Character panel styling the range typed in the viewer, Interpret Footage, presets on Core's model,
// guides saved with the composition, and the Lottie menu paths against the stand-in's refusal.
import AppKit
import Foundation
import Testing
import PhasmaCore
import PhasmaEngine
import PhasmaMedia
@testable import PhasmaUI

@MainActor
@Suite struct PanelWiringTests {
    private func pasteboard(_ contents: PhasmaPasteboard.Contents) -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("phasma.tests.drag.\(UUID().uuidString)"))
        PhasmaPasteboard.write(contents, to: board)
        return board
    }

    @Test func projectItemsDropIntoTheTimelineAsLayers() throws {
        let h = try TimelineHarness()
        // A nested composition dragged from the Project panel, dropped below the second layer at 2 s.
        var nested = Composition(name: "Nested", size: .hd1080, duration: MediaTime(seconds: 3))
        nested.layers = []
        h.session.edit("Add") { $0.addComposition(nested) }
        let board = pasteboard(PhasmaPasteboard.Contents(compositions: [nested.id]))
        let rowY = h.panel.metrics.rowSpan(1).bottom - 1
        let point = CGPoint(x: h.panel.timeFrame.minX + h.panel.metrics.x(for: h.seconds(2)), y: rowY)
        #expect(h.panel.dropUpdated(board, at: point) == .copy && h.panel.overlay.insertionY != nil)
        #expect(h.panel.performDrop(board, at: point))
        h.sync()
        let made = try #require(h.composition.layers.first { $0.source.compositionID == nested.id })
        #expect(h.composition.layerIndex(made.id) == 2 && made.startTime == h.seconds(2) && h.session.undoName == "Add Composition")
        #expect(h.session.selection.layerIDs == [made.id] && h.panel.overlay.insertionY == nil)
    }

    @Test func effectsDropOntoALayerRowOrALayerInTheViewer() throws {
        let h = try TimelineHarness()
        let target = h.layer("Subtitle")
        let row = try #require(h.row(of: "Subtitle"))
        let span = h.panel.metrics.rowSpan(row)
        let point = CGPoint(x: 100, y: (span.top + span.bottom) / 2)
        let board = pasteboard(PhasmaPasteboard.Contents(effects: ["blur.gaussian"]))
        #expect(h.panel.dropUpdated(board, at: point) == .copy && h.panel.overlay.dropTargetRow == row)
        #expect(h.panel.performDrop(board, at: point))
        #expect(h.layer("Subtitle").effects.map(\.typeID) == target.effects.map(\.typeID) + ["blur.gaussian"])
        #expect(h.panel.overlay.dropTargetRow == nil)

        let v = try ViewerHarness()
        let solid = v.add(v.solid("Card", size: PixelSize(width: 100, height: 100), at: Vec2(200, 100)))
        let over = v.point(Vec2(200, 100))
        #expect(v.controller.dropUpdated(PhasmaPasteboard.contents(of: board), at: over) == .copy && v.controller.buildScene().pickLayer != nil)
        #expect(v.controller.performDrop(PhasmaPasteboard.contents(of: board), at: over))
        #expect(v.layer(solid).effects.map(\.typeID) == ["blur.gaussian"] && v.controller.buildScene().pickLayer == nil)
        // Over nothing, an effect has nowhere to go.
        #expect(v.controller.dropUpdated(PhasmaPasteboard.contents(of: board), at: v.point(Vec2(10, 10))) == [])
    }

    @Test func footageDropsInTheViewerWhereItLands() throws {
        let v = try ViewerHarness()
        var nested = Composition(name: "Nested", size: PixelSize(width: 100, height: 100), duration: MediaTime(seconds: 2))
        nested.layers = []
        v.session.edit("Add") { $0.addComposition(nested) }
        let contents = PhasmaPasteboard.contents(of: pasteboard(PhasmaPasteboard.Contents(compositions: [nested.id])))
        #expect(v.controller.dropUpdated(contents, at: v.point(Vec2(300, 50))) == .copy)
        #expect(v.controller.performDrop(contents, at: v.point(Vec2(300, 50))))
        let made = try #require(v.composition.layers.first { $0.source.compositionID == nested.id })
        #expect(near(v.vec(.position, made.id), Vec2(300, 50), 1e-6))
    }

    @Test func characterChangesWhileTypingStyleTheSelectedRange() {
        var document = TextDocument(text: "Hello world", style: TextStyle())
        document.restyle(6..<11) { $0.fontSize = 99 }
        #expect(document.runs.count == 1 && document.runs[0].location == 6 && document.runs[0].length == 5 && document.runs[0].style.fontSize == 99)
        // Overlapping a run splits it; the same style next to it merges.
        document.restyle(3..<8) { $0.fontSize = 99 }
        #expect(document.runs.count == 1 && document.runs[0].location == 3 && document.runs[0].length == 8)
        document.restyle(4..<5) { $0.tracking = 50 }
        #expect(document.runs.map(\.location) == [3, 4, 5] && document.runs[1].style.tracking == 50 && document.runs[1].style.fontSize == 99)
        // The whole text (or a caret) styles the layer.
        let before = document.style.fontSize
        document.restyle(0..<0) { $0.fillColor = RGBAColor(red: 1, green: 0, blue: 0) }
        #expect(document.style.fillColor == RGBAColor(red: 1, green: 0, blue: 0) && document.style.fontSize == before)
        #expect(document.runs.allSatisfy { $0.style.fillColor == RGBAColor(red: 1, green: 0, blue: 0) })
    }

    @Test func characterPanelEditsGoToTheTextBeingTyped() throws {
        let v = try ViewerHarness()
        v.session.tool = .text
        v.click(Vec2(100, 100))
        let text = try #require(v.controller.textController)
        text.insert("Title")
        text.select(1..<3)
        #expect(v.session.textEditing?.selectedRange == 1..<3)
        v.session.editTextStyle("Size") { $0.fontSize = 120 }
        #expect(text.document.runs.count == 1 && text.document.runs[0].location == 1 && text.document.runs[0].style.fontSize == 120)
        v.controller.endTextEditing(commit: true)
        let layerID = text.layerID
        let committed = try #require(v.composition.layer(layerID)?.property(at: .sourceText)?.base.text)
        #expect(committed.text == "Title" && committed.runs.first?.style.fontSize == 120)
    }

    @Test func interpretFootageSetsTheStoredReading() throws {
        let session = try makeSession()
        var asset = MediaAsset(name: "clip.mov", url: URL(fileURLWithPath: "/tmp/clip.mov"), kind: .video, info: MediaInfo(duration: MediaTime(seconds: 2)))
        asset.info.video = VideoStreamInfo(encodedSize: .hd1080, displaySize: .hd1080, frameRate: .fps30)
        session.edit("Add") { $0.assets.append(asset) }
        let reading = MediaInterpretation(alpha: .premultiplied(matte: RGBAColor(red: 1, green: 1, blue: 1)), frameRate: .fps24, loopCount: 3)
        session.interpretFootage(asset.id, FootageInterpretation(reading))
        let stored = try #require(session.project.asset(asset.id))
        #expect(stored.interpretation == reading && stored.info.video?.frameRate == .fps30 && session.undoName == "Interpret Footage")
        session.undo()
        #expect(session.project.asset(asset.id)?.interpretation == MediaInterpretation())
    }

    @Test func presetsAreCoresModelAppliedByItsApply() throws {
        let session = try makeSession(layers: 2)
        let composition = try #require(session.composition)
        let source = composition.layers[0].id, target = composition.layers[1].id
        session.editComposition("Animate") { c in
            c.setValue(.number(0), of: .opacity, layer: source, at: MediaTime(seconds: 1))
            c.updateLayer(source) { $0.transform.opacity.keyframes = [] }
        }
        session.editComposition("Keys") { c in
            c.updateLayer(source) { layer in
                layer.transform.opacity.insertKeyframe(Keyframe(time: MediaTime(seconds: 1), value: .number(0)))
                layer.transform.opacity.insertKeyframe(Keyframe(time: MediaTime(seconds: 2), value: .number(100)))
            }
        }
        session.selectLayers([source])
        let id = try #require(session.saveAnimationPreset(named: "Fade"))
        let saved = try #require(session.extras.presets.first { $0.id == id })
        #expect(saved.preset.properties[.opacity]?.keyframes.map(\.time) == [.zero, MediaTime(seconds: 1)])
        session.goTo(MediaTime(seconds: 3))
        session.applyAnimationPreset(id, to: [target])
        let keys = try #require(session.composition?.layer(target)?.transform.opacity.keyframes)
        #expect(keys.map(\.time) == [MediaTime(seconds: 3), MediaTime(seconds: 4)] && session.undoName == "Apply Animation Preset")
    }

    @Test func lottieMenuPathsReachTheImporterAndExporter() async throws {
        let session = try makeSession(layers: 1)
        let directory = FileManager.default.temporaryDirectory.appending(path: "phasma-lottie-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "logo.json")
        try Data(#"{"v":"5.7.0","fr":30,"w":100,"h":100,"ip":0,"op":30,"layers":[]}"#.utf8).write(to: file)
        #expect(EditorSession.isLottie(file))
        let before = session.project
        // File ▸ Import with a Lottie file goes to the Lottie importer, whatever it answers.
        let imported = await session.importItems([file])
        #expect(imported.isEmpty)
        do {
            _ = try Lottie.importAnimation(at: file)
            #expect(session.project.compositions.count == before.compositions.count + 1 || session.statusMessage != nil)
        } catch {
            #expect(session.project == before && session.statusMessage == "\(error)")
        }
        // File ▸ Export ▸ Lottie Animation.
        let exported = await session.exportLottie(to: directory.appending(path: "out.json"))
        if !exported { #expect(session.statusMessage?.isEmpty == false) }
        #expect(session.problem(for: .exportLottie) == nil)
    }

    /// A 3D layer's transform shows Orientation and X/Y/Z rotation, and R reveals them all; a camera
    /// shows its options.
    @Test func threeDLayersShowTheirProperties() throws {
        let h = try TimelineHarness()
        let id = h.layer("Title").id
        h.session.editComposition("3D") { $0.setThreeD(true, of: [id]) }
        h.sync()
        h.openTransform("Title")
        let paths = Set(h.panel.rows.filter { $0.layerID == id && $0.kind == .property }.map(\.path))
        #expect(paths.isSuperset(of: [.orientation, .xRotation, .yRotation, .rotation]))
        h.panel.outline = OutlineState()
        h.panel.outlineDidChange()
        h.session.selectLayers([id])
        h.letter("r")
        let revealed = Set(h.panel.rows.filter { $0.layerID == id && $0.kind == .property }.map(\.path))
        #expect(revealed == [.orientation, .xRotation, .yRotation, .rotation])
        h.session.perform(.newCamera)
        h.sync()
        let camera = try #require(h.composition.layers.first { $0.source.camera != nil })
        h.panel.outline.expandedLayers.insert(camera.id)
        h.panel.outlineDidChange()
        #expect(h.panel.rows.contains { $0.layerID == camera.id && $0.path.first == "camera" })
    }
}
