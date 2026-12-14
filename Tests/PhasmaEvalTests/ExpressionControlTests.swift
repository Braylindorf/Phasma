import Foundation
import PhasmaCore
import Testing
@testable import PhasmaEval

@Suite struct ExpressionControlTests {
    private static let sliderRead = #"thisComp.layer("Controller").effect("Slider Control")("Slider")"#
    private struct Rig {
        var project = Project()
        var comp: Composition
        var controller: Layer
        var follower: Layer

        init() {
            ExpressionControls.registerDescriptors()
            comp = Composition()
            controller = Layer.null(name: "Controller", in: comp)
            controller.switches.isVisible = false
            controller.inPoint = MediaTime(seconds: 3)
            controller.startTime = MediaTime(seconds: 1)
            controller.effects = ExpressionControls.descriptors.map { $0.makeInstance() }
            follower = Layer.solid(name: "Follower", color: .white, size: PixelSize(width: 30, height: 20), in: comp)
        }

        func evaluator() -> Evaluator {
            var project = project
            var comp = comp
            comp.layers += [follower, controller]
            project.compositions = [comp]
            return Evaluator(project: project)
        }

        func value(_ script: String, base: PropertyValue, at time: Double = 2) -> PropertyValue? {
            var rig = self
            rig.follower.transform.position = AnimatedProperty(base, expression: ExpressionSource(script))
            let address = PropertyAddress(compositionID: comp.id, layerID: follower.id, path: .position)
            return rig.evaluator().value(of: address, at: MediaTime(seconds: time))
        }
    }

    @Test func allFiveControlsHaveExpressionUnitsAndLookups() {
        var rig = Rig()
        rig.controller.effects[0].params["slider"] = .number(27)
        rig.controller.effects[1].params["angle"] = .number(123)
        rig.controller.effects[2].params["checkbox"] = AnimatedProperty(.bool(false), expression: ExpressionSource("1 - value"))
        rig.controller.effects[3].params["point"] = .vec2(32, 17)
        let color = RGBAColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 0.875)
        rig.controller.effects[4].params["color"] = AnimatedProperty(.color(color))

