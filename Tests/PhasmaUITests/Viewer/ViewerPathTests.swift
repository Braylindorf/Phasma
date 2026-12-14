// OWNER: Viewer workstream. Motion paths, the pen tool, the shape tools and editing mask paths.
import AppKit
import Foundation
import Testing
import PhasmaCore
import PhasmaVector
@testable import PhasmaUI

@MainActor
@Suite struct ViewerPathTests {
    // MARK: Motion paths

    /// A layer moving from (100, 100) at 0 s to (300, 100) at 1 s (30 fps).
    func moving() throws -> (ViewerHarness, UUID) {
        let h = try ViewerHarness()
        var layer = h.solid("A", size: PixelSize(width: 20, height: 20), at: Vec2(100, 100))
        var position = AnimatedProperty(.vec2(Vec2(100, 100)), isSpatial: true)
        position.keyframes = [Keyframe(time: .zero, value: .vec2(Vec2(100, 100))), Keyframe(time: MediaTime(seconds: 1), value: .vec2(Vec2(300, 100)))]
        layer.transform.position = position
        return (h, h.add(layer))
    }

    @Test func motionPathHasADotPerFrameAndABoxPerKey() throws {
        let (h, id) = try moving()
        let paths = h.controller.currentMotionPaths()
        #expect(paths.count == 1 && paths[0].layerID == id)
        #expect(paths[0].dots.count == 31) // frames 0 … 30
        #expect(near(paths[0].dots[15], Vec2(200, 100), 1e-6)) // linear: halfway at frame 15
        #expect(paths[0].keys.map(\.point) == [Vec2(100, 100), Vec2(300, 100)])
    }

    @Test func draggingAKeyMovesItInSpace() throws {
        let (h, id) = try moving()
        h.drag(Vec2(300, 100), Vec2(310, 140))
        let keys = h.layer(id).transform.position.keyframes
        #expect(keys[1].value == .vec2(Vec2(310, 140)) && keys[0].value == .vec2(Vec2(100, 100)))
        #expect(h.session.undoName == "Move Keyframe")
    }

    @Test func commandClickTogglesSpatialBezierAndTangentsDragAsDocumented() throws {
        let h = try ViewerHarness()
        var layer = h.solid("A", size: PixelSize(width: 20, height: 20), at: Vec2(100, 100))
        var position = AnimatedProperty(.vec2(Vec2(100, 100)), isSpatial: true)
        position.keyframes = [Keyframe(time: .zero, value: .vec2(Vec2(100, 100))),
                              Keyframe(time: MediaTime(seconds: 1), value: .vec2(Vec2(200, 40))),
                              Keyframe(time: MediaTime(seconds: 2), value: .vec2(Vec2(300, 100)))]
        layer.transform.position = position
        let id = h.add(layer)
        h.click(Vec2(200, 40), .command)
        var key = h.layer(id).transform.position.keyframes[1]
        // Along previous → next (+x), a third of the distance to each neighbour (both hypot(100.0, 60.0)).
        let third = hypot(100.0, 60.0) / 3
        #expect(near(Vec2(key.spatialOut!.x, key.spatialOut!.y), Vec2(third, 0), 1e-9))
        #expect(near(Vec2(key.spatialIn!.x, key.spatialIn!.y), Vec2(-third, 0), 1e-9))
        #expect(h.session.undoName == "Toggle Spatial Interpolation")
        // Drag the outgoing handle to (220, 60): out = (20, 20); in turns opposite, keeping its length.
        h.drag(Vec2(200 + third, 40), Vec2(220, 60))
        key = h.layer(id).transform.position.keyframes[1]
        #expect(near(Vec2(key.spatialOut!.x, key.spatialOut!.y), Vec2(20, 20), 1e-9))
        let n = -Vec2(20, 20) / hypot(20.0, 20.0) * third
        #expect(near(Vec2(key.spatialIn!.x, key.spatialIn!.y), n, 1e-9))
        // ⌥ breaks them: only the dragged one moves.
        h.drag(Vec2(220, 60), Vec2(230, 40), .option)
        key = h.layer(id).transform.position.keyframes[1]
        #expect(near(Vec2(key.spatialOut!.x, key.spatialOut!.y), Vec2(30, 0), 1e-9))
        #expect(near(Vec2(key.spatialIn!.x, key.spatialIn!.y), n, 1e-9))
        // ⌘-click again: straight.
        h.click(Vec2(200, 40), .command)
        key = h.layer(id).transform.position.keyframes[1]
        #expect(key.spatialIn == nil && key.spatialOut == nil)
    }

