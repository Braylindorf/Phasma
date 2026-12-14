// OWNER: Viewer workstream. Selecting and transforming layers with synthetic pointer events.
import AppKit
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
@Suite struct ViewerTransformTests {
    /// A 100 × 50 solid centred at (200, 100) in a 400 × 200 composition.
    func setUp() throws -> (ViewerHarness, UUID) {
        let h = try ViewerHarness()
        let id = h.add(h.solid("A", size: PixelSize(width: 100, height: 50), at: Vec2(200, 100)))
        return (h, id)
    }

    @Test func dragMovesByTheExactDeltaAsOneUndoStep() throws {
        let (h, id) = try setUp()
        h.drag(Vec2(210, 105), Vec2(240.5, 125.25))
        #expect(h.vec(.position, id) == Vec2(230.5, 120.25))
        #expect(h.session.undoName == "Move" && !h.session.isEditingInteractively)
        h.session.undo()
        #expect(h.vec(.position, id) == Vec2(200, 100) && h.session.undoName == "New Solid Layer")
    }

    @Test func escapeCancelsADrag() throws {
        let (h, id) = try setUp()
        h.drag(Vec2(210, 105), Vec2(260, 130), release: false)
        #expect(h.vec(.position, id) == Vec2(250, 125)) // the preview follows the pointer
        #expect(h.controller.keyDown(keyCode: 53, characters: "\u{1b}", modifiers: []))
        #expect(h.vec(.position, id) == Vec2(200, 100) && h.session.undoName == "New Solid Layer")
        h.controller.mouseUp(h.event(Vec2(260, 130)))
        #expect(h.session.undoName == "New Solid Layer")
    }

    @Test func shiftConstrainsToAnAxisAndArrowsNudge() throws {
        let (h, id) = try setUp()
        h.drag(Vec2(200, 100), Vec2(230, 110), .shift)
        #expect(h.vec(.position, id) == Vec2(230, 100))
        #expect(h.controller.keyDown(keyCode: 124, characters: "", modifiers: []))
        #expect(h.vec(.position, id) == Vec2(231, 100))
        #expect(h.controller.keyDown(keyCode: 125, characters: "", modifiers: .shift))
        #expect(h.vec(.position, id) == Vec2(231, 110) && h.session.undoName == "Nudge")
    }

    @Test func aClickWithoutMovingChangesNothing() throws {
        let (h, _) = try setUp()
        let before = h.session.project
        h.click(Vec2(200, 100))
        #expect(h.session.project == before && h.session.undoName == "New Solid Layer")
    }

    @Test func animatedPositionGetsAKeyframeAtThePlayhead() throws {
        let (h, id) = try setUp()
        h.session.editComposition("Stopwatch") { $0.setAnimated(true, of: .position, layer: id, at: .zero) }
        h.session.preview.seek(to: MediaTime(seconds: 1))
        h.drag(Vec2(200, 100), Vec2(300, 100))
        let property = h.layer(id).transform.position
        #expect(property.keyframes.count == 2)
        #expect(property.keyframes.last?.time == MediaTime(seconds: 1) && property.keyframes.last?.value == .vec2(Vec2(300, 100)))
    }

    @Test func cornerScalesAboutTheAnchor() throws {
        let (h, id) = try setUp()
        // Bottom-right corner (250, 125) to (300, 150): twice as far from the anchor (200, 100).
        h.drag(Vec2(250, 125), Vec2(300, 150))
        #expect(near(h.vec(.scale, id), Vec2(200, 200)) && h.session.undoName == "Scale")
        #expect(h.vec(.position, id) == Vec2(200, 100))
        // An edge changes one axis; ⇧ keeps proportions.
        h.drag(Vec2(300, 100), Vec2(350, 100))
        #expect(near(h.vec(.scale, id), Vec2(300, 200)))
        h.drag(Vec2(350, 100), Vec2(400, 100), .shift) // the right edge is at 350 now
        #expect(near(h.vec(.scale, id), Vec2(400, 200 * 4 / 3), 1e-9))
    }

    @Test func commandScalesAboutTheOppositeCorner() throws {
        let (h, id) = try setUp()
        let topLeft = h.world(id, Vec2(0, 0))
        h.drag(Vec2(250, 125), Vec2(300, 175), .command)
        // The top-left corner stays put; the bottom-right follows the pointer (150 × 100 from 100 × 50).
        #expect(near(h.world(id, Vec2(0, 0)), topLeft, 1e-9))
        #expect(near(h.world(id, Vec2(100, 50)), Vec2(300, 175), 1e-9))
        #expect(near(h.vec(.scale, id), Vec2(150, 200)))
    }

