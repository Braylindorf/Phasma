// OWNER: Viewer workstream (B1). Selecting what is seen: a tilted 3D layer viewed through a camera is
// outlined, hit and dragged where the picture shows it (through `Evaluator.projection`), and the drag
// math is checked on hand-built projections too (rule 3: the contract, not a sibling's stand-in).
import AppKit
import Foundation
import Testing
import simd
import PhasmaCore
import PhasmaEval
@testable import PhasmaUI

@MainActor
@Suite struct ViewerProjectionTests {
    /// A 400 × 200 composition with a camera and a 3D solid turned 50° about Y, so its outline is a
    /// trapezoid unlike its 2D affine shadow.
    func tilted() throws -> (ViewerHarness, solid: UUID) {
        let h = try ViewerHarness()
        h.add(Layer.camera(name: "Camera", in: h.composition))
        var solid = h.solid("Card", size: PixelSize(width: 160, height: 100), at: Vec2(200, 100))
        solid.setThreeD(true)
        solid.transform.yRotation = .number(50)
        let id = h.add(solid)
        h.session.selection = Selection()
        return (h, id)
    }

    func projection(_ h: ViewerHarness, _ id: UUID) throws -> LayerProjection {
        try #require(h.session.preview.evaluator.projection(of: id, in: h.composition.id, at: h.session.currentTime))
    }

    @Test func aTiltedLayerIsOutlinedWhereItIsDrawn() throws {
        let (h, id) = try tilted()
        let projected = try projection(h, id)
        #expect(projected.is3D && projected.outline.count == 4)
        h.session.selection.layerIDs = [id]
        h.view.sessionDidChangeForTests()
        let box = try #require(h.controller.scene.boxes.first)
        #expect(zip(box.corners, projected.outline).allSatisfy { near($0, $1, 1e-6) })
        // The 2D affine reduction of the world matrix would be a different shape.
        let affine = Affine2(h.session.preview.evaluator.worldMatrix(of: id, in: h.composition.id, at: .zero))
        let flat = projected.bounds.corners.map(affine.apply)
        #expect(!zip(flat, projected.outline).allSatisfy { near($0, $1, 0.5) })
        // Handles sit on the projected corners and on the projected midpoints of the edges.
        #expect(zip(box.cornerHandles, projected.outline).allSatisfy { near($0, $1, 1e-6) })
        let top = try #require(projected.compositionPoint(Vec2(projected.bounds.center.x, projected.bounds.minY)))
        #expect(box.edgeHandles.contains { near($0.point, top, 1e-6) })
    }

