// OWNER: lead (contract). These pin what the Eval contract means. Don't edit; if one is wrong, say so in
// your report.
import Foundation
import Testing
import PhasmaCore
import PhasmaVector
@testable import PhasmaEval

private func seconds(_ value: Double) -> MediaTime { MediaTime(seconds: value) }
private func close(_ a: Double, _ b: Double, _ tolerance: Double = 1e-6) -> Bool { abs(a - b) <= tolerance }

@Suite struct PlanContract {
    private func project(_ build: (inout Composition) -> Void) -> (Project, UUID) {
        var project = Project()
        var composition = Composition(name: "Main", size: PixelSize(width: 400, height: 200), duration: seconds(4))
        build(&composition)
        project.compositions = [composition]
        return (project, composition.id)
    }

    private func plan(_ project: Project, _ id: UUID, at time: Double = 0, intent: RenderIntent = .preview, scale: Double = 1) -> FramePlan {
        Evaluator(project: project).plan(id, RenderRequest(time: seconds(time), scale: scale, intent: intent))!
    }

    @Test func layersAreBottomFirstAndOnlyTheOnesThatDraw() {
        var top = Layer.solid(name: "Top", color: .white, in: Composition())
        var hidden = Layer.solid(name: "Hidden", color: .white, in: Composition())
        hidden.switches.isVisible = false
        var late = Layer.solid(name: "Late", color: .white, in: Composition())
        late.inPoint = seconds(2)
        late.outPoint = seconds(3)
        let bottom = Layer.solid(name: "Bottom", color: .black, in: Composition())
        top.transform.opacity = .number(50)
        let (project, id) = project { $0.layers = [top, hidden, late, Layer.null(in: $0), bottom] }
        let now = plan(project, id)
        #expect(now.layers.map(\.name) == ["Bottom", "Top"])
        #expect(now.layers.allSatisfy { $0.drawsInStack && $0.samples.count == 1 })
        #expect(close(now.layers[1].centerSample.opacity, 0.5))
        #expect(now.shutter == [.zero] && now.size == PixelSize(width: 400, height: 200))
        #expect(plan(project, id, at: 2).layers.map(\.name) == ["Bottom", "Late", "Top"])
        #expect(Evaluator(project: project).plan(UUID(), RenderRequest(time: .zero)) == nil)
    }

    @Test func soloAndGuideLayers() {
        var solo = Layer.solid(name: "Solo", color: .white, in: Composition())
        solo.switches.isSolo = true
        var guide = Layer.solid(name: "Guide", color: .white, in: Composition())
        guide.switches.isGuide = true
        let plain = Layer.solid(name: "Plain", color: .white, in: Composition())
        let (soloProject, soloID) = project { $0.layers = [solo, plain] }
        #expect(plan(soloProject, soloID).layers.map(\.name) == ["Solo"])
        let (guideProject, guideID) = project { $0.layers = [guide, plain] }
        #expect(plan(guideProject, guideID, intent: .preview).layers.map(\.name) == ["Plain", "Guide"])
        #expect(plan(guideProject, guideID, intent: .final).layers.map(\.name) == ["Plain"])
    }

    @Test func aHiddenMatteProviderIsPlannedButDoesNotDraw() {
        var matte = Layer.solid(name: "Matte", color: .white, in: Composition())
        matte.switches.isVisible = false
        var fill = Layer.solid(name: "Fill", color: .white, in: Composition())
        fill.matte = TrackMatte(layerID: matte.id, channel: .luma, isInverted: true)
        // The provider sits *below* its consumer here: any position is allowed.
        let (project, id) = project { $0.layers = [fill, matte] }
        let result = plan(project, id)
        #expect(result.layers.map(\.name) == ["Matte", "Fill"])
        #expect(!result.layers[0].drawsInStack && result.layers[1].drawsInStack)
        #expect(result.layers[1].matte == PlannedMatte(providerIndex: 0, channel: .luma, isInverted: true))
    }

