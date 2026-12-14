// OWNER: Viewer workstream. Typing and editing text in place.
import AppKit
import Foundation
import Testing
import PhasmaCore
import PhasmaVector
@testable import PhasmaUI

@MainActor
@Suite struct ViewerTextTests {
    private func text(_ h: ViewerHarness, _ id: UUID) -> TextDocument? {
        h.layer(id).property(at: .sourceText)?.base.text
    }

    @Test func clickingWithTheTypeToolMakesPointTextAndTypingFillsIt() throws {
        let h = try ViewerHarness()
        h.session.tool = .text
        h.click(Vec2(120, 140))
        let editing = try #require(h.session.textEditing)
        let input = h.view.textInput
        input.insertText("Hello", replacementRange: NSRange(location: NSNotFound, length: 0))
        input.insertText(" world", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(h.session.textEditing?.selectedRange == 11..<11)
        // Shown while typing (a preview), recorded as one step when editing ends.
        #expect(text(h, editing.layerID)?.text == "Hello world")
        #expect(h.session.undoName == "New Composition")
        h.controller.endTextEditing(commit: true)
        #expect(h.session.undoName == "New Text Layer" && h.session.textEditing == nil)
        let layer = h.layer(editing.layerID)
        #expect(layer.transform.position.base == .vec2(Vec2(120, 140)) && layer.name == "Hello world")
        h.session.undo()
        #expect(h.composition.layers.isEmpty)
    }

    @Test func draggingWithTheTypeToolMakesBoxText() throws {
        let h = try ViewerHarness()
        h.session.tool = .text
        h.drag(Vec2(50, 40), Vec2(250, 120))
        let id = try #require(h.session.textEditing?.layerID)
        h.view.textInput.insertText("Boxed", replacementRange: NSRange(location: NSNotFound, length: 0))
        h.controller.endTextEditing(commit: true)
        #expect(text(h, id)?.boxSize == Vec2(200, 80) && h.layer(id).transform.position.base == .vec2(Vec2(50, 40)))
    }

    @Test func anEmptyNewLayerIsDroppedAndCancelRestores() throws {
        let h = try ViewerHarness()
        h.session.tool = .text
        h.click(Vec2(100, 100))
        h.controller.endTextEditing(commit: true)
        #expect(h.composition.layers.isEmpty && h.session.undoName == "New Composition")

        let id = h.add(Layer.text(TextDocument(text: "Keep"), in: h.composition))
        h.controller.beginEditing(layerID: id)
        h.view.textInput.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(text(h, id)?.text == "Keep!")
        h.controller.endTextEditing(commit: false)
        #expect(text(h, id)?.text == "Keep" && h.session.undoName == "New Text Layer")
    }

    @Test func editingKeysDeleteMoveAndSelect() throws {
        let h = try ViewerHarness()
        let id = h.add(Layer.text(TextDocument(text: "one two three"), in: h.composition))
        h.controller.beginEditing(layerID: id)
        let input = h.view.textInput
        let edit = try #require(h.controller.textController)
        #expect(edit.selection == 13..<13) // the caret starts at the end
        input.deleteBackward(nil)
        #expect(edit.string == "one two thre")
        input.deleteWordBackward(nil)
        #expect(edit.string == "one two ")
        input.moveToBeginningOfLine(nil)
        input.moveWordRightAndModifySelection(nil)
        #expect(edit.selection == 0..<3)
        input.insertText("1", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(edit.string == "1 two " && edit.selection == 1..<1)
        input.moveRight(nil)
        input.deleteForward(nil)
        #expect(edit.string == "1 wo ")
        input.selectAll(nil)
        #expect(edit.selection == 0..<5)
        input.insertNewline(nil)
        #expect(edit.string == "\n")
        h.controller.endTextEditing(commit: true)
        #expect(h.session.undoName == "Edit Text" && text(h, id)?.text == "\n")
    }

    @Test func markedTextFromAnInputMethod() throws {
        let h = try ViewerHarness()
        let id = h.add(Layer.text(TextDocument(text: "ab"), in: h.composition))
        h.controller.beginEditing(layerID: id)
        let input = h.view.textInput
        input.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(input.hasMarkedText() && input.markedRange() == NSRange(location: 2, length: 1))
        input.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(input.markedRange() == NSRange(location: 2, length: 2) && input.selectedRange() == NSRange(location: 4, length: 0))
        input.insertText("仮名", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!input.hasMarkedText() && h.controller.textController?.string == "ab仮名")
        #expect(input.attributedSubstring(forProposedRange: NSRange(location: 1, length: 2), actualRange: nil)?.string == "b仮")
        h.controller.endTextEditing(commit: true)
        #expect(text(h, id)?.text == "ab仮名")
    }

    @Test func caretsSitOnTheLayoutsGlyphs() throws {
        let document = TextDocument(text: "Wavy\nlines", style: TextStyle(fontSize: 50))
        let layout = TextLayout(document)
        let edit = TextEditController(layerID: UUID(), document: document, isNewLayer: false)
        for glyph in layout.glyphs {
            edit.setSelection(anchor: glyph.range.lowerBound, head: glyph.range.lowerBound)
            // The caret is PhasmaVector's (the layout that is rendered), at the glyph's left edge.
            #expect(near(edit.caretRect.x, layout.caretRect(at: glyph.range.lowerBound).x, 1e-9))
            #expect(near(edit.caretRect.x, glyph.origin.x, 1e-6), "caret \(edit.caretRect.x) vs glyph \(glyph.origin.x) at \(glyph.range)")
            let line = layout.lines[glyph.line]
            #expect(near(edit.caretRect.maxY, line.baseline + line.descent, 1e-9))
            // Clicking just right of a glyph's left edge puts the caret before it.
            #expect(edit.index(at: Vec2(glyph.origin.x + glyph.advance * 0.25, line.baseline - 10)) == glyph.range.lowerBound)
        }
        // The end of each line is after its last glyph.
        edit.setSelection(anchor: 4, head: 4)
        #expect(near(edit.caretRect.x, layout.caretRect(at: 4).x, 1e-9))
        // Down from the first line lands on the second.
        edit.setSelection(anchor: 1, head: 1)
        edit.move(.down, extend: false)
        #expect(edit.selection.lowerBound >= 5)
        // Selection highlights cover each line they touch.
        edit.select(2..<8)
        #expect(edit.selectionRects.count == 2)
    }

    @Test func doubleAndTripleClicksSelectAWordAndALine() throws {
        let h = try ViewerHarness()
        var layer = Layer.text(TextDocument(text: "alpha beta\ngamma", style: TextStyle(fontSize: 30)), position: Vec2(40, 60), in: h.composition)
        layer.name = "T"
        let id = h.add(layer)
        h.controller.beginEditing(layerID: id)
        let edit = try #require(h.controller.textController)
        let glyph = edit.layout.glyphs.first { $0.range.lowerBound == 7 }! // "e" of beta
        let p = Vec2(40, 60) + glyph.origin + Vec2(glyph.advance / 2, -5)
        h.session.tool = .text
        h.click(p, clicks: 2)
        #expect(edit.selection == 6..<10)
        h.click(p, clicks: 3)
        #expect(edit.selection == 0..<10)
        #expect(h.session.textEditing?.selectedRange == 0..<10)
    }

    @Test func styleRunsFollowEdits() {
        let bold = TextStyle(fontName: "HelveticaNeue-Bold")
        let runs = [TextStyleRun(location: 2, length: 3, style: bold)] // "cde" of "abcdefg"
        // Typing inside or at the end of the run extends it; before it shifts it.
        #expect(TextEditController.adjust(runs, replacing: 5..<5, with: 2) == [TextStyleRun(location: 2, length: 5, style: bold)])
        #expect(TextEditController.adjust(runs, replacing: 0..<0, with: 1) == [TextStyleRun(location: 3, length: 3, style: bold)])
        #expect(TextEditController.adjust(runs, replacing: 3..<4, with: 0) == [TextStyleRun(location: 2, length: 2, style: bold)])
        #expect(TextEditController.adjust(runs, replacing: 1..<6, with: 0).isEmpty)
        // Typing over the whole run keeps its style for what is typed.
        #expect(TextEditController.adjust(runs, replacing: 2..<5, with: 1) == [TextStyleRun(location: 2, length: 1, style: bold)])
    }

    @Test func clickingAwayCommitsAndTheCharacterPanelSeesTheEditedLayer() throws {
        let h = try ViewerHarness()
        let id = h.add(Layer.text(TextDocument(text: "Title"), in: h.composition))
        h.session.tool = .text
        // Click on the text: the editor opens with the caret there.
        let bounds = h.session.preview.evaluator.contentBounds(of: id, in: h.composition.id, at: .zero)
        h.click(h.world(id, bounds.center))
        #expect(h.session.textEditing?.layerID == id)
        h.view.textInput.insertText("X", replacementRange: NSRange(location: NSNotFound, length: 0))
        h.session.tool = .selection
        h.click(Vec2(390, 190))
        #expect(h.session.textEditing == nil && h.session.undoName == "Edit Text")
        #expect(text(h, id)?.text.contains("X") == true)
    }

    // MARK: Leaving the edit (the Type tool stays chosen)

    /// A key as the app routes it: to the text while it is being typed in, else the viewer's way.
    @discardableResult
    private func press(_ h: ViewerHarness, _ characters: String) -> Selector? {
        if TypingKeys.isTextInput(h.view.textInput) {
            h.view.textInput.insertText(characters, replacementRange: NSRange(location: NSNotFound, length: 0))
            return nil
        }
        return h.key(characters)
    }

    private func type(_ h: ViewerHarness, _ string: String) {
        h.view.textInput.insertText(string, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    @Test func aClickAwayWithTheTypeToolEndsTheEditAndTheNextKeyIsATool() throws {
        let h = try ViewerHarness()
        h.session.tool = .text
        h.click(Vec2(60, 50))
        type(h, "Hi")
        // The first click away ends the edit and makes nothing new.
        h.click(Vec2(330, 170))
        #expect(h.session.textEditing == nil && h.controller.textController == nil)
        #expect(h.composition.layers.count == 1 && h.session.undoName == "New Text Layer")
        #expect(!TypingKeys.isTextInput(h.view.textInput))
        #expect(h.session.tool == .text)
        // V is the Selection tool again, not a letter.
        press(h, "v")
        #expect(h.session.tool == .selection)
        #expect(h.composition.layers.count == 1 && text(h, h.composition.layers[0].id)?.text == "Hi")
        // One undo step made the layer.
        h.session.undo()
        #expect(h.composition.layers.isEmpty)
    }

    @Test func theNextClickAfterLeavingMakesText() throws {
        let h = try ViewerHarness()
        h.session.tool = .text
        h.click(Vec2(60, 50))
        type(h, "One")
        h.click(Vec2(330, 170))
        #expect(h.session.textEditing == nil)
        h.click(Vec2(330, 170))
        #expect(h.session.textEditing != nil && h.composition.layers.count == 2)
    }

    @Test func leavingEmptyTextLeavesNoLayer() throws {
        let h = try ViewerHarness()
        h.session.tool = .text
        h.click(Vec2(60, 50))
        #expect(h.session.textEditing != nil && h.composition.layers.count == 1)
        h.click(Vec2(330, 170))
        #expect(h.session.textEditing == nil && h.composition.layers.isEmpty)
        #expect(h.session.undoName == "New Composition" && !h.session.isEditingInteractively)
        press(h, "v")
        #expect(h.session.tool == .selection && h.composition.layers.isEmpty)
    }

    @Test func aBoxHandleKeepsTheEdit() throws {
        let h = try ViewerHarness()
        h.session.tool = .text
        h.drag(Vec2(50, 40), Vec2(250, 120))
        let id = try #require(h.session.textEditing?.layerID)
        type(h, "Boxed")
        // Drag the right handle: still editing, the box wider.
        let handle = h.world(id, TextBoxHandle.right.point(in: Rect(x: 0, y: 0, width: 200, height: 80)))
        h.drag(handle, handle + Vec2(40, 0))
        #expect(h.session.textEditing?.layerID == id)
        #expect(TypingKeys.isTextInput(h.view.textInput))
        type(h, "!")
        h.click(Vec2(380, 190))
        #expect(h.session.textEditing == nil && text(h, id)?.text == "Boxed!")
        #expect(text(h, id).map { $0.boxSize!.x > 200 } == true)
    }

    @Test func textBeingComposedIsKeptWhenLeaving() throws {
        let h = try ViewerHarness()
        h.session.tool = .text
        h.click(Vec2(60, 50))
        type(h, "Kana ")
        h.view.textInput.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(h.view.textInput.hasMarkedText())
        h.click(Vec2(330, 170))
        #expect(h.session.textEditing == nil && h.composition.layers.count == 1)
        #expect(text(h, h.composition.layers[0].id)?.text == "Kana か")
        #expect(h.session.undoName == "New Text Layer")
        press(h, "v")
        #expect(h.session.tool == .selection)
    }

    @Test func escapeAndKeypadEnterCommit() throws {
        let h = try ViewerHarness()
        h.session.tool = .text
        for (code, characters, y) in [(UInt16(53), "\u{1b}", 50.0), (UInt16(76), "\u{3}", 150.0)] {
            h.click(Vec2(60, y))
            type(h, "A")
            let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                       characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
            h.view.textInput.keyDown(with: key)
            #expect(h.session.textEditing == nil && h.session.undoName == "New Text Layer")
            #expect(!TypingKeys.isTextInput(h.view.textInput))
        }
        #expect(h.composition.layers.count == 2)
    }

    @Test func choosingAnotherToolCommits() throws {
        let h = try ViewerHarness()
        h.session.tool = .text
        h.view.sessionDidChangeForTests()
        h.click(Vec2(60, 50))
        type(h, "Tool")
        h.session.tool = .selection
        h.view.sessionDidChangeForTests()
        #expect(h.session.textEditing == nil && h.session.undoName == "New Text Layer")
    }
}
