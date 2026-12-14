import Foundation
import PhasmaCore
import PhasmaEval
import Testing

@Suite struct PathTextPlanTests {
    @Test func animatedMaskMovesThePictureSelectionBoundsAndCaretsTogether() throws {
        var comp = Composition(size: PixelSize(width: 720, height: 480))
        let document = TextDocument(text: "Moving along the mask", style: TextStyle(fontSize: 24))
        let start = BezierPath(vertices: [PathVertex(x: 20, y: 80), PathVertex(x: 620, y: 80)], isClosed: false)
        let end = BezierPath(vertices: [PathVertex(x: 20, y: 240), PathVertex(x: 620, y: 240)], isClosed: false)
        var mask = Mask(path: start, mode: .none)
        mask.path = AnimatedProperty(.path(start), keyframes: [
            Keyframe(time: .zero, value: .path(start)),
            Keyframe(time: MediaTime(seconds: 1), value: .path(end))
        ])
        var title = Layer.text(document, position: .zero, in: comp)
        title.masks = [mask]
        var data = try #require(title.source.text)
        data.pathOptions = TextPathOptions(maskID: mask.id)
        title.source = .text(data)
        comp.layers = [title]
        var project = Project()
        project.compositions = [comp]
        let eval = Evaluator(project: project)
        var expected: Rect?
        var firstCaret: Vec2?
        var keys: Set<ContentKey> = []
        for time in [MediaTime.zero, MediaTime(seconds: 1), .zero] {
            let plan = try #require(eval.plan(comp.id, RenderRequest(time: time)))
            let sample = try #require(plan.layers.first).centerSample
            let projection = try #require(eval.projection(of: title.id, in: comp.id, at: time))
            let geometry = try #require(eval.pathTextEditingGeometry(of: title.id, in: comp.id, at: time))
            let caret = try #require(geometry.caret(at: 0)).top
            let offset = Vec2(0, time == .zero ? 0 : 160)
            if expected == nil { expected = sample.bounds; firstCaret = caret }
            let original = try #require(expected)
            #expect(abs(sample.bounds.y - original.y - offset.y) < 1e-8)
            #expect(abs(caret.y - (firstCaret?.y ?? 0) - offset.y) < 1e-8)
            #expect(projection.bounds == sample.bounds)
            #expect(eval.contentBounds(of: title.id, in: comp.id, at: time) == sample.bounds)
            #expect(sample.masks.isEmpty)
            keys.insert(sample.contentKey)
        }
        #expect(keys.count == 2)
    }

    @Test func shapingCountsOnlyWorkAndMovingOneTitleShapesNone() throws {
        // These counters are process-wide. This assertion is run with this test
        // selected on its own so other suites cannot contribute to the delta.
        guard ProcessInfo.processInfo.environment["PHASMA_B4_SHAPING_CHECK"] == "1" else { return }
        var comp = Composition()
        let identity = UUID()
        comp.layers = (0..<12).map {
            Layer.text(TextDocument(text: "Shaping \(identity) \($0)"), in: comp)
        }
        var project = Project()
        project.compositions = [comp]
        func plan(_ evaluator: Evaluator) throws -> FramePlan {
            let plan = try #require(evaluator.plan(comp.id, RenderRequest(time: .zero)))
            for layer in plan.layers {
                if case .vector(let vector) = layer.centerSample.content { _ = vector.drawList() }
            }
            return plan
        }
        let eval = Evaluator(project: project)
        let before = ActivityCounters.snapshot()
        let initial = try plan(eval)
        let warm = ActivityCounters.snapshot()
        #expect(warm.since(before)[.textShaping] == 12)
        #expect(try plan(eval).key == initial.key)
        #expect(ActivityCounters.snapshot().since(warm)[.textShaping] == 0)
        project.compositions[0].layers[0].transform.position = .vec2(300, 220)
        let moved = try plan(Evaluator(project: project))
        #expect(moved.key != initial.key)
        #expect(moved.layers.map { $0.centerSample.contentKey } == initial.layers.map { $0.centerSample.contentKey })
        #expect(ActivityCounters.snapshot().since(warm)[.textShaping] == 0)
    }
}
