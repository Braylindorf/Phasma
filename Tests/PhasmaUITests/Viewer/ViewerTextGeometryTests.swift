// OWNER: Viewer workstream (B1). Text edited in place on a rotated, scaled and parented layer: the box,
// its handles, the caret and the selection are drawn and hit where the glyphs are (through the layer's
// projection), and the box resizes from every handle with the edges not taken staying put.
import AppKit
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
@Suite struct ViewerTextGeometryTests {
    /// Box text in a rotated, scaled layer under a rotated parent.
    func scene() throws -> (ViewerHarness, text: UUID) {
        let h = try ViewerHarness(size: PixelSize(width: 800, height: 600), viewSize: CGSize(width: 1000, height: 780))
        var parent = Layer.null(name: "Rig", in: h.composition)
        parent.transform.position = .vec2(400, 300, spatial: true)
        parent.transform.rotation = .number(15)
        let rig = h.add(parent)
        var document = TextDocument(text: "Hello rotated world", style: TextStyle(fontName: "HelveticaNeue", fontSize: 36))
        document.boxSize = Vec2(260, 120)
        var layer = Layer.text(document, name: "Box", position: Vec2(-60, -40), in: h.composition)
        layer.transform.rotation = .number(20)
        layer.transform.scale = .vec2(120, 90)
        layer.parentID = rig
        let id = h.add(layer)
        h.session.selection = Selection()
        return (h, id)
    }

    func world(_ h: ViewerHarness, _ id: UUID) -> Affine2 {
        Affine2(h.session.preview.evaluator.worldMatrix(of: id, in: h.composition.id, at: h.session.currentTime))
    }

    @Test func theBoxAndCaretAreDrawnThroughTheLayersTransform() throws {
        let (h, id) = try scene()
        h.controller.beginEditing(layerID: id)
        h.view.sessionDidChangeForTests()
        let overlay = try #require(h.controller.scene.text)
        let w = world(h, id)
        let box = try #require(overlay.box)
        for corner in box.corners { #expect(near(try #require(overlay.point(corner)), w.apply(corner), 1e-6)) }
        let edit = try #require(h.controller.textController)
        let caret = edit.caretRect
        #expect(near(try #require(overlay.point(Vec2(caret.minX, caret.minY))), w.apply(Vec2(caret.minX, caret.minY)), 1e-6))
        h.controller.endTextEditing(commit: false)
    }

    @Test func clickingPutsTheCaretAtTheGlyphUnderThePointer() throws {
        let (h, id) = try scene()
        h.controller.beginEditing(layerID: id)
        let edit = try #require(h.controller.textController)
        let w = world(h, id)
        for index in [0, 6, 14] {
            // The middle of the caret at `index`, a little right (inside the glyph that follows).
            edit.setSelection(anchor: index, head: index)
            let r = edit.caretRect
            let local = Vec2(r.minX + 2, r.minY + r.height / 2)
            h.session.tool = .selection
            h.click(w.apply(local))
            #expect(edit.selection == index..<index, "clicked at \(index), got \(edit.selection)")
        }
        h.controller.endTextEditing(commit: false)
    }

    @Test func theBoxResizesFromEveryHandleKeepingTheOtherEdges() throws {
        for handle in TextBoxHandle.allCases {
            let (h, id) = try scene()
            h.controller.beginEditing(layerID: id)
            let size = Vec2(260, 120)
            let box = Rect(x: 0, y: 0, width: size.x, height: size.y)
            let before = world(h, id)
            // The edges and corner not taken, in the composition, before.
            let fixed = Vec2(handle.movesLeft ? box.maxX : box.minX, handle.movesTop ? box.maxY : box.minY)
            let fixedBefore = before.apply(fixed)
            // Pull the handle 30 layer pixels outward on the axes it moves.
            let outward = Vec2(handle.movesLeft ? -30 : handle.movesRight ? 30 : 0, handle.movesTop ? -30 : handle.movesBottom ? 30 : 0)
            let start = before.apply(handle.point(in: box))
            let end = before.apply(handle.point(in: box) + outward)
            h.drag(start, end, steps: 3)
            let edit = try #require(h.controller.textController)
            let grown = try #require(edit.document.boxSize)
            #expect(near(grown, size + Vec2(abs(outward.x), abs(outward.y)), 1e-6), "\(handle): \(grown)")
            // The opposite corner hasn't moved on screen; the handle is where it was dropped.
            let after = world(h, id)
            let fixedAfter = after.apply(fixed + Vec2(handle.movesLeft ? 30 : 0, handle.movesTop ? 30 : 0))
            #expect(near(fixedAfter, fixedBefore, 1e-6), "\(handle)")
            #expect(near(after.apply(handle.point(in: Rect(x: 0, y: 0, width: grown.x, height: grown.y))), end, 1e-6), "\(handle)")
            h.controller.endTextEditing(commit: true)
            #expect(h.layer(id).property(at: .sourceText)?.base.text?.boxSize == grown)
        }
    }
}