    @Test func clicksHitTheProjectionNotTheFlatShadow() throws {
        let (h, id) = try tilted()
        let projected = try projection(h, id)
        let affine = Affine2(h.session.preview.evaluator.worldMatrix(of: id, in: h.composition.id, at: .zero))
        let bounds = projected.bounds
        // Grid points of the composition: inside the projection selects; inside only the flat shadow doesn't.
        var hitInside = 0, missedOutside = 0
        for x in stride(from: 2.0, to: 400, by: 6) {
            for y in stride(from: 2.0, to: 200, by: 6) {
                let p = Vec2(x, y)
                let inProjection = projected.contains(p)
                let inShadow = affine.isInvertible && bounds.contains(affine.inverse.apply(p))
                guard inProjection != inShadow else { continue }
                h.session.selection = Selection()
                h.click(p)
                if inProjection { #expect(h.session.selection.layerIDs == [id]); hitInside += 1 }
                else { #expect(h.session.selection.layerIDs.isEmpty); missedOutside += 1 }
            }
        }
        #expect(hitInside > 0 && missedOutside > 0)
    }

    @Test func aMarqueeTouchesTheProjectedOutline() throws {
        let (h, id) = try tilted()
        let projected = try projection(h, id)
        let box = Rect(enclosing: projected.outline)
        // Just right of the outline's right-most point: touches nothing.
        let right = box.maxX + 2
        h.drag(Vec2(right, box.minY - 4), Vec2(right + 20, box.maxY + 4))
        #expect(h.session.selection.layerIDs.isEmpty)
        h.drag(Vec2(right + 20, box.minY - 4), Vec2(box.maxX - 3, box.maxY + 4))
        #expect(h.session.selection.layerIDs == [id])
    }

    @Test func draggingATiltedLayerKeepsTheGrabbedPointUnderThePointer() throws {
        let (h, id) = try tilted()
        let projected = try projection(h, id)
        let grabbed = Vec2(projected.bounds.minX + 30, projected.bounds.minY + 20)
        let start = try #require(projected.compositionPoint(grabbed))
        let end = start + Vec2(37, -12)
        let z = h.layer(id).transform.position.base.vec3?.z
        h.drag(start, end, steps: 5)
        #expect(h.session.undoName == "Move")
        let moved = try projection(h, id)
        let drawn = try #require(moved.compositionPoint(grabbed))
        #expect(near(drawn, end, 1e-6))
        // It moved in its parent's plane: its depth is kept.
        #expect(h.layer(id).transform.position.base.vec3?.z == z)
    }

    @Test func scaleHandlesWorkInTheLayersPlane() throws {
        let (h, id) = try tilted()
        let projected = try projection(h, id)
        let bounds = projected.bounds
        h.session.selection.layerIDs = [id]
        h.view.sessionDidChangeForTests()
        // Take the right edge's handle and pull it, in the layer's plane, to 1.5 × its distance from the anchor.
        let anchor = h.layer(id).transform.anchorPoint.base.vec3.map { Vec2($0.x, $0.y) } ?? .zero
        let handle = Vec2(bounds.maxX, bounds.center.y)
        let target = anchor + (handle - anchor) * 1.5
        let a = try #require(projected.compositionPoint(handle)), b = try #require(projected.compositionPoint(target))
        h.drag(a, b, steps: 4)
        #expect(h.session.undoName == "Scale")
        let scale = try #require(h.layer(id).transform.scale.base.vec3)
        #expect(near(scale.x, 150, 1e-6) && near(scale.y, 100, 1e-6))
    }

    // MARK: Hand-built projections (the drag math against the contract)

    /// A pose seen through a hand-built perspective: composition = VP · world, with VP a pinhole of
    /// focal length `f` looking down +z from (cx, cy, −f) and world = T(position) · Ry(θ) · T(−anchor).
    func handPose(position: Vec3, anchor: Vec2, degrees: Double, bounds: Rect) -> LayerPose {
        let f = 800.0, cx = 200.0, cy = 100.0
        // x' = cx + f·(x − cx)/(z + f): homogeneous X = f·x + cx·z, Y = f·y + cy·z, W = z + f.
        let vp = Matrix4(SIMD4(f, 0, 0, 0), SIMD4(0, f, 0, 0), SIMD4(cx, cy, 1, 1), SIMD4(0, 0, 0, f))
        let world = Matrix4.translation(position) * .rotationY(degrees: degrees) * .translation(Vec3(-anchor.x, -anchor.y, 0))
        let matrix = vp * world
        var projection = LayerProjection(matrix: matrix, is3D: true, bounds: bounds, outline: [], depth: 0)
        projection.outline = bounds.corners.compactMap { projection.compositionPoint($0) }
        return LayerPose(id: UUID(), kind: .picture, label: .rose, projection: projection, world: Affine2(world), parentWorld: .identity,
                         worldMatrix: world, parentMatrix: .identity, bounds: bounds, anchor: anchor, isActive: true, isVisible: true,
                         isLocked: false)
    }

    @Test func aHandBuiltProjectionMovesTheGrabbedPointToThePointer() throws {
        let bounds = Rect(x: 0, y: 0, width: 120, height: 80)
        let pose = handPose(position: Vec3(200, 100, 300), anchor: Vec2(60, 40), degrees: 35, bounds: bounds)
        var layer = Layer.solid(name: "Card", color: .white, size: PixelSize(width: 120, height: 80), in: Composition(name: "C"))
        layer.setThreeD(true)
        layer.transform.position = .vec3(200, 100, 300, spatial: true)
        layer.transform.anchorPoint = .vec3(60, 40, 0)
        var composition = Composition(name: "C", size: PixelSize(width: 400, height: 200), duration: MediaTime(seconds: 1))
        composition.insertLayer(layer)
        let grabbed = Vec2(20, 15)
        let start = try #require(pose.point(grabbed))
        let delta = Vec2(-23, 31)
        var poses = [layer.id: pose]
        poses[layer.id]?.id = layer.id
        let moved = TransformDrag.move([layer.id], by: delta, in: composition, poses: poses, at: .zero, grab: (layer.id, grabbed))
        let position = try #require(moved.layer(layer.id)?.transform.position.base.vec3)
        #expect(position.z == 300)
        let after = handPose(position: position, anchor: Vec2(60, 40), degrees: 35, bounds: bounds)
        #expect(near(try #require(after.point(grabbed)), start + delta, 1e-6))
        // And the plane solve is the identity for no movement.
        #expect(near(try #require(pose.parentPlane(through: grabbed).layerPoint(start)), .zero, 1e-9))
    }

    @Test func aHandBuiltProjectionHitsAndOutlinesThroughItsMatrix() {
        let bounds = Rect(x: 0, y: 0, width: 120, height: 80)
        let pose = handPose(position: Vec3(200, 100, 300), anchor: Vec2(60, 40), degrees: 35, bounds: bounds)
        #expect(pose.is3D && pose.corners.count == 4)
        for corner in bounds.corners {
            let drawn = pose.point(corner)!
            #expect(near(pose.layerPoint(drawn)!, corner, 1e-6))
        }
        let centre = pose.point(bounds.center)!
        #expect(pose.contains(centre))
        // A point just past the far (right) edge on screen isn't on the layer.
        let edge = pose.point(Vec2(bounds.maxX, bounds.center.y))!
        #expect(!pose.contains(edge + (edge - centre) * 0.05))
        // Handles are the projected points, so the right edge's handle is on screen where the edge is.
        let handles = LayerGeometry.handles(of: pose)
        #expect(handles.contains { $0.handle == .edge(1) && near($0.point, edge, 1e-9) })
    }

    // MARK: Bounds cache

    @Test func pathTextBoundsFollowTheirMask() {
        let cache = ContentBoundsCache()
        var mask = Mask(name: "Path", path: .ellipse(in: Rect(x: 0, y: 0, width: 200, height: 100)))
        mask.mode = .none
        var data = TextLayerData(TextDocument(text: "On a path"))
        data.pathOptions = TextPathOptions(maskID: mask.id)
        var layer = Layer(name: "Text", source: .text(data), outPoint: MediaTime(seconds: 1))
        layer.masks = [mask]
        var computed = 0
        let compute = { computed += 1; return Rect(x: 0, y: 0, width: Double(computed), height: 1) }
        _ = cache.bounds(of: layer, compute: compute)
        _ = cache.bounds(of: layer, compute: compute)
        #expect(computed == 1)
        // Moving the mask the text follows measures again; an unrelated layer change doesn't.
        layer.masks[0].path.base = .path(.ellipse(in: Rect(x: 40, y: 0, width: 200, height: 100)))
        _ = cache.bounds(of: layer, compute: compute)
        #expect(computed == 2)
        layer.transform.opacity = .number(50)
        _ = cache.bounds(of: layer, compute: compute)
        #expect(computed == 2)
        // A path text whose mask is animated is never reused.
        layer.masks[0].path.keyframes = [Keyframe(time: .zero, value: layer.masks[0].path.base),
                                         Keyframe(time: MediaTime(seconds: 1), value: .path(.ellipse(in: Rect(x: 0, y: 0, width: 10, height: 10))))]
        _ = cache.bounds(of: layer, compute: compute)
        _ = cache.bounds(of: layer, compute: compute)
        #expect(computed == 4)
    }
}
