// OWNER: lead (contract). Pins what Round 5B's text effects, easing curves and contour input mean.
// Don't edit; if one is wrong, say so in your report.
import Foundation
import Testing
@testable import PhasmaCore
@testable import PhasmaEval

@Suite struct TextEffectContract {
    private let rate = FrameRate.fps30
    private func seconds(_ value: Double) -> MediaTime { MediaTime(seconds: value) }

    private func project(_ change: (inout Layer) -> Void = { _ in }) -> (Project, UUID) {
        TextEffects.registerDescriptors()
        var comp = Composition(name: "C", size: .hd1080, frameRate: rate, duration: seconds(4))
        var layer = Layer.text(TextDocument(text: "Two words\nand a line", style: TextStyle(fontSize: 80)), in: comp)
        change(&layer)
        comp.layers = [layer]
        var project = Project(name: "P")
        project.compositions = [comp]
        return (project, comp.id)
    }

    private func list(_ project: Project, _ comp: UUID, frame: Int) throws -> DrawList {
        let plan = try #require(Evaluator(project: project).plan(comp, RenderRequest(time: rate.time(ofFrame: frame), allowsMotionBlur: false)))
        guard case .vector(let content) = try #require(plan.layers.first?.samples.first).content else {
            Issue.record("the text layer has no vector content")
            return .empty
        }
        return content.drawList()
    }

    private func rise() throws -> EffectInstance {
        TextEffects.registerDescriptors()
        return try #require(EffectCatalog.descriptor(for: "text.entrance.baselineRise")).makeInstance()
    }

    @Test func aTextEffectIsListedLikeAnyEffectAndNeverPlannedForTheRenderer() throws {
        let effect = try rise()
        let descriptor = try #require(EffectCatalog.descriptor(for: effect.typeID))
        #expect(descriptor.kind == .text && descriptor.category == TextEffects.category && descriptor.group != nil)
        let (project, comp) = project { $0.effects = [effect] }
        #expect(project.validate().isEmpty)
        let plan = try #require(Evaluator(project: project).plan(comp, RenderRequest(time: rate.time(ofFrame: 3))))
        #expect(try #require(plan.layers.first?.samples.first).effects.isEmpty)
    }

    @Test func itAnimatesTheTextAndRestsOnThePlainText() throws {
        let effect = try rise()
        let (plain, plainComp) = project()
        let (animated, comp) = project { $0.effects = [effect] }
        let rest = try list(plain, plainComp, frame: 60)
        #expect(try list(animated, comp, frame: 60) == rest, "after the entrance the picture is the plain text")
        #expect(try list(animated, comp, frame: 4) != rest, "during the entrance it is not")
        // Held frames at rest share a key; frames during the entrance do not.
        let evaluator = Evaluator(project: animated)
        func key(_ frame: Int) throws -> ContentKey {
            try #require(evaluator.plan(comp, RenderRequest(time: rate.time(ofFrame: frame)))?.layers.first?.samples.first).contentKey
        }
        #expect(try key(60) == key(61))
        #expect(try key(3) != key(4))
        // Switched off, or with the layer's effects switch off, it does nothing.
        var off = effect
        off.isEnabled = false
        let (disabled, disabledComp) = project { $0.effects = [off] }
        #expect(try list(disabled, disabledComp, frame: 4) == list(plain, plainComp, frame: 4))
        let (unswitched, unswitchedComp) = project { $0.effects = [effect]; $0.switches.effectsEnabled = false }
        #expect(try list(unswitched, unswitchedComp, frame: 4) == list(plain, plainComp, frame: 4))
    }

    @Test func itsParametersAreRealPropertiesThatChangeThePicture() throws {
        var effect = try rise()
        let (base, baseComp) = project { $0.effects = [effect] }
        let path = PropertyPath(["effects"]).appending(effect.id).appending("distanceEm")
        #expect(base.compositions[0].layers[0].property(at: path)?.base == .number(1.25))
        effect.params["distanceEm"] = .number(3)
        let (far, farComp) = project { $0.effects = [effect] }
        #expect(try list(base, baseComp, frame: 4) != list(far, farComp, frame: 4))
        // A longer duration is still moving when the default has settled.
        effect.params["duration"] = .number(3)
        let (slow, slowComp) = project { $0.effects = [effect] }
        let (plain, plainComp) = project()
        #expect(try list(base, baseComp, frame: 45) == list(plain, plainComp, frame: 45))
        #expect(try list(slow, slowComp, frame: 45) != list(plain, plainComp, frame: 45))
    }

    @Test func convertingToAnimatorsKeepsThePicture() throws {
        let effect = try rise()
        let (animated, comp) = project { $0.effects = [effect] }
        var converted = animated
        let layerID = converted.compositions[0].layers[0].id
        try converted.compositions[0].convertTextEffectToAnimators(effect: effect.id, layer: layerID)
        #expect(converted.compositions[0].layers[0].effects.isEmpty)
        #expect(converted.compositions[0].layers[0].source.text?.animators.count == 1)
        for frame in [0, 4, 9, 60] { #expect(try list(converted, comp, frame: frame) == list(animated, comp, frame: frame), "frame \(frame)") }
        // A keyframed parameter can't be converted, and the refusal says which.
        var keyed = effect
        keyed.params["distanceEm"] = AnimatedProperty(.number(1), keyframes: [Keyframe(time: .zero, value: .number(1)), Keyframe(time: seconds(1), value: .number(2))])
        var (refused, _) = project { $0.effects = [keyed] }
        let refusedLayer = refused.compositions[0].layers[0].id
        #expect(throws: PhasmaError.self) { try refused.compositions[0].convertTextEffectToAnimators(effect: keyed.id, layer: refusedLayer) }
        #expect(refused.compositions[0].layers[0].effects.count == 1)
    }

    @Test func everyDefinitionIsWellFormed() {
        #expect(!TextEffects.all.isEmpty)
        #expect(Set(TextEffects.all.map(\.descriptor.id)).count == TextEffects.all.count)
        for definition in TextEffects.all {
            let d = definition.descriptor
            #expect(d.kind == .text && d.category == TextEffects.category, "\(d.id)")
            #expect(d.id.hasPrefix("text.") && !(d.group ?? "").isEmpty && !d.summary.isEmpty, "\(d.id)")
            var values: [String: PropertyValue] = [:]
            for spec in d.parameters { values[spec.id] = spec.defaultValue }
            let animators = definition.animators(values)
            #expect(!animators.isEmpty, "\(d.id)")
            for animator in animators {
                #expect(animator.properties.keys.allSatisfy { id in TextAnimator.specs.contains { $0.id == id } }, "\(d.id)")
                #expect(animator.properties.values.allSatisfy { $0.keyframes.isEmpty && $0.expression == nil }, "\(d.id): built animators are constants")
                for selector in animator.selectors {
                    #expect(selector.isSupported, "\(d.id)")
                    #expect(selector.properties.values.allSatisfy { $0.keyframes.isEmpty && $0.expression == nil }, "\(d.id)")
                }
            }
            // Pure: the same values give the same animators, ids aside.
            func stripped(_ list: [TextAnimator]) -> [TextAnimator] {
                list.map { a in var a = a; a.id = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
                    a.selectors = a.selectors.map { s in var s = s; s.id = a.id; return s }; return a }
            }
            #expect(stripped(definition.animators(values)) == stripped(animators), "\(d.id)")
        }
    }
}