        #expect(rig.value(Self.sliderRead, base: .number(-1)) == .number(27))
        #expect(rig.value(#"thisComp.layer(2).effect(1)(1)"#, base: .number(-1)) == .number(27))
        #expect(rig.value(#"thisComp.layer("Controller").effect("ADBE Angle Control")("ADBE Angle Control-0001")"#,
                          base: .number(-1)) == .number(123))
        #expect(rig.value(#"thisComp.layer("Controller").effect("control.checkbox")("Checkbox") === 1 ? 90 : -1"#,
                          base: .number(-1)) == .number(90))
        #expect(rig.value(#"thisComp.layer("Controller").effect("Point Control")("Point")"#,
                          base: .vec2(.zero)) == .vec2(Vec2(32, 17)))
        #expect(rig.value(#"thisComp.layer("Controller").effect("Color Control")("Color")"#,
                          base: .color(.clear)) == .color(color))

        rig.controller.effects[2].params["checkbox"] = AnimatedProperty(.bool(false))
        #expect(rig.value(#"thisComp.layer("Controller").effect(3)(1)"#, base: .number(-1)) == .number(0))
        rig.follower.effects = [ExpressionControls.slider.makeInstance()]
        rig.follower.effects[0].params["slider"] = .number(81)
        #expect(rig.value("effect(1)(1)", base: .number(-1)) == .number(81))
    }

    @Test func shiftedHiddenControllerSamplesAtCompositionTimeAndCyclesReport() throws {
        var rig = Rig()
        rig.follower.startTime = MediaTime(seconds: 0.25)
        rig.controller.effects[0].params["slider"] = AnimatedProperty(.number(10), keyframes: [
            Keyframe(time: .zero, value: .number(10)),
            Keyframe(time: MediaTime(seconds: 2), value: .number(50))
        ], expression: ExpressionSource("value + 2 * time"))
        #expect(rig.value(Self.sliderRead, base: .number(-1), at: 2) == .number(34))
        #expect(rig.value(Self.sliderRead + ".valueAtTime(time + 0.5)", base: .number(-1), at: 2) == .number(45))

        rig.follower.transform.rotation = AnimatedProperty(.number(7), expression: ExpressionSource(Self.sliderRead))
        rig.controller.effects[0].params["slider"]?.expression =
            ExpressionSource(#"thisComp.layer("Follower").transform.rotation + 1"#)
        let evaluator = rig.evaluator()
        let time = MediaTime(seconds: 2)
        let address = PropertyAddress(compositionID: rig.comp.id, layerID: rig.follower.id, path: .rotation)
        #expect(evaluator.value(of: address, at: time) == .number(7))
        #expect(evaluator.expressionError(for: address, at: time)?.message.contains("already being evaluated") == true)
        let plan = try #require(evaluator.plan(rig.comp.id, RenderRequest(time: time)))
        #expect(plan.diagnostics.contains { $0.kind == .expressionError && $0.layerID == rig.follower.id })
    }

    @Test func unreferencedControlsDoNotChangeKeysAndPositionReadersOnlyChangePlacement() throws {
        var rig = Rig()
        rig.follower.effects = [ExpressionControls.angle.makeInstance()]
        let sibling = Layer.solid(color: .black, size: PixelSize(width: 10, height: 10), in: rig.comp)
        rig.comp.layers = [sibling]
        let time = MediaTime(seconds: 2)
        func plan(_ rig: Rig) throws -> FramePlan {
            try #require(rig.evaluator().plan(rig.comp.id, RenderRequest(time: time)))
        }
        let initial = try plan(rig)
        let project = rig.evaluator().project
        rig.controller.effects[0].params["slider"] = .number(43)
        rig.follower.effects[0].params["angle"] = .number(200)
        let unused = try plan(rig)
        #expect(unused.key == initial.key)
        #expect(unused.layers.allSatisfy { $0.centerSample.effects.isEmpty })
        let changes = ChangeSet(from: project, to: rig.evaluator().project)
        #expect(changes.compositions[rig.comp.id]?.layerIDs.contains(rig.controller.id) == true)

        rig.follower.transform.position.expression = ExpressionSource("[\(Self.sliderRead), 20]")
        let driven = try plan(rig)
        rig.controller.effects[0].params["slider"] = .number(52)
        let moved = try plan(rig)
        #expect(moved.key != driven.key)
        #expect(moved.layers[0].centerSample.contentKey == driven.layers[0].centerSample.contentKey)
        #expect(moved.layers[0].centerSample.placedKey != driven.layers[0].centerSample.placedKey)
        #expect(moved.layers[0].centerSample.transform.apply(Vec2(15, 10)) == Vec2(52, 20))
        #expect(moved.layers[1].centerSample.placedKey == driven.layers[1].centerSample.placedKey)
    }

    @Test func literalControlResultsAreReusedAcrossUnrelatedEditsAndReboundOnRename() throws {
        var rig = Rig()
        // Distinct source keeps this assertion independent of process-wide cache entries from other tests.
        let offset = 19_876.0
        rig.follower.transform.position.expression = ExpressionSource("[\(Self.sliderRead) + \(offset), 20]")
        rig.controller.effects[0].params["slider"] = .number(43)
        let time = MediaTime(seconds: 2)
        func sample(_ rig: Rig) throws -> (FramePlan, Int) {
            let eval = Evaluation(rig.evaluator())
            let comp = try #require(eval.index.compositions[rig.comp.id])
            let plan = eval.frame(comp, RenderRequest(time: time))
            return (plan, eval.interpretedExpressions)
        }
        let (initial, firstRuns) = try sample(rig)
        #expect(firstRuns == 1)
        rig.controller.comment = "A note about the rig"
        let (reused, nextRuns) = try sample(rig)
        #expect(reused.key == initial.key && nextRuns == 0)
        rig.controller.effects[0].params["slider"] = .number(52)
        let (changed, changedRuns) = try sample(rig)
        #expect(changed.key != initial.key && changedRuns == 1)
        rig.controller.name = "Renamed"
        let (unbound, unboundRuns) = try sample(rig)
        #expect(unboundRuns == 1 && unbound.diagnostics.contains { $0.kind == .expressionError })
    }

    @Test func editedControlRefreshesVectorAndParentMatrixAcrossPlans() throws {
        var rig = Rig()
        var ellipse = ShapeItem(type: .ellipse)
        ellipse.properties["size"] = AnimatedProperty(.vec2(Vec2(15, 20)),
            expression: ExpressionSource("[\(Self.sliderRead), 20]"))
        rig.follower = Layer.shape(.simple(ellipse, fill: .white), in: rig.comp)
        var parent = Layer.null(name: "Position Rig", in: rig.comp)
        parent.transform.anchorPoint = .vec2(0, 0)
        parent.transform.position.expression = ExpressionSource("[\(Self.sliderRead), 60]")
        rig.follower.parentID = parent.id
        rig.comp.layers = [parent]
        func sample(_ width: Double) throws -> LayerSample {
            var edited = rig
            edited.controller.effects[0].params["slider"] = .number(width)
            let eval = edited.evaluator()
            let plan = try #require(eval.plan(edited.comp.id, RenderRequest(time: .zero)))
            return try #require(plan.layers.first).centerSample
        }
        let initial = try sample(30)
        let edited = try sample(50)
        #expect(initial.bounds.width == 30 && edited.bounds.width == 50)
        #expect(edited.transform.apply(Vec2.zero) - initial.transform.apply(Vec2.zero) == Vec2(20, 0))
        #expect(edited.contentKey != initial.contentKey && edited.placedKey != initial.placedKey)
        #expect(try sample(30).placedKey == initial.placedKey)
    }
}