    @Test func aPenClickOnTheMotionPathAddsAKeyframe() throws {
        let (h, id) = try moving()
        h.session.tool = .pen
        h.click(Vec2(160, 100)) // frame 9 of 30 (x = 100 + 200·9/30)
        let keys = h.layer(id).transform.position.keyframes
        #expect(keys.count == 3 && keys[1].time == FrameRate.fps30.time(ofFrame: 9))
        // The key holds the value the evaluator gives there (the stand-in's arc-length sampling is
        // within a few hundredths of a pixel of the exact 160).
        let shown = h.session.preview.evaluator.value(of: PropertyAddress(compositionID: h.composition.id, layerID: id, path: .position),
                                                      at: FrameRate.fps30.time(ofFrame: 9))?.vec2
        #expect(near(keys[1].value.vec2!, Vec2(160, 100), 0.05) && shown.map { near($0, keys[1].value.vec2!, 1e-9) } == true)
    }

    // MARK: Pen

    @Test func penClicksAndDragsMakeAClosedShapeLayer() throws {
        let h = try ViewerHarness()
        h.session.tool = .pen
        h.click(Vec2(100, 50))                       // corner
        h.drag(Vec2(300, 50), Vec2(320, 60))         // smooth: out = (20, 10), in = −out
        h.drag(Vec2(250, 150), Vec2(240, 170), .option) // ⌥: only the outgoing handle
        #expect(h.composition.layers.isEmpty) // nothing written until the path is finished
        h.click(Vec2(100, 50))                       // the first point closes it
        let layer = try #require(h.composition.layers.first)
        guard case .shape(let data) = layer.source else { Issue.record("not a shape layer"); return }
        let group = data.contents[0]
        let pathItem = try #require(group.items.first { $0.type == .path })
        let path = try #require(pathItem.properties["path"]?.base.path)
        let c = Vec2(200, 100) // a new shape layer's space is the composition's about its centre
        #expect(path.contours[0].isClosed && path.contours[0].vertices.count == 3)
        let v = path.contours[0].vertices
        #expect(near(v[0].point, Vec2(100, 50) - c) && v[0].inTangent == .zero && v[0].outTangent == .zero)
        #expect(near(v[1].point, Vec2(300, 50) - c) && near(v[1].outTangent, Vec2(20, 10)) && near(v[1].inTangent, Vec2(-20, -10)))
        #expect(near(v[2].point, Vec2(250, 150) - c) && near(v[2].outTangent, Vec2(-10, 20)) && v[2].inTangent == .zero)
        #expect(group.items.contains { $0.type == .fill })
        #expect(h.session.undoName == "New Shape" && h.session.selection.layerIDs == [layer.id])
        h.session.undo()
        #expect(h.composition.layers.isEmpty)
    }