    @Test func transformsCarryTheParentChainAndKeyframes() {
        var parent = Layer.null(in: Composition())
        parent.transform.position = AnimatedProperty(.vec2(Vec2(0, 0)), keyframes: [
            Keyframe(time: .zero, value: .vec2(Vec2(0, 0))), Keyframe(time: seconds(2), value: .vec2(Vec2(200, 0))),
        ], isSpatial: true)
        var child = Layer.solid(name: "Child", color: .white, size: PixelSize(width: 10, height: 10), in: Composition())
        child.transform.anchorPoint = .vec2(0, 0, spatial: true)
        child.transform.position = .vec2(5, 5, spatial: true)
        child.parentID = parent.id
        let (project, id) = project { $0.layers = [child, parent] }
        let sample = plan(project, id, at: 1).layers[0].centerSample
        let origin = sample.transform.apply(Vec2(0, 0))
        #expect(close(origin.x, 105, 1e-3) && close(origin.y, 5))
        #expect(sample.bounds == Rect(x: 0, y: 0, width: 10, height: 10))
        let evaluator = Evaluator(project: project)
        #expect(close(evaluator.worldMatrix(of: child.id, in: id, at: seconds(2)).apply(Vec2(0, 0)).x, 205, 1e-3))
        #expect(evaluator.contentBounds(of: child.id, in: id, at: .zero) == Rect(x: 0, y: 0, width: 10, height: 10))
    }