    @Test func rotationAccumulatesWholeTurns() throws {
        let (h, id) = try setUp()
        h.session.tool = .rotate
        let center = Vec2(200, 100), radius = 80.0
        func at(_ degrees: Double) -> Vec2 {
            let r = degrees * .pi / 180
            return center + Vec2(cos(r), sin(r)) * radius
        }
        h.controller.mouseDown(h.event(at(0)))
        for step in 1...37 { h.controller.mouseDragged(h.event(at(Double(step) * 10))) }
        h.controller.mouseUp(h.event(at(370)))
        #expect(near(h.value(.rotation, id)?.number ?? 0, 370, 1e-9))
        #expect(h.session.undoName == "Rotate")
        // ⇧ lands on 45° steps; counter-clockwise turns back.
        h.controller.mouseDown(h.event(at(10)))
        for step in 1...4 { h.controller.mouseDragged(h.event(at(10 - Double(step) * 10))) }
        h.controller.mouseUp(h.event(at(-30)))
        #expect(near(h.value(.rotation, id)?.number ?? 0, 330, 1e-9))
        h.controller.mouseDown(h.event(at(0), .shift))
        h.controller.mouseDragged(h.event(at(20), .shift))
        h.controller.mouseUp(h.event(at(20), .shift))
        #expect(h.value(.rotation, id)?.number == 360)
    }

    @Test func selectionToolRotatesFromOutsideACorner() throws {
        let (h, id) = try setUp()
        // Just outside the top-right corner (250, 75): rotate about the anchor.
        let start = Vec2(250, 75) + Vec2(4, -4)
        let angle0 = atan2(start.y - 100, start.x - 200)
        let end = Vec2(200 + cos(angle0 + .pi / 2) * hypot(54.0, 29.0), 100 + sin(angle0 + .pi / 2) * hypot(54.0, 29.0))
        h.controller.mouseDown(h.event(start))
        for t in 1...9 {
            let a = angle0 + Double(t) / 9 * .pi / 2
            h.controller.mouseDragged(h.event(Vec2(200 + cos(a) * hypot(54.0, 29.0), 100 + sin(a) * hypot(54.0, 29.0))))
        }
        h.controller.mouseUp(h.event(end))
        #expect(near(h.value(.rotation, id)?.number ?? 0, 90, 1e-6))
    }

    @Test func anchorToolKeepsThePictureInPlace() throws {
        let h = try ViewerHarness()
        var layer = h.solid("A", size: PixelSize(width: 100, height: 50), at: Vec2(200, 100))
        layer.transform.rotation = .number(33)
        layer.transform.scale = .vec2(150, -80)
        let id = h.add(layer)
        let corners = [Vec2(0, 0), Vec2(100, 0), Vec2(100, 50), Vec2(0, 50)]
        let before = corners.map { h.world(id, $0) }
        h.session.tool = .anchorPoint
        h.drag(Vec2(200, 100), Vec2(231.25, 87.5))
        let after = corners.map { h.world(id, $0) }
        for (a, b) in zip(before, after) { #expect(near(a, b, 1e-6)) }
        // The anchor now sits under where the pointer took it.
        #expect(near(h.world(id, h.vec(.anchorPoint, id)), Vec2(231.25, 87.5), 1e-6))
        #expect(h.session.undoName == "Move Anchor Point")
    }

    @Test func aParentedLayerMovesInItsParentsSpace() throws {
        let h = try ViewerHarness()
        var parent = Layer.null(name: "P", in: h.composition)
        parent.transform.position = .vec2(100, 100, spatial: true)
        parent.transform.rotation = .number(90)
        parent.transform.scale = .vec2(200, 50)
        let parentID = h.add(parent)
        var child = h.solid("C", size: PixelSize(width: 20, height: 20), at: Vec2(30, 40))
        child.parentID = parentID
        let childID = h.add(child)
        let anchor = h.vec(.anchorPoint, childID)
        let before = h.world(childID, anchor)
        h.drag(before, before + Vec2(10, -6))
        #expect(near(h.world(childID, anchor), before + Vec2(10, -6), 1e-9))
        // The position is in the parent's (rotated, unevenly scaled) space: carried back it lands there.
        let parentWorld = Affine2(h.session.preview.evaluator.worldMatrix(of: parentID, in: h.composition.id, at: .zero))
        #expect(near(parentWorld.apply(h.vec(.position, childID)), before + Vec2(10, -6), 1e-9))
        #expect(h.vec(.position, parentID) == Vec2(100, 100)) // the parent didn't move
    }

    @Test func severalLayersMoveTogetherAndChildrenOfSelectedParentsOnlyFollow() throws {
        let h = try ViewerHarness()
        let a = h.add(h.solid("A", size: PixelSize(width: 50, height: 50), at: Vec2(100, 100)))
        let b = h.add(h.solid("B", size: PixelSize(width: 50, height: 50), at: Vec2(300, 100)))
        var c = h.solid("C", size: PixelSize(width: 10, height: 10), at: Vec2(10, 10))
        c.parentID = a
        let cID = h.add(c)
        var s = Selection()
        s.layerIDs = [a, b, cID]
        h.session.selection = s
        h.drag(Vec2(300, 100), Vec2(320, 90))
        #expect(h.vec(.position, a) == Vec2(120, 90) && h.vec(.position, b) == Vec2(320, 90))
        #expect(h.vec(.position, cID) == Vec2(10, 10)) // follows its parent; not moved twice
        #expect(h.session.undoName == "Move")
    }
}