    @Test func penOnARotatedLayerDrawsAMaskInLayerPixels() throws {
        let h = try ViewerHarness()
        var layer = h.solid("A", size: PixelSize(width: 200, height: 100), at: Vec2(200, 100))
        layer.transform.rotation = .number(30)
        let id = h.add(layer)
        h.session.tool = .pen
        let points = [Vec2(150, 80), Vec2(250, 90), Vec2(200, 130)]
        for p in points { h.click(p) }
        #expect(h.controller.keyDown(keyCode: 36, characters: "\r", modifiers: [])) // Return finishes an open path
        let mask = try #require(h.layer(id).masks.first)
        let world = Affine2(h.session.preview.evaluator.worldMatrix(of: id, in: h.composition.id, at: .zero))
        let vertices = mask.path.base.path!.contours[0].vertices
        #expect(!mask.path.base.path!.contours[0].isClosed && mask.mode == .none)
        for (v, p) in zip(vertices, points) { #expect(near(world.apply(v.point), p, 1e-9)) }
        #expect(h.session.undoName == "New Mask" && h.session.selection.maskIDs == [mask.id])
    }

    @Test func penAddsDeletesAndConvertsVerticesOnASelectedPath() throws {
        let h = try ViewerHarness()
        var layer = h.solid("A", size: PixelSize(width: 400, height: 200), at: Vec2(200, 100))
        layer.masks = [Mask(path: .rectangle(Rect(x: 100, y: 50, width: 200, height: 100)))]
        let id = h.add(layer)
        let property = PropertyPath(["masks", layer.masks[0].id.uuidString, "path"])
        h.session.tool = .pen
        // A click on the top edge adds a vertex there without changing the shape.
        h.click(Vec2(150, 50))
        var path = h.layer(id).masks[0].path.base.path!
        #expect(path.contours[0].vertices.count == 5 && near(path.contours[0].vertices[1].point, Vec2(150, 50), 1e-6))
        #expect(h.session.undoName == "Add Vertex")
        // ⌥-click converts it to smooth (a third of the way to each neighbour along their line).
        h.click(Vec2(150, 50), .option)
        path = h.layer(id).masks[0].path.base.path!
        #expect(near(path.contours[0].vertices[1].inTangent, Vec2(-50.0 / 3, 0), 1e-6))
        #expect(near(path.contours[0].vertices[1].outTangent, Vec2(150.0 / 3, 0), 1e-6))
        // ⌘-click deletes it.
        h.click(Vec2(150, 50), .command)
        path = h.layer(id).masks[0].path.base.path!
        #expect(path.contours[0].vertices.count == 4 && h.session.undoName == "Delete Vertex")
        _ = property
    }

    @Test func insertingAVertexKeepsTheCurve() throws {
        var path = BezierPath.ellipse(in: Rect(x: 0, y: 0, width: 200, height: 100))
        let original = path
        let index = path.insertVertex(contour: 0, segment: 1, at: 0.3)
        #expect(index == 2 && path.contours[0].vertices.count == 5)
        // Every point of the original segment 1 lies on the two new segments.
        for t in stride(from: 0.0, through: 1.0, by: 0.05) {
            let p = Cubic.point(original.contours[0].segment(1), t)
            let hit = try #require(path.nearestHit(to: p))
            #expect(hit.distance < 1e-6)
        }
    }

    // MARK: Editing paths with the Selection tool

    @Test func draggingAVertexMovesItInLayerSpace() throws {
        let h = try ViewerHarness()
        var layer = h.solid("A", size: PixelSize(width: 200, height: 100), at: Vec2(200, 100))
        layer.transform.scale = .vec2(200, 100)
        layer.masks = [Mask(path: .rectangle(Rect(x: 50, y: 25, width: 100, height: 50)))]
        let id = h.add(layer)
        // Layer (50, 25) is at composition (100, 75): x is doubled about the anchor (100, 50).
        h.drag(Vec2(100, 75), Vec2(120, 85))
        let v = h.layer(id).masks[0].path.base.path!.contours[0].vertices[0]
        #expect(near(v.point, Vec2(60, 35), 1e-9))
        #expect(h.session.undoName == "Move Vertices")
        #expect(h.controller.selectedVertices.count == 1)
        // Arrow keys nudge the selected vertex 1 composition pixel (½ a layer pixel across).
        #expect(h.controller.keyDown(keyCode: 124, characters: "", modifiers: []))
        #expect(near(h.layer(id).masks[0].path.base.path!.contours[0].vertices[0].point, Vec2(60.5, 35), 1e-9))
        h.session.undo()
        h.session.undo()
        #expect(h.layer(id).masks[0].path.base.path!.contours[0].vertices[0].point == Vec2(50, 25))
    }

    @Test func animatedPathsGetAKeyframeAtThePlayhead() throws {
        let h = try ViewerHarness()
        var layer = h.solid("A", size: PixelSize(width: 400, height: 200), at: Vec2(200, 100))
        var mask = Mask(path: .rectangle(Rect(x: 100, y: 50, width: 200, height: 100)))
        mask.path.keyframes = [Keyframe(time: .zero, value: mask.path.base)]
        layer.masks = [mask]
        let id = h.add(layer)
        h.session.preview.seek(to: MediaTime(seconds: 2))
        h.drag(Vec2(300, 150), Vec2(310, 160))
        let keys = h.layer(id).masks[0].path.keyframes
        #expect(keys.count == 2 && keys[1].time == MediaTime(seconds: 2))
        #expect(keys[1].value.path?.contours[0].vertices[2].point == Vec2(310, 160))
    }

    // MARK: Shape tools

    @Test func shapeToolDrawsAMaskInARotatedLayersSpace() throws {
        let h = try ViewerHarness()
        var layer = h.solid("A", size: PixelSize(width: 200, height: 100), at: Vec2(200, 100))
        layer.transform.rotation = .number(30)
        let id = h.add(layer)
        h.session.tool = .rectangle
        #expect(h.session.shapeToolTarget == .mask(layerID: id))
        let a = Vec2(170, 70), b = Vec2(240, 140)
        h.drag(a, b)
        let mask = try #require(h.layer(id).masks.first)
        let world = Affine2(h.session.preview.evaluator.worldMatrix(of: id, in: h.composition.id, at: .zero))
        let la = world.inverse.apply(a), lb = world.inverse.apply(b)
        let expected = BezierPath.rectangle(Rect(from: la, to: lb))
        let path = mask.path.base.path!
        for (v, e) in zip(path.contours[0].vertices, expected.contours[0].vertices) { #expect(near(v.point, e.point, 1e-9)) }
        #expect(h.session.undoName == "New Mask" && h.layer(id).masks.count == 1)
        h.session.undo()
        #expect(h.layer(id).masks.isEmpty)
    }

    @Test func shapeToolMakesAShapeLayerWithNothingSelected() throws {
        let h = try ViewerHarness()
        h.session.tool = .ellipse
        #expect(h.session.shapeToolTarget == .newShapeLayer)
        h.drag(Vec2(100, 50), Vec2(160, 70), .shift) // ⇧: a circle 60 across
        let layer = try #require(h.composition.layers.first)
        guard case .shape(let data) = layer.source else { Issue.record("not a shape"); return }
        let group = data.contents[0]
        #expect(group.properties["position"]?.base == .vec2(Vec2(130, 80) - Vec2(200, 100)))
        let ellipse = try #require(group.items.first { $0.type == .ellipse })
        #expect(ellipse.properties["size"]?.base == .vec2(Vec2(60, 60)))
        #expect(group.items.contains { $0.type == .fill } && h.session.undoName == "New Shape")
        // Drawn into the selected shape layer next, as a new group on top.
        h.session.tool = .rectangle
        h.drag(Vec2(200, 100), Vec2(220, 110), .option) // ⌥: from the centre, 40 × 20
        guard case .shape(let after) = h.layer(layer.id).source else { return }
        #expect(after.contents.count == 2 && after.contents[0].name == "Rectangle 1")
        #expect(after.contents[0].properties["position"]?.base == .vec2(.zero))
        #expect(after.contents[0].items[0].properties["size"]?.base == .vec2(Vec2(40, 20)))
    }

    @Test func starToolsArrowKeysChangePointCount() throws {
        let h = try ViewerHarness()
        h.session.tool = .star
        h.drag(Vec2(200, 100), Vec2(200, 40), release: false)
        #expect(h.controller.keyDown(keyCode: 126, characters: "", modifiers: []))
        #expect(h.controller.keyDown(keyCode: 126, characters: "", modifiers: []))
        h.controller.mouseUp(h.event(Vec2(200, 40)))
        let layer = try #require(h.composition.layers.first)
        let star = try #require(layer.source.shape?.contents[0].items.first { $0.type == .polystar })
        #expect(star.properties["points"]?.base == .number(7) && star.properties["outerRadius"]?.base == .number(60))
        #expect(star.properties["innerRadius"]?.base == .number(30) && star.properties["type"]?.base == .choice(0))
        #expect(near(star.properties["rotation"]?.base.number ?? 1, 0, 1e-9)) // a point toward the pointer (straight up)
    }

    /// Tool keys are the menu bar's (View ▸ Tools), sent as the app receives them with the viewer focused.
    @Test func qCyclesTheShapeTools() throws {
        let h = try ViewerHarness()
        var seen: [Tool] = []
        for _ in 0..<6 {
            #expect(h.key("q", code: 12) == Command.selectTool.selector)
            seen.append(h.session.tool)
        }
        #expect(seen == [.rectangle, .roundedRectangle, .ellipse, .polygon, .star, .rectangle])
        h.key("v", code: 9)
        #expect(h.session.tool == .selection)
        h.key("t", code: 17, flags: .command)
        #expect(h.session.tool == .text)
    }
}