    @Test func masksAndEffectsAreSampledInOrder() {
        EffectCatalog.register([EffectDescriptor(id: "test.amount", name: "Amount", category: "Test", parameters: [
            .number("amount", "Amount", default: 3, min: 0, max: 100), .color("tint", "Tint", default: .white),
        ])])
        var layer = Layer.solid(name: "Layer", color: .white, in: Composition())
        var mask = Mask(path: .rectangle(Rect(x: 0, y: 0, width: 10, height: 10)), mode: .subtract, isInverted: true)
        mask.opacity = .number(50)
        mask.feather = .vec2(4, 2)
        layer.masks = [mask, Mask(name: "Off", path: .rectangle(.zero), mode: .none)]
        var effect = EffectCatalog.descriptor(for: "test.amount")!.makeInstance()
        effect.params["amount"] = AnimatedProperty(.number(0), keyframes: [Keyframe(time: .zero, value: .number(0)), Keyframe(time: seconds(2), value: .number(10))])
        var disabled = EffectCatalog.descriptor(for: "test.amount")!.makeInstance()
        disabled.isEnabled = false
        layer.effects = [effect, disabled, EffectInstance(typeID: "from.the.future")]
        let (project, id) = project { $0.layers = [layer] }
        let result = plan(project, id, at: 1)
        let sample = result.layers[0].centerSample
        #expect(sample.masks == [PlannedMask(path: .rectangle(Rect(x: 0, y: 0, width: 10, height: 10)), mode: .subtract, isInverted: true,
                                             feather: Vec2(4, 2), opacity: 0.5, expansion: 0)])
        #expect(sample.effects.count == 1)
        #expect(close(sample.effects[0].params["amount"]!.number!, 5) && sample.effects[0].params["tint"] == .color(.white))
        #expect(result.diagnostics.contains { $0.kind == .unknownEffect })
    }

    @Test func shapesAndTextArriveAsVectorContent() {
        var ellipse = ShapeItem(type: .ellipse)
        ellipse.properties["size"] = .vec2(100, 60)
        let shape = Layer.shape(.simple(ellipse, fill: RGBAColor(red: 1, green: 0, blue: 0)), in: Composition())
        let text = Layer.text(TextDocument(text: "Hi", style: TextStyle(fontName: "Helvetica", fontSize: 60)), in: Composition())
        let (project, id) = project { $0.layers = [text, shape] }
        let result = plan(project, id)
        guard case .vector(let shapeContent) = result.layers[0].centerSample.content,
              case .vector(let textContent) = result.layers[1].centerSample.content else {
            Issue.record("Shape and text layers plan as vector content.")
            return
        }
        #expect(shapeContent.drawList().flattenedFills.count == 1)
        #expect(close(shapeContent.bounds.width, 100, 1e-3) && shapeContent.bounds == result.layers[0].centerSample.bounds)
        #expect(textContent.drawList().flattenedFills.count == 2 && shapeContent.key != textContent.key)
    }

    @Test func nestedCompositionsPlanAtTheirMappedTime() {
        var project = Project()
        var inner = Composition(name: "Inner", size: PixelSize(width: 100, height: 100), duration: seconds(2))
        var moving = Layer.solid(name: "Moving", color: .white, size: PixelSize(width: 10, height: 10), in: inner)
        moving.transform.anchorPoint = .vec2(0, 0, spatial: true)
        moving.transform.position = AnimatedProperty(.vec2(.zero), keyframes: [
            Keyframe(time: .zero, value: .vec2(Vec2(0, 0))), Keyframe(time: seconds(2), value: .vec2(Vec2(80, 0))),
        ], isSpatial: true)
        inner.layers = [moving]
        var outer = Composition(name: "Outer", size: PixelSize(width: 400, height: 200), duration: seconds(6))
        var nested = Layer.precomp(inner, at: seconds(1), in: outer)
        nested.stretch = 200 // half speed: lasts four seconds
        nested.outPoint = seconds(5)
        outer.layers = [nested]
        project.compositions = [outer, inner]
        let evaluator = Evaluator(project: project)
        let result = evaluator.plan(outer.id, RenderRequest(time: seconds(3)))!
        guard case .composition(let child) = result.layers[0].centerSample.content else {
            Issue.record("A nested composition plans as a nested plan.")
            return
        }
        #expect(child.time == seconds(1)) // (3 − 1) × 100 / 200
        #expect(close(child.layers[0].centerSample.transform.apply(Vec2(0, 0)).x, 40, 1e-3))
        #expect(child.size == PixelSize(width: 100, height: 100))
        // Before the nested composition's own time starts there is nothing to show.
        #expect(evaluator.plan(outer.id, RenderRequest(time: seconds(0.5)))!.layers.isEmpty)
    }

    @Test func keysChangeExactlyWhenThePictureDoes() {
        var still = Layer.solid(name: "Still", color: .white, in: Composition())
        still.effects = []
        var mover = Layer.solid(name: "Mover", color: .black, size: PixelSize(width: 20, height: 20), in: Composition())
        mover.inPoint = seconds(2)
        mover.startTime = seconds(2)
        mover.transform.position = AnimatedProperty(.vec2(.zero), keyframes: [
            Keyframe(time: .zero, value: .vec2(Vec2(0, 0))), Keyframe(time: seconds(1), value: .vec2(Vec2(100, 0))),
        ], isSpatial: true)
        let (project, id) = project { $0.layers = [mover, still] }
        // Nothing changes over the first two seconds: one key.
        #expect(plan(project, id, at: 0).key == plan(project, id, at: 1.5).key)
        #expect(plan(project, id, at: 0).key != .empty)
        // The mover appears and moves: frames differ; then it stops: frames agree again.
        #expect(plan(project, id, at: 2).key != plan(project, id, at: 1.5).key)
        #expect(plan(project, id, at: 2.25).key != plan(project, id, at: 2.5).key)
        #expect(plan(project, id, at: 3.2).key == plan(project, id, at: 3.7).key)
        // A layer that only moves keeps its content key; its placed key changes.
        let early = plan(project, id, at: 2.25).layers[1].centerSample, late = plan(project, id, at: 2.5).layers[1].centerSample
        #expect(early.contentKey == late.contentKey && early.placedKey != late.placedKey)
        // The same project evaluated again gives the same keys; scale is part of the frame key.
        #expect(plan(project, id, at: 2.5).key == plan(project, id, at: 2.5).key)
        #expect(plan(project, id, at: 2.5, scale: 0.5).key != plan(project, id, at: 2.5).key)
        // An edit elsewhere in time leaves earlier frames' keys alone.
        var edited = project
        edited.compositions[0].layers[0].transform.position.keyframes[1].value = .vec2(Vec2(150, 0))
        #expect(plan(edited, id, at: 1).key == plan(project, id, at: 1).key)
        #expect(plan(edited, id, at: 2.5).key != plan(project, id, at: 2.5).key)
    }

    @Test func expressionsApplyAndTheirErrorsFallBackToTheKeyframedValue() {
        var layer = Layer.solid(name: "Layer", color: .white, in: Composition())
        layer.transform.rotation = AnimatedProperty(.number(10), expression: ExpressionSource("value + time * 2"))
        layer.transform.opacity = AnimatedProperty(.number(80), expression: ExpressionSource("this is not an expression ("))
        let (project, id) = project { $0.layers = [layer] }
        let evaluator = Evaluator(project: project)
        let rotation = PropertyAddress(compositionID: id, layerID: layer.id, path: .rotation)
        let opacity = PropertyAddress(compositionID: id, layerID: layer.id, path: .opacity)
        #expect(evaluator.value(of: rotation, at: seconds(3)) == .number(16))
        #expect(evaluator.expressionError(for: rotation, at: seconds(3)) == nil)
        #expect(evaluator.value(of: opacity, at: seconds(3)) == .number(80))
        #expect(evaluator.expressionError(for: opacity, at: seconds(3)) != nil)
        let result = plan(project, id, at: 3)
        #expect(close(result.layers[0].centerSample.opacity, 0.8))
        #expect(result.diagnostics.contains { $0.kind == .expressionError })
        #expect(evaluator.value(of: PropertyAddress(compositionID: id, layerID: UUID(), path: .opacity), at: .zero) == nil)
    }
}

