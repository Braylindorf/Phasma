// OWNER: Viewer workstream. Effect points, picking a point, the free-transform box, guides, the Hand
// tool, full-size shapes, and text edited from outside the keyboard.
import AppKit
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
private final class Picker: ViewerPointPicking {
    var picked: [(Vec2, UUID)] = []
    var cancelled = 0
    func viewer(didPick point: Vec2, inLayer layerID: UUID) { picked.append((point, layerID)) }
    func viewerDidCancelPicking() { cancelled += 1 }
}

@MainActor
@Suite struct ViewerToolsTests {
    /// A 100 × 50 solid at (200, 100), scaled 200%.
    func scaled() throws -> (ViewerHarness, UUID) {
        let h = try ViewerHarness()
        var layer = h.solid("A", size: PixelSize(width: 100, height: 50), at: Vec2(200, 100))
        layer.transform.scale = .vec2(200, 200)
        return (h, h.add(layer))
    }

    @Test func effectPointsShowAndDragInLayerPixels() throws {
        EffectCatalog.register([EffectDescriptor(id: "test.viewer.point", name: "Point Test", category: "Test",
                                                 parameters: [.vec2("center", "Center", default: Vec2(25, 10), unit: .pixels, spatial: true)])])
        let (h, id) = try scaled()
        let effect = EffectInstance(typeID: "test.viewer.point")
        h.session.editComposition("Effect") { $0.updateLayer(id) { $0.effects.append(effect) } }
        var s = Selection()
        s.layerIDs = [id]
        s.effectIDs = [effect.id]
        h.session.selection = s
        let point = h.world(id, Vec2(25, 10))
        #expect(h.controller.buildScene().effectPoints == [point])
        h.drag(point, point + Vec2(20, 10))
        let value = h.layer(id).property(at: PropertyPath(["effects", effect.id.uuidString, "center"]))?.base
        #expect(value == .vec2(Vec2(35, 15)) && h.session.undoName == "Change Point")
    }

    @Test func pickingAPointReportsLayerPixels() throws {
        let (h, id) = try scaled()
        let picker = Picker()
        h.session.viewerState.beginPickingPoint(for: id, picker: picker)
        #expect(h.controller.buildScene().pickLayer != nil)
        h.click(h.world(id, Vec2(40, 30)))
        #expect(picker.picked.count == 1 && near(picker.picked[0].0, Vec2(40, 30), 1e-9) && picker.picked[0].1 == id)
        #expect(h.session.viewerState.pointPick == nil && h.session.undoName == "New Solid Layer")
        h.session.viewerState.beginPickingPoint(for: id, picker: picker)
        #expect(h.controller.keyDown(keyCode: 53, characters: "\u{1b}", modifiers: []))
        #expect(picker.cancelled == 1 && h.session.viewerState.pointPick == nil)
    }

    @Test func doubleClickingAPathGivesAFreeTransformBox() throws {
        let h = try ViewerHarness()
        var layer = h.solid("A", size: PixelSize(width: 400, height: 200), at: Vec2(200, 100))
        layer.masks = [Mask(path: .rectangle(Rect(x: 100, y: 50, width: 100, height: 50)))]
        let id = h.add(layer)
        h.click(Vec2(150, 50), clicks: 2) // on the top edge
        #expect(h.controller.buildScene().freeTransform == Rect(x: 100, y: 50, width: 100, height: 50).corners)
        // The bottom-right corner to (300, 150): twice the size about the top-left.
        h.drag(Vec2(200, 100), Vec2(300, 150))
        let points = h.layer(id).masks[0].path.base.path!.contours[0].vertices.map(\.point)
        #expect(points == [Vec2(100, 50), Vec2(300, 50), Vec2(300, 150), Vec2(100, 150)])
        #expect(h.session.undoName == "Free Transform Points")
        #expect(h.controller.keyDown(keyCode: 36, characters: "\r", modifiers: [])) // Return ends it
        #expect(h.controller.buildScene().freeTransform == nil)
    }

    @Test func guidesComeOutOfTheRulersAndGoBack() throws {
        let h = try ViewerHarness()
        let state = h.session.viewerState
        h.controller.beginNewGuide(.vertical, at: h.point(Vec2(10, 10)))
        h.controller.mouseDragged(h.event(Vec2(123.4, 80)))
        h.controller.mouseUp(h.event(Vec2(123.4, 80)))
        let guides = state.guides(in: h.composition.id)
        #expect(guides.count == 1 && guides[0].axis == .vertical && guides[0].position == 123)
        // Saved with the composition, as one undoable step.
        #expect(h.composition.guides == [CompositionGuide(id: guides[0].id, orientation: .vertical, position: 123)])
        #expect(h.session.undoName == "Add Guide")
        h.session.undo()
        #expect(state.guides(in: h.composition.id).isEmpty)
        h.session.redo()
        // Drag it along, then back off the view: it goes.
        h.drag(Vec2(123, 150), Vec2(250, 150))
        #expect(state.guides(in: h.composition.id).first?.position == 250 && h.session.undoName == "Move Guide")
        h.controller.mouseDown(h.event(Vec2(250, 150)))
        h.controller.mouseDragged(PointerEvent(location: CGPoint(x: -5, y: 100)))
        h.controller.mouseUp(PointerEvent(location: CGPoint(x: -5, y: 100)))
        #expect(state.guides(in: h.composition.id).isEmpty && h.session.undoName == "Remove Guide")
        // Locked guides stay put; clearing removes them.
        state.setGuides([ViewerGuide(axis: .horizontal, position: 60)], in: h.composition.id)
        state.locksGuides = true
        h.drag(Vec2(100, 60), Vec2(100, 90))
        #expect(state.guides(in: h.composition.id).first?.position == 60)
        #expect(h.session.perform(.clearGuides))
        #expect(state.guides(in: h.composition.id).isEmpty && h.session.undoName == "Clear Guides")
        #expect(h.session.problem(for: .clearGuides) == "There are no guides.")
    }