@Suite struct EasingContract {
    private func r(_ id: String, _ u: Double, overshoot: Double = 0.07, b1: Vec2 = Vec2(0.22, 1), b2: Vec2 = Vec2(0.36, 1)) -> Double {
        TextSequenceMath.response(id, phase: u, overshoot: overshoot, bezier1: b1, bezier2: b2)
    }

    @Test func everyCurveStartsAtZeroAndEndsAtOne() {
        for id in TextSequenceResponse.all {
            #expect(r(id, 0) == 0, "\(id)")
            #expect(r(id, 1) == 1, "\(id)")
            #expect(r(id, -1) == 0 && r(id, 2) == 1, "\(id)")
        }
    }

    @Test func theFormulas() {
        #expect(abs(r(TextSequenceResponse.outCubic, 0.5) - 0.875) < 1e-12)
        #expect(abs(r(TextSequenceResponse.inCubic, 0.5) - 0.125) < 1e-12)
        #expect(abs(r(TextSequenceResponse.outQuart, 0.5) - 0.9375) < 1e-12)
        #expect(abs(r(TextSequenceResponse.inOutCubic, 0.25) - 0.0625) < 1e-12)
        #expect(abs(r(TextSequenceResponse.inOutQuart, 0.75) - (1 - 0.0625 / 2)) < 1e-12)
        #expect(abs(r(TextSequenceResponse.inExpo, 0.5) - 31.0 / 1023) < 1e-12)
        #expect(abs(r(TextSequenceResponse.outExpo, 0.5) - (1 - 31.0 / 1023)) < 1e-12)
        // An arrival is most of the way there early: the reviewable rule for entrances.
        for id in [TextSequenceResponse.outCubic, TextSequenceResponse.outQuart, TextSequenceResponse.outExpo] {
            #expect(r(id, 0.55) >= 0.8, "\(id)")
        }
        // A linear custom curve is the identity; CSS ease (0.25, 0.1, 0.25, 1) at its known point.
        #expect(abs(r(TextSequenceResponse.customBezier, 0.3, b1: Vec2(1.0 / 3, 1.0 / 3), b2: Vec2(2.0 / 3, 2.0 / 3)) - 0.3) < 1e-9)
        #expect(abs(r(TextSequenceResponse.customBezier, 0.5, b1: Vec2(0.25, 0.1), b2: Vec2(0.25, 1)) - 0.8024) < 1e-3)
    }

