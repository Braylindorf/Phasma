// OWNER: Shell workstream. Leaving in-place text editing from elsewhere in the window: a press on another
// panel commits once and then happens; focus moving away commits without being taken back; the
// Character panel formats the selected characters without ending the edit.
import AppKit
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
@Suite struct TextEditingFocusTests {
    private func document(_ h: WindowFocusHarness, _ id: UUID) -> TextDocument? {
        h.composition.layer(id)?.property(at: .sourceText)?.base.text
    }

    @Test func aTimelineRowClickCommitsOnceAndSelectsTheRow() throws {
        let h = try WindowFocusHarness()
        defer { h.close() }
        var solid = Layer.solid(name: "Backdrop", color: .white, size: PixelSize(width: 50, height: 50), in: h.composition)
        solid.transform.position = .vec2(300, 150, spatial: true)
        h.session.addLayer(solid)
        h.sync()
        h.session.tool = .text
        h.clickViewer(Vec2(60, 50))
        let id = try #require(h.session.textEditing?.layerID)
        #expect(h.window.firstResponder === h.viewer.textInput)
        h.type("Title")
        // The new text is the top row; the solid is the second.
        h.sync()
        let solidRow = try #require(h.timeline.rows.firstIndex { $0.kind == .layer && $0.layerID == solid.id })
        h.clickTimeline(h.timelineRowPoint(solidRow))
        #expect(h.session.textEditing == nil && h.session.undoName == "New Text Layer")
        #expect(document(h, id)?.text == "Title" && h.composition.layers.count == 2)
        // The click itself happened: the row is selected and the timeline has the keys.
        #expect(h.session.selection.layerIDs == [solid.id])
        #expect(h.window.firstResponder === h.timeline.inputView)
        // One step for the text.
        h.session.undo()
        #expect(h.composition.layers.count == 1)
    }

    @Test func focusMovingAwayCommitsWithoutTakingFocusBack() throws {
        let h = try WindowFocusHarness()
        defer { h.close() }
        h.session.tool = .text
        h.clickViewer(Vec2(60, 50))
        h.type("Away")
        TextEditingFocus.clearPendingPress()
        // Focus moves by the app or a key, not a press.
        h.window.makeFirstResponder(h.timeline.inputView)
        #expect(h.session.textEditing == nil && h.session.undoName == "New Text Layer")
        #expect(h.window.firstResponder === h.timeline.inputView)
        #expect(!h.viewer.isCaretBlinking)
    }

    @Test func aPressOnAPanelThatTakesNoFocusStillCommitsFirst() throws {
        let h = try WindowFocusHarness()
        defer { h.close() }
        h.session.tool = .text
        h.clickViewer(Vec2(60, 50))
        h.type("Press")
        // A press below the timeline's rows (any panel): committed before it is dispatched.
        h.willPress(window: CGPoint(x: 1500, y: 10))
        #expect(h.session.textEditing == nil && h.session.undoName == "New Text Layer")
        #expect(!h.session.isEditingInteractively)
    }

    @Test func theCharacterPanelFormatsOnlyTheSelectedWord() throws {
        let h = try WindowFocusHarness()
        defer { h.close() }
        let layer = Layer.text(TextDocument(text: "Hello World"), name: "Title", position: Vec2(40, 100), in: h.composition)
        h.session.addLayer(layer)
        h.sync()
        h.session.tool = .text
        let bounds = h.session.preview.evaluator.contentBounds(of: layer.id, in: h.composition.id, at: .zero)
        let world = Affine2(h.session.preview.evaluator.worldMatrix(of: layer.id, in: h.composition.id, at: .zero))
        h.clickViewer(world.apply(bounds.center))
        let edit = try #require(h.viewer.controller.textController)
        edit.select(6..<11)
        #expect(h.session.textEditing?.selectedRange == 6..<11)
        // A press on the Character panel's field moves focus there: the edit and its range stay.
        h.willPress(window: h.formattingField.convert(CGPoint(x: 5, y: 5), to: nil))
        h.window.makeFirstResponder(h.formattingField)
        #expect(h.session.textEditing?.selectedRange == 6..<11)
        #expect(!h.viewer.isCaretBlinking)
        // A press on its button (which takes no focus) keeps it too.
        h.willPress(window: h.formatting.convert(CGPoint(x: 300, y: 300), to: nil))
        #expect(h.session.textEditing?.layerID == layer.id)
        h.session.editTextStyle("Faux Bold") { $0.fauxBold = true }
        // Clicking back in the text gives it the keys again.
        h.clickViewer(world.apply(bounds.center))
        #expect(h.window.firstResponder === h.viewer.textInput && h.viewer.isCaretBlinking)
        // Leave and look: only "World" is bold.
        h.clickViewer(Vec2(380, 190))
        #expect(h.session.textEditing == nil && h.session.undoName == "Edit Text")
        let committed = try #require(document(h, layer.id))
        #expect(committed.text == "Hello World" && !committed.style.fauxBold)
        for i in 0..<11 {
            let style = committed.runs.first { ($0.location..<($0.location + $0.length)).contains(i) }?.style ?? committed.style
            #expect(style.fauxBold == (6..<11).contains(i), "character \(i)")
        }
    }

    @Test func editingNeverKeepsPlainKeysOnceItEnds() throws {
        let h = try WindowFocusHarness()
        defer { h.close() }
        h.session.tool = .text
        h.clickViewer(Vec2(60, 50))
        #expect(TypingKeys.isTextInput(try #require(h.window.firstResponder)))
        h.clickViewer(Vec2(380, 190))
        // Ended on the picture: the viewer has the keys, and they are shortcuts again.
        #expect(h.window.firstResponder === h.viewer.overlay)
        #expect(!TypingKeys.isTextInput(try #require(h.window.firstResponder)))
    }
}