@Suite struct RoundThreeEvalContract {
    @Test func aLayersProjectionRoundTripsPointsAndNamesWhatIsUnderAClick() throws {
        var composition = Composition(size: PixelSize(width: 400, height: 300))
        var card = Layer.solid(name: "Card", color: .white, size: PixelSize(width: 100, height: 60), in: composition)
        card.transform.position = .vec2(200, 150, spatial: true)
        card.transform.rotation = .number(90)
        composition.layers = [card]
        var project = Project()
        project.compositions = [composition]
        let evaluator = Evaluator(project: project)
        let projection = try #require(evaluator.projection(of: card.id, in: composition.id, at: .zero))
        #expect(!projection.is3D && projection.bounds == Rect(x: 0, y: 0, width: 100, height: 60) && projection.outline.count == 4)
        // The anchor (the centre) sits at the position; rotated a quarter turn clockwise, the layer's
        // top-left corner is drawn at the top-right of its box.
        let center = try #require(projection.compositionPoint(Vec2(50, 30)))
        #expect(abs(center.x - 200) < 1e-9 && abs(center.y - 150) < 1e-9)
        let corner = try #require(projection.compositionPoint(.zero))
        #expect(abs(corner.x - 230) < 1e-9 && abs(corner.y - 100) < 1e-9)
        let back = try #require(projection.layerPoint(corner))
        #expect(abs(back.x) < 1e-9 && abs(back.y) < 1e-9)
        #expect(projection.contains(Vec2(200, 150)) && !projection.contains(Vec2(260, 150)))
        #expect(evaluator.layers(at: Vec2(200, 150), in: composition.id, at: .zero) == [card.id])
        #expect(evaluator.layers(at: Vec2(10, 10), in: composition.id, at: .zero).isEmpty)
        #expect(evaluator.projection(of: UUID(), in: composition.id, at: .zero) == nil)
    }

    @Test func anExpressionControlIsNeverPartOfAFrame() throws {
        ExpressionControls.registerDescriptors()
        var composition = Composition(size: PixelSize(width: 100, height: 100))
        var solid = Layer.solid(color: .white, in: composition)
        var plain = composition
        plain.layers = [solid]
        solid.effects = [ExpressionControls.slider.makeInstance()]
        composition.layers = [solid]
        var project = Project()
        project.compositions = [composition, plain]
        let evaluator = Evaluator(project: project)
        let withControl = try #require(evaluator.plan(composition.id, RenderRequest(time: .zero)))
        let without = try #require(evaluator.plan(plain.id, RenderRequest(time: .zero)))
        #expect(withControl.layers[0].centerSample.effects.isEmpty && withControl.diagnostics.isEmpty)
        #expect(withControl.layers[0].centerSample.contentKey == without.layers[0].centerSample.contentKey)
    }
}