    @Test func spaceDragPansFromAnyToolWithoutEditing() throws {
        let (h, _) = try scaled()
        h.session.tool = .pen
        let before = h.controller.mapping
        #expect(h.controller.keyDown(keyCode: 49, characters: " ", modifiers: []))
        #expect(h.controller.effectiveTool == .hand)
        let a = h.point(Vec2(100, 100)), b = CGPoint(x: a.x + 50, y: a.y - 25)
        h.controller.mouseDown(PointerEvent(location: a))
        h.controller.mouseDragged(PointerEvent(location: b))
        h.controller.mouseUp(PointerEvent(location: b))
        let after = h.controller.mapping
        #expect(abs((after.origin.x - before.origin.x) - 50) < 1e-9 && abs((after.origin.y - before.origin.y) + 25) < 1e-9)
        #expect(abs(after.scale - before.scale) < 1e-12)
        #expect(h.controller.keyUp(keyCode: 49) && h.controller.effectiveTool == .pen)
        #expect(h.session.undoName == "New Solid Layer" && h.controller.penDraft == nil)
        // Scrolling pans too; ⌥-scroll zooms about the pointer.
        let anchor = h.point(Vec2(300, 40))
        h.controller.scroll(dx: 0, dy: 30, at: anchor, modifiers: .option)
        #expect(near(h.controller.mapping.composition(anchor), Vec2(300, 40), 1e-9))
    }

    @Test func fullSizeShapesFitTheLayerOrTheComposition() throws {
        let h = try ViewerHarness()
        h.view.makeFullSizeShape(with: .ellipse)
        let layer = try #require(h.composition.layers.first)
        let ellipse = try #require(layer.source.shape?.contents[0].items.first { $0.type == .ellipse })
        #expect(ellipse.properties["size"]?.base == .vec2(Vec2(400, 200)))
        #expect(layer.source.shape?.contents[0].properties["position"]?.base == .vec2(.zero))
        let solid = h.add(h.solid("S", size: PixelSize(width: 80, height: 40), at: Vec2(100, 100)))
        h.view.makeFullSizeShape(with: .rectangle)
        #expect(h.layer(solid).masks.first?.path.base.path == .rectangle(Rect(x: 0, y: 0, width: 80, height: 40)))
    }

    @Test func thePanelsCanEditTheTextBeingTypedAndOtherEditsKeepTheTyping() throws {
        let h = try ViewerHarness()
        let id = h.add(Layer.text(TextDocument(text: "Hi", style: TextStyle(fontSize: 40)), in: h.composition))
        h.controller.beginEditing(layerID: id)
        h.view.textInput.insertText("!", replacementRange: NSRange(location: NSNotFound, length: 0))
        // The Character panel while editing: through the session.
        let updated = h.session.viewerState.updateEditedText { document, range in
            #expect(range == 3..<3)
            document.style.fontSize = 50
        }
        #expect(updated)
        // Another panel commits a change to the same layer's styling: the typing survives.
        h.session.editComposition("Tracking") { c in
            c.updateLayer(id) { layer in
                layer.updateProperty(at: .sourceText) { p in
                    if var d = p.base.text { d.style.tracking = 100; p.base = .text(d) }
                }
            }
        }
        h.view.projectDidChange(h.session.project)
        #expect(h.controller.textController?.string == "Hi!")
        h.view.textInput.insertText("?", replacementRange: NSRange(location: NSNotFound, length: 0))
        h.controller.endTextEditing(commit: true)
        let document = try #require(h.layer(id).property(at: .sourceText)?.base.text)
        #expect(document.text == "Hi!?" && document.style.tracking == 100 && document.style.fontSize == 50)
        #expect(h.session.undoName == "Edit Text")
    }

    @Test func undoWhileTypingUndoesTheTyping() throws {
        let h = try ViewerHarness()
        let id = h.add(Layer.text(TextDocument(text: "ab"), in: h.composition))
        h.controller.beginEditing(layerID: id)
        let input = h.view.textInput
        for c in ["c", "d", "e"] { input.insertText(c, replacementRange: NSRange(location: NSNotFound, length: 0)) }
        input.deleteBackward(nil)
        let edit = try #require(h.controller.textController)
        #expect(edit.string == "abcd")
        edit.undo()
        #expect(edit.string == "abcde")
        edit.undo() // the typing was one step
        #expect(edit.string == "ab" && edit.selection == 2..<2)
        edit.redo()
        #expect(edit.string == "abcde")
        h.controller.endTextEditing(commit: true)
        #expect(h.layer(id).property(at: .sourceText)?.base.text?.text == "abcde")
        #expect(h.session.undoName == "Edit Text" && h.session.canUndo)
    }
}
