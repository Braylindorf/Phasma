import Foundation
import PhasmaCore
import PhasmaEval
import simd
import Testing

@Suite struct LayerProjectionTests {
    private let size = PixelSize(width: 360, height: 200)

    private func evaluator(_ comp: Composition) -> Evaluator {
        var project = Project()
        project.compositions = [comp]
        return Evaluator(project: project)
    }

    private func card(in comp: Composition, at position: Vec3, tilt: Double = 0) -> Layer {
        var layer = Layer.solid(color: .white, size: PixelSize(width: 40, height: 40), in: comp)
        layer.switches.is3D = true
        layer.transform.position = .vec3(position.x, position.y, position.z)
        layer.transform.anchorPoint = .vec3(20, 20, 0)
        layer.transform.yRotation = .number(tilt)
        return layer
    }

    @Test func dollyAndParentedTiltMatchThePlannedMatrices() throws {
        var comp = Composition(size: size)
        var camera = Layer.camera(in: comp)
        camera.transform.position = .vec3(180, 100, -250)
        var parent = Layer.null(in: comp)
        parent.transform.position = .vec2(14, 18)
        parent.transform.anchorPoint = .vec2(0, 0)
        parent.transform.rotation = .number(15)
        var tilted = card(in: comp, at: Vec3(185, 100, 0), tilt: 35)
        tilted.parentID = parent.id
        tilted.transform.anchorPoint = .vec3(20, 20, 12)
        comp.layers = [camera, tilted, parent]
        let eval = evaluator(comp)
        let plan = try #require(eval.plan(comp.id, RenderRequest(time: .zero)))
        let sample = try #require(plan.layers.first).centerSample
        let expected = try #require(plan.camera).viewProjection * sample.transform
        let projection = try #require(eval.projection(of: tilted.id, in: comp.id, at: .zero))
        #expect(projection.matrix == expected && projection.bounds == sample.bounds)
        #expect(projection.outline.count == 4)
        #expect(projection.depth == expected.apply(sample.anchor).z)
        let inside = expected.apply(Vec2(20, 20))
        let outside = expected.apply(Vec2(42, 20))
        #expect(eval.layers(at: inside, in: comp.id, at: .zero).first == tilted.id)
        #expect(!eval.layers(at: outside, in: comp.id, at: .zero).contains(tilted.id))
        let local = try #require(projection.layerPoint(inside))
        #expect(simd_distance(local, Vec2(20, 20)) < 1e-8)
        let bulk = eval.projections(of: [tilted.id, camera.id, UUID()], in: comp.id, at: .zero)
        #expect(bulk.count == 2 && bulk[tilted.id]?.outline == projection.outline)
        #expect(bulk[camera.id]?.outline == [])
    }

    @Test func nearPlaneClipsAnEdgeAndAOneCornerCut() throws {
        var comp = Composition(size: size)
        // The default camera is at z = −500 for a 360px composition.
        let crossing = card(in: comp, at: Vec3(180, 100, -500), tilt: 45)
        var oneCorner = crossing
        oneCorner.id = UUID()
        oneCorner.transform.xRotation = .number(20)
        oneCorner.transform.position = .vec3(180, 100, -485)
        let behind = card(in: comp, at: Vec3(180, 100, -550), tilt: 30)
        comp.layers = [crossing, behind, oneCorner]
        let eval = evaluator(comp)
        let plan = try #require(eval.plan(comp.id, RenderRequest(time: .zero)))
        let camera = try #require(plan.camera)
        let projection = try #require(eval.projection(of: crossing.id, in: comp.id, at: .zero))
        let planned = try #require(plan.layers.first { $0.layerID == crossing.id }).centerSample
        let transform = camera.viewProjection * planned.transform
        #expect(projection.matrix == transform)
        #expect(projection.outline.count == 4)
        #expect(projection.outline.allSatisfy { $0.x.isFinite && $0.y.isFinite })
        let topLeft = transform.simd * SIMD4<Double>(0, 0, 0, 1)
        let topRight = transform.simd * SIMD4<Double>(40, 0, 0, 1)
        let near = 1e-8
        #expect(topLeft.w > near && topRight.w < near)
        let clip = topLeft + (topRight - topLeft) * ((near - topLeft.w) / (topRight.w - topLeft.w))
        #expect(simd_distance(projection.outline[1], Vec2(clip.x, clip.y) / near) < 1e-4)
        let visible = transform.apply(Vec2(10, 20))
        let hidden = transform.apply(Vec2(30, 20))
        #expect(eval.layers(at: visible, in: comp.id, at: .zero).contains(crossing.id))
        #expect(!eval.layers(at: hidden, in: comp.id, at: .zero).contains(crossing.id))
        #expect(eval.projection(of: oneCorner.id, in: comp.id, at: .zero)?.outline.count == 5)
        #expect(eval.projection(of: behind.id, in: comp.id, at: .zero)?.outline == [])
        #expect(eval.compositionBounds(of: behind.id, in: comp.id, at: .zero) == .zero)
    }

    @Test func drawOrderIncludesSetSeparatorsAndTopFirstTies() {
        var comp = Composition(size: size)
        let center = Vec2(180, 100)
        let far = card(in: comp, at: Vec3(center.x, center.y, 200))
        let near = card(in: comp, at: Vec3(center.x, center.y, 0))
        let tie = card(in: comp, at: Vec3(center.x, center.y, 0))
        let separator = Layer.solid(color: .white, size: PixelSize(width: 10, height: 10), in: comp)
        var null = Layer.null(in: comp)
        null.transform.position = .vec2(center.x, center.y)
        comp.layers = [far, null, near, tie]
        var eval = evaluator(comp)
        #expect(eval.layers(at: center, in: comp.id, at: .zero) == [near.id, null.id, tie.id, far.id])
        #expect(eval.hitTest(center, in: comp.id, at: .zero) == near.id)

        comp.layers = [far, separator, near, tie]
        eval = evaluator(comp)
        #expect(eval.layers(at: center, in: comp.id, at: .zero) == [far.id, separator.id, near.id, tie.id])
        #expect(eval.hitTest(center, in: comp.id, at: .zero) == far.id)
        #expect(eval.layers(at: Vec2(-1, -1), in: comp.id, at: .zero).isEmpty)
        comp.layers[1].switches.isVisible = false
        eval = evaluator(comp)
        #expect(eval.layers(at: center, in: comp.id, at: .zero) == [near.id, tie.id, far.id])
        // This 2D layer still appears in the renderer's order as a hidden matte provider.
        comp.layers[0].matte = TrackMatte(layerID: separator.id)
        #expect(evaluator(comp).layers(at: center, in: comp.id, at: .zero) == [far.id, near.id, tie.id])
    }
}
