// OWNER: Viewer workstream (B1). The tracker's region in the viewer: drawn on the tracked layer through
// its projection while it is being placed, moved and resized by dragging (written back to
// `session.tracking.region` in the layer's own pixels), and the analysed path with the point at the
// playhead.
import AppKit
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
@Suite struct ViewerTrackerTests {
    /// A rotated, scaled solid standing in for the tracked footage, with a 40 × 30 region at (60, 50).
    func scene() throws -> (ViewerHarness, UUID) {
        let h = try ViewerHarness()
        var plate = h.solid("Plate", size: PixelSize(width: 240, height: 160), at: Vec2(200, 100))
        plate.transform.rotation = .number(30)
        plate.transform.scale = .vec2(80, 80)
        let id = h.add(plate)
        h.session.selection = Selection()
        var tracking = TrackingState()
        tracking.layerID = id
        tracking.region = Rect(x: 60, y: 50, width: 40, height: 30)
        tracking.isChoosingRegion = true
        h.session.tracking = tracking
        h.view.sessionDidChangeForTests()
        return (h, id)
    }

    func world(_ h: ViewerHarness, _ id: UUID) -> Affine2 {
        Affine2(h.session.preview.evaluator.worldMatrix(of: id, in: h.composition.id, at: h.session.currentTime))
    }

    @Test func theRegionIsDrawnOnTheLayer() throws {
        let (h, id) = try scene()
        let region = try #require(h.controller.scene.trackRegion)
        let w = world(h, id)
        let expected = Rect(x: 60, y: 50, width: 40, height: 30).corners.map(w.apply)
        #expect(region.outline.count == 4 && zip(region.outline, expected).allSatisfy { near($0, $1, 1e-6) })
        #expect(region.handles.count == 8)
        // Not placing it: nothing drawn.
        h.session.tracking.isChoosingRegion = false
        h.view.sessionDidChangeForTests()
        #expect(h.controller.scene.trackRegion == nil)
    }

    @Test func draggingInsideMovesTheRegionInTheLayersPixels() throws {
        let (h, id) = try scene()
        let w = world(h, id)
        let start = w.apply(Vec2(80, 65)), end = w.apply(Vec2(80 + 25, 65 - 10))
        h.drag(start, end, steps: 4)
        let region = try #require(h.session.tracking.region)
        #expect(near(Vec2(region.x, region.y), Vec2(85, 40), 1e-6) && near(Vec2(region.width, region.height), Vec2(40, 30), 1e-9))
        // The layer wasn't selected or moved by the drag.
        #expect(h.session.selection.layerIDs.isEmpty && h.session.undoName == "New Solid Layer")
    }

    @Test func aHandleResizesTheRegionAndEscapePutsItBack() throws {
        let (h, id) = try scene()
        let w = world(h, id)
        // The bottom-right corner, pulled 10 × 20 layer pixels out.
        h.drag(w.apply(Vec2(100, 80)), w.apply(Vec2(110, 100)), steps: 3)
        #expect(h.session.tracking.region.map { near(Vec2($0.width, $0.height), Vec2(50, 50), 1e-6) && $0.x == 60 && $0.y == 50 } == true)
        // The top-left corner: the region's far corner stays.
        h.drag(w.apply(Vec2(60, 50)), w.apply(Vec2(70, 55)), steps: 3)
        let region = try #require(h.session.tracking.region)
        #expect(near(Vec2(region.maxX, region.maxY), Vec2(110, 100), 1e-6) && near(Vec2(region.x, region.y), Vec2(70, 55), 1e-6))
        // Escape mid-drag restores it.
        h.drag(w.apply(Vec2(90, 80)), w.apply(Vec2(140, 120)), steps: 2, release: false)
        #expect(h.session.tracking.region != region)
        h.controller.cancel()
        #expect(h.session.tracking.region == region)
    }

    @Test func theAnalysedPathAndThePointAtThePlayheadAreDrawn() async throws {
        let (h, id) = try scene()
        let rate = h.composition.frameRate
        h.session.tracking.isChoosingRegion = false
        h.session.tracking.path = (0..<5).map { TrackingState.TrackedPoint(time: rate.time(ofFrame: $0), point: Vec2(80 + Double($0) * 4, 65)) }
        h.session.preview.seek(to: rate.time(ofFrame: 2))
        h.view.sessionDidChangeForTests()
        h.controller.refresh()
        let w = world(h, id)
        #expect(h.controller.scene.trackPath.count == 5)
        #expect(near(try #require(h.controller.scene.trackPoint), w.apply(Vec2(88, 65)), 1e-6))
        // PHASMA_VIEWER_SNAPSHOTS=<dir>: the path and the region together, to look at.
        if let dir = ProcessInfo.processInfo.environment["PHASMA_VIEWER_SNAPSHOTS"] {
            h.session.tracking.isChoosingRegion = true
            h.view.sessionDidChangeForTests()
            let frame = try await h.session.preview.frame(at: h.session.currentTime)
            h.view.viewer.display(frame)
            let image = try #require(try await h.view.snapshotImage())
            try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("tracker.png"))
        }
    }
}
