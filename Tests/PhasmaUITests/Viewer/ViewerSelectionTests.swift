// OWNER: Viewer workstream. Clicking, cycling, marquee selection and snapping.
import AppKit
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
@Suite struct ViewerSelectionTests {
    /// Three overlapping solids; `top` is first in the stack.
    func stack() throws -> (ViewerHarness, bottom: UUID, middle: UUID, top: UUID) {
        let h = try ViewerHarness()
        let bottom = h.add(h.solid("Bottom", size: PixelSize(width: 200, height: 100), at: Vec2(200, 100)))
        let middle = h.add(h.solid("Middle", size: PixelSize(width: 100, height: 100), at: Vec2(200, 100)))
        let top = h.add(h.solid("Top", size: PixelSize(width: 40, height: 40), at: Vec2(200, 100)))
        h.session.selection = Selection()
        return (h, bottom, middle, top)
    }

    @Test func clickSelectsTheTopmostAndClickingAgainReachesBeneath() throws {
        let (h, bottom, middle, top) = try stack()
        let p = Vec2(205, 95)
        h.click(p)
        #expect(h.session.selection.layerIDs == [top])
        h.click(p)
        #expect(h.session.selection.layerIDs == [middle])
        h.click(p)
        #expect(h.session.selection.layerIDs == [bottom])
        h.click(p)
        #expect(h.session.selection.layerIDs == [top]) // wraps around
        // Only the middle and bottom are under (140, 100).
        h.click(Vec2(140, 100))
        #expect(h.session.selection.layerIDs == [bottom])
    }

    @Test func lockedAndHiddenLayersDontSelectAndEmptySpaceDeselects() throws {
        let (h, bottom, middle, top) = try stack()
        h.session.editComposition("Lock") { $0.updateLayer(top) { $0.switches.isLocked = true } }
        h.session.editComposition("Hide") { $0.updateLayer(middle) { $0.switches.isVisible = false } }
        h.click(Vec2(200, 100))
        #expect(h.session.selection.layerIDs == [bottom])
        h.click(Vec2(390, 10))
        #expect(h.session.selection.layerIDs.isEmpty)
    }

    @Test func shiftAddsAndRemoves() throws {
        let (h, bottom, _, top) = try stack()
        h.click(Vec2(200, 100))
        h.click(Vec2(120, 100), .shift)
        #expect(h.session.selection.layerIDs == [top, bottom])
        h.click(Vec2(200, 100), .shift)
        #expect(h.session.selection.layerIDs == [bottom])
    }

    @Test func aMarqueeSelectsEveryLayerItTouches() throws {
        let h = try ViewerHarness()
        let a = h.add(h.solid("A", size: PixelSize(width: 40, height: 40), at: Vec2(60, 60)))
        var rotated = h.solid("B", size: PixelSize(width: 40, height: 40), at: Vec2(200, 60))
        rotated.transform.rotation = .number(45)
        let b = h.add(rotated)
        let c = h.add(h.solid("C", size: PixelSize(width: 40, height: 40), at: Vec2(340, 160)))
        h.session.selection = Selection()
        // From empty space across A and the rotated B's corner (its box reaches x ≈ 171.7 at y = 60).
        h.drag(Vec2(5, 5), Vec2(175, 62))
        #expect(h.session.selection.layerIDs == [a, b])
        #expect(h.session.undoName == "New Solid Layer") // selecting isn't an edit
        // A rectangle that misses B's rotated corners selects nothing there.
        h.drag(Vec2(165, 5), Vec2(172, 30))
        #expect(h.session.selection.layerIDs.isEmpty)
        h.drag(Vec2(395, 195), Vec2(330, 150), .shift)
        #expect(h.session.selection.layerIDs == [c])
    }

    @Test func movesSnapExactlyToTheCompositionCentreAndEdges() throws {
        let h = try ViewerHarness()
        h.session.isSnappingEnabled = true
        let id = h.add(h.solid("A", size: PixelSize(width: 50, height: 30), at: Vec2(100, 50)))
        // Threshold: 7 points; the composition is 2.5 points per pixel here, so 2.8 pixels.
        h.drag(Vec2(100, 50), Vec2(198.5, 101.75), release: false)
        #expect(!h.controller.scene.snapLines.isEmpty)
        h.controller.mouseUp(h.event(Vec2(198.5, 101.75)))
        #expect(h.vec(.position, id) == Vec2(200, 100))
        #expect(h.controller.scene.snapLines.isEmpty)
        // The left edge (x − 25) onto x = 0.
        h.drag(Vec2(200, 100), Vec2(26.5, 100))
        #expect(h.vec(.position, id) == Vec2(25, 100))
        // ⌘ inverts snapping while dragging.
        h.drag(Vec2(25, 100), Vec2(26.5, 100), .command)
        #expect(h.vec(.position, id) == Vec2(26.5, 100))
    }

    @Test func movesSnapToOtherLayersAndGuides() throws {
        let h = try ViewerHarness()
        h.session.isSnappingEnabled = true
        let other = h.add(h.solid("Other", size: PixelSize(width: 60, height: 60), at: Vec2(300, 60)))
        let id = h.add(h.solid("A", size: PixelSize(width: 20, height: 20), at: Vec2(100, 150)))
        _ = other
        // A's right edge (x + 10) to the other's left edge (270).
        h.drag(Vec2(100, 150), Vec2(258.8, 150.3))
        #expect(near(h.vec(.position, id), Vec2(260, 150.3), 1e-9))
        let compositionID = h.composition.id
        h.session.viewerState.setGuides([ViewerGuide(axis: .horizontal, position: 177)], in: compositionID)
        // A's bottom (y + 10) onto the guide.
        h.drag(Vec2(260, 150), Vec2(260, 168.2))
        #expect(near(h.vec(.position, id), Vec2(260, 167), 1e-9))
    }

    @Test func doubleClickingANestedCompositionOpensIt() throws {
        let h = try ViewerHarness()
        let nested = Composition(name: "Nested", size: PixelSize(width: 100, height: 100), duration: MediaTime(seconds: 2))
        h.session.edit("Add") { $0.addComposition(nested) }
        let main = h.composition
        h.add(Layer.precomp(nested, in: main))
        h.click(Vec2(200, 100), clicks: 2)
        #expect(h.session.activeCompositionID == nested.id)
    }

    @Test func nullsShowTheirSquareAndTheSelectionShowsBoxes() throws {
        let h = try ViewerHarness()
        let null = h.add(Layer.null(in: h.composition))
        let solid = h.add(h.solid("S", size: PixelSize(width: 10, height: 10), at: Vec2(50, 50)))
        var s = Selection()
        s.layerIDs = [solid]
        h.session.selection = s
        let scene = h.controller.buildScene()
        #expect(scene.nulls.count == 1 && scene.nulls[0] == [Vec2(200, 100), Vec2(300, 100), Vec2(300, 200), Vec2(200, 200)])
        #expect(scene.boxes.map(\.id) == [solid] && scene.boxes[0].showsHandles)
        s.layerIDs = [null]
        h.session.selection = s
        #expect(h.controller.buildScene().boxes.first?.isNull == true)
        h.session.viewerState.showsLayerControls = false
        #expect(h.controller.buildScene().boxes.isEmpty)
    }
}
