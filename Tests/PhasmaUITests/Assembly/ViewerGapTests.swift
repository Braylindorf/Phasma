// OWNER: Interface workstream (A1). The viewer gaps Round 1 left: the Zoom tool's marquee frames the
// rectangle drawn, and scale handles snap to guides, edges and centres.
import AppKit
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
@Suite struct ViewerGapTests {
    @Test func zoomToolMarqueeFramesTheRectangle() throws {
        let h = try ViewerHarness()
        h.session.tool = .zoom
        let before = h.controller.currentPercent()
        // A click still steps in.
        h.click(Vec2(200, 100))
        #expect(h.controller.currentPercent() > before)
        // A drag around (100, 50)–(200, 100) fills the view with it, centred.
        h.controller.setViewport(Viewport(zoom: .fit))
        h.drag(Vec2(100, 50), Vec2(200, 100))
        let m = h.controller.mapping
        let size = h.view.overlay.bounds.size
        let a = m.view(Vec2(100, 50)), b = m.view(Vec2(200, 100))
        #expect(abs((a.x + b.x) / 2 - size.width / 2) < 0.5 && abs((a.y + b.y) / 2 - size.height / 2) < 0.5)
        // The rectangle (2:1) is wider than the view's aspect allows: its width fills the view.
        #expect(abs((b.x - a.x) - min(size.width, size.height * 2)) < 1)
        #expect(h.controller.buildScene().marquee == nil)
    }

    @Test func scaleHandlesSnapToGuides() throws {
        let h = try ViewerHarness()
        h.session.isSnappingEnabled = true
        // A 40 × 40 solid centred at (100, 100): its bottom-right corner at (120, 120); the composition's
        // horizontal centre line is y = 100 and a guide sits at x = 150.
        let id = h.add(h.solid("A", size: PixelSize(width: 40, height: 40), at: Vec2(100, 100)))
        h.session.viewerState.setGuides([ViewerGuide(axis: .vertical, position: 150)], in: h.composition.id)
        h.session.selectLayers([id])
        h.controller.refresh()
        // Drag the corner to just short of the guide: it lands on it.
        h.drag(Vec2(120, 120), Vec2(147.3, 130.4))
        let scale = h.vec(.scale, id)
        // About the anchor (the centre): the right edge on the guide at 150 is a half-width of 50 for
        // a 20 px half-width, 250%; y follows the pointer, unsnapped: (130.4 − 100) / 20.
        #expect(abs(scale.x - 250) < 1e-6 && abs(scale.y - 152) < 1e-6, "scale \(scale)")
        #expect(h.session.undoName == "Scale")
    }

    @Test func theFreeTransformBoxRotatesAboutItsCentre() throws {
        let h = try ViewerHarness()
        var layer = h.solid("A", size: PixelSize(width: 400, height: 200), at: Vec2(200, 100))
        layer.masks = [Mask(path: .rectangle(Rect(x: 100, y: 50, width: 100, height: 50)))]
        let id = h.add(layer)
        h.click(Vec2(150, 50), clicks: 2)
        // From just outside the bottom-right corner, a quarter turn clockwise about the centre (150, 75)
        // with ⇧ (45° steps) so the result is exact.
        let c = Vec2(150, 75)
        let start = Vec2(205, 104)
        let v = start - c
        let end = c + Vec2(-v.y, v.x) // the start rotated 90° clockwise (y down)
        h.drag(start, end, steps: 8, .shift)
        let points = h.layer(id).masks[0].path.base.path!.contours[0].vertices.map(\.point)
        let expected = [Vec2(100, 50), Vec2(200, 50), Vec2(200, 100), Vec2(100, 100)].map { p -> Vec2 in let d = p - c; return c + Vec2(-d.y, d.x) }
        #expect(zip(points, expected).allSatisfy { near($0, $1, 1e-6) }, "\(points)")
        #expect(h.session.undoName == "Free Transform Points")
    }

    /// Box text being edited shows handles; dragging the bottom-right one resizes the box from its
    /// top-left, committed with the typing.
    @Test func boxTextResizesFromItsHandles() throws {
        let h = try ViewerHarness()
        h.session.tool = .text
        h.drag(Vec2(50, 40), Vec2(250, 120))
        let id = try #require(h.session.textEditing?.layerID)
        h.view.textInput.insertText("Boxed", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(h.controller.buildScene().text?.box == Rect(x: 0, y: 0, width: 200, height: 80))
        h.drag(Vec2(250, 120), Vec2(290, 150))
        #expect(h.controller.textController?.document.boxSize == Vec2(240, 110))
        h.controller.endTextEditing(commit: true)
        let committed = h.layer(id).property(at: .sourceText)?.base.text
        #expect(committed?.boxSize == Vec2(240, 110) && committed?.text == "Boxed")
        #expect(h.layer(id).transform.position.base == .vec2(Vec2(50, 40)))
    }
}