    @Test func outBackPeaksByExactlyItsOvershootAndCrossesRestOnce() {
        for overshoot in [0.04, 0.07, 0.1, 0.2] {
            let samples = stride(from: 0.0, through: 1.0, by: 0.001).map { r(TextSequenceResponse.outBack, $0, overshoot: overshoot) }
            #expect(abs((samples.max() ?? 0) - (1 + overshoot)) < 1e-4, "overshoot \(overshoot)")
            let crossings = zip(samples, samples.dropFirst()).filter { $0 < 1 && $1 >= 1 }.count
            #expect(crossings == 1)
        }
        // No overshoot is a plain cubic ease-out.
        #expect(abs(r(TextSequenceResponse.outBack, 0.5, overshoot: 0) - 0.875) < 1e-9)
    }
}

@Suite struct ContourInputContract {
    @Test func aMaskOrLineSourceReachesTheEffectAsAPath() throws {
        let input = EffectContourInput(sourceParameterID: "coreSource", lineStartParameterID: "startPoint", lineEndParameterID: "endPoint")
        EffectCatalog.register([EffectDescriptor(id: "test.contours", name: "Contour Probe", category: "Utility", parameters: [
            .choice("coreSource", "Core Source", ["Text & Shape Paths", "Masks", "Line"]),
            .vec2("startPoint", "Start", default: Vec2(10, 20), unit: .pixels),
            .vec2("endPoint", "End", default: Vec2(200, 20), unit: .pixels),
        ], contourInput: input)])
        func planned(source: Int, masked: Bool) throws -> PlannedEffect {
            var comp = Composition(name: "C", size: .hd1080, duration: MediaTime(seconds: 2))
            var layer = Layer.solid(name: "S", color: .white, size: .hd1080, in: comp)
            var effect = try #require(EffectCatalog.descriptor(for: "test.contours")).makeInstance()
            effect.params["coreSource"] = AnimatedProperty(.choice(source))
            layer.effects = [effect]
            if masked { layer.masks = [Mask(name: "M", path: .rectangle(Rect(x: 100, y: 100, width: 300, height: 200)), mode: .none)] }
            comp.layers = [layer]
            var project = Project(name: "P")
            project.compositions = [comp]
            let plan = try #require(Evaluator(project: project).plan(comp.id, RenderRequest(time: .zero)))
            return try #require(plan.layers.first?.samples.first?.effects.first)
        }
        let line = try #require(try planned(source: 2, masked: false).params["contours"]?.path)
        #expect(line.contours.count == 1 && line.contours[0].vertices.map(\.point) == [Vec2(10, 20), Vec2(200, 20)] && !line.contours[0].isClosed)
        let mask = try #require(try planned(source: 1, masked: true).params["contours"]?.path)
        #expect(mask.bounds == Rect(x: 100, y: 100, width: 300, height: 200), "a mask with mode None is still a path to draw along")
        // No masks, or a layer with no contours of its own: the key is absent.
        #expect(try planned(source: 1, masked: false).params["contours"] == nil)
        #expect(try planned(source: 0, masked: true).params["contours"] == nil)
    }
}
