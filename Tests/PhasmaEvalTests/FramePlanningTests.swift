import Dispatch
import Foundation
import PhasmaCore
import Testing
@testable import PhasmaEval

private func s(_ seconds: Double) -> MediaTime { MediaTime(seconds: seconds) }

@Suite struct FramePlanningTests {
    @Test(arguments: [(180.0, -90.0), (270, 45), (360, -180)])
    func shutterTicks(angle: Double, phase: Double) throws {
        var comp = Composition(frameRate: .fps29_97)
        comp.motionBlurEnabled = true
        comp.motionBlur = MotionBlurSettings(shutterAngle: angle, shutterPhase: phase, samplesPerFrame: 8)
        var moving = Layer.solid(color: .white, size: PixelSize(width: 24, height: 24), in: comp)
        moving.switches.hasMotionBlur = true
        moving.transform.position = AnimatedProperty(.vec2(.zero), keyframes: [
            Keyframe(time: .zero, value: .vec2(.zero)),
            Keyframe(time: s(4), value: .vec2(Vec2(80, 0))),
        ])
        comp.layers = [moving, .solid(color: .black, in: comp)]
        var project = Project()
        project.compositions = [comp]
        let evaluator = Evaluator(project: project)
        let t = comp.frameRate.time(ofFrame: 60) + MediaTime(ticks: 131)
        let plan = try #require(evaluator.plan(comp.id, RenderRequest(time: t, intent: .final)))
        let expected = (0..<8).map { i -> MediaTime in
            let ticks = Double(comp.frameRate.frameDuration.ticks) * ((phase + angle * (Double(i) + 0.5) / 8) / 360)
            return t + MediaTime(ticks: Int64(ticks.rounded()))
        }
        #expect(plan.shutter == expected)
        #expect(plan.layers.map { $0.samples.count } == [1, 8])
        #expect(Set(plan.layers[1].samples.map(\.contentKey)).count == 1)
        #expect(Set(plan.layers[1].samples.map(\.placedKey)).count == 8)
        let preview = try #require(evaluator.plan(comp.id, RenderRequest(time: t)))
        #expect(preview.shutter == expected && preview.key == plan.key)
        let draft = try #require(evaluator.plan(comp.id, RenderRequest(time: t, intent: .interactive)))
        let disabled = try #require(evaluator.plan(comp.id, RenderRequest(time: t, intent: .final, allowsMotionBlur: false)))
        #expect(draft.shutter == [t] && disabled.shutter == [t] && draft.key == disabled.key)

        project.compositions[0].layers[0].transform.position.keyframes[1].value = .vec2(Vec2(100_000, 0))
        let fast = try #require(Evaluator(project: project).plan(comp.id, RenderRequest(time: t)))
        #expect(fast.shutter == expected)
    }

    @Test func reversedNestedSchedulesAreMappedOnceAndSorted() throws {
        var child = Composition(name: "23.976", frameRate: .fps23_976, duration: .fps23_976Duration)
        child.motionBlurEnabled = true
        var moving = Layer.solid(color: .white, in: child)
        moving.switches.hasMotionBlur = true
        moving.startTime = s(-0.5)
        moving.inPoint = child.frameRate.time(ofFrame: 1)
        moving.transform.rotation = AnimatedProperty(.number(10), keyframes: [
            Keyframe(time: .zero, value: .number(10)), Keyframe(time: s(2), value: .number(90)),
        ])
        var guide = Layer.solid(name: "Guide", color: .white, in: child)
        guide.switches.isGuide = true
        child.layers = [guide, moving]

        var comp = Composition(name: "29.97", frameRate: .fps29_97)
        comp.motionBlurEnabled = true
        comp.motionBlur.samplesPerFrame = 4
        var precomp = Layer.precomp(child, in: comp)
        precomp.stretch = -200
        precomp.startTime = s(-1)
        precomp.inPoint = .zero
        precomp.outPoint = s(3)
        comp.layers = [precomp]
        var project = Project()
        project.compositions = [comp, child]
        let t = comp.frameRate.time(ofFrame: 30)
        let request = RenderRequest(time: t, intent: .final)
        let plan = try #require(Evaluator(project: project).plan(comp.id, request))
        guard case .composition(let nested) = try #require(plan.layers.first).centerSample.content else {
            Issue.record("Expected a nested plan")
            return
        }
        let end = child.duration - MediaTime(ticks: 1)
        let requested = plan.shutter.map { end - ($0 - precomp.startTime).scaled(by: 0.5) }.sorted()
        #expect(nested.shutter == requested)
        #expect(nested.layers.map(\.layerID) == [moving.id])
        #expect(nested.layers[0].samples.map(\.layerTime) == requested.map { $0 - moving.startTime })
        #expect(nested.time == end - (t - precomp.startTime).scaled(by: 0.5))
        #expect(nested.layers[0].samples[0].layerTime > .zero)
        let editorPlan = try #require(Evaluator(project: project).plan(comp.id, RenderRequest(time: t)))
        if case .composition(let previewChild) = editorPlan.layers[0].centerSample.content {
            #expect(previewChild.layers.map(\.layerID) == [moving.id])
        } else {
            Issue.record("Expected the nested preview plan")
        }

        project.compositions[0].layers[0].switches.hasMotionBlur = true
        let blurred = try #require(Evaluator(project: project).plan(comp.id, request))
        #expect(blurred.layers[0].samples.count == 4)
        // A blurred nested layer smears one picture: the child's frame at the frame's own time.
        for sample in blurred.layers[0].samples {
            guard case .composition(let nested) = sample.content else {
                Issue.record("Expected the nested plan at this shutter sample")
                continue
            }
            #expect(nested.shutter == [end - (t - precomp.startTime).scaled(by: 0.5)])
            #expect(nested.layers[0].samples.count == 1)
        }
        #expect(Set(blurred.layers[0].samples.map(\.contentKey)).count == 1)
    }

    @Test func repeatedStaticSamplesAndAnEmptyFrameHaveStableKeys() throws {
        var comp = Composition(size: PixelSize(width: 32, height: 24), duration: FrameRate.fps30.frameDuration)
        comp.motionBlurEnabled = true
        comp.motionBlur = MotionBlurSettings(shutterAngle: 120, shutterPhase: 0, samplesPerFrame: 7)
        var layer = Layer.solid(color: .white, in: comp)
        layer.switches.hasMotionBlur = true
        comp.layers = [layer]
        var project = Project()
        project.compositions = [comp]
        let evaluation = Evaluator(project: project)
        let shutter = try #require(evaluation.plan(comp.id, RenderRequest(time: .zero, intent: .final)))
        let single = try #require(evaluation.plan(comp.id, RenderRequest(time: .zero, intent: .interactive)))
        #expect(shutter.shutter.count == 7 && shutter.key == single.key)
        let end = try #require(evaluation.plan(comp.id, RenderRequest(time: comp.duration, intent: .final)))
        let before = try #require(evaluation.plan(comp.id, RenderRequest(time: MediaTime(ticks: -1))))
        #expect(end.layers.isEmpty && before.layers.isEmpty && end.key == before.key && end.key != single.key)
    }

    @Test func footageSnapsDownClampsPartialLastFrameAndSamplesRemappedTime() throws {
        let size = PixelSize(width: 32, height: 24)
        let rate = FrameRate.fps23_976
        var comp = Composition(frameRate: .fps29_97)
        let asset = MediaAsset(name: "Footage", url: URL(fileURLWithPath: "/tmp/phasma-eval-footage.mov"), kind: .video,
                               info: MediaInfo(duration: rate.time(ofFrame: 11) + MediaTime(ticks: 1),
                                               video: VideoStreamInfo(encodedSize: size, displaySize: size, frameRate: rate)))
        var layer = Layer.footage(asset, in: comp)
        layer.outPoint = s(9)
        layer.startTime = -comp.frameRate.frameDuration
        comp.layers = [layer]
        var project = Project()
        project.assets = [asset]
        project.compositions = [comp]
        func request(_ time: MediaTime, project: Project) throws -> MediaTime {
            let plan = try #require(Evaluator(project: project).plan(comp.id, RenderRequest(time: time)))
            return try #require(plan.mediaRequests.first).time
        }
        let compTime = comp.frameRate.time(ofFrame: 1)
        #expect(try request(compTime, project: project) == rate.time(ofFrame: 1))
        #expect(try request(s(8), project: project) == rate.time(ofFrame: 11))
        project.compositions[0].layers[0].stretch = -100
        #expect(try request(.zero, project: project) == rate.time(ofFrame: 10))
        project.compositions[0].layers[0].isTimeRemapEnabled = true
        project.compositions[0].layers[0].timeRemap = AnimatedProperty(.number(0), expression: ExpressionSource("time * 0.25"))
        #expect(try request(s(1), project: project) == rate.floor(s(0.25)))
        project.assets[0].kind = .image
        #expect(try request(s(1), project: project) == .zero)
    }

    @Test func shutterSamplesKeepTheFramesRangeAndReadOnlyProviders() throws {
        let read = EffectDescriptor(id: "eval.tests.input", name: "Reader", category: "Tests",
                                    parameters: [PropertySpec(id: "input", name: "Input", kind: .layer, defaultValue: .layer(nil))])
        EffectCatalog.register([read])
        var comp = Composition()
        comp.motionBlurEnabled = true
        comp.motionBlur.samplesPerFrame = 4
        var matte = Layer.solid(name: "Hidden matte", color: .white, in: comp)
        matte.switches.isVisible = false
        matte.switches.hasMotionBlur = true
        var input = Layer.solid(name: "Hidden input", color: .black, in: comp)
        input.switches.isVisible = false
        input.matte = TrackMatte(layerID: matte.id)
        var layer = Layer.solid(name: "Fill", color: .white, in: comp)
        layer.switches.hasMotionBlur = true
        var effect = read.makeInstance()
        effect.params["input"] = AnimatedProperty(.layer(input.id))
        layer.effects = [effect]
        comp.layers = [layer, input, matte]
        var project = Project()
        project.compositions = [comp]
        let request = RenderRequest(time: .zero, intent: .final)
        let plan = try #require(Evaluator(project: project).plan(comp.id, request))
        #expect(plan.layers.map(\.name) == ["Hidden matte", "Hidden input", "Fill"])
        #expect(plan.layers.map(\.drawsInStack) == [false, false, true])
        #expect(plan.layers[1].matte?.providerIndex == 0)
        // The shutter opens before the layer's in point, but a layer in range at the frame's time is
        // in range for the whole frame: its first frame is fully exposed.
        #expect(plan.shutter.first.map { $0 < .zero } == true)
        #expect(plan.layers[2].samples.map(\.isActive) == [true, true, true, true])
        #expect(plan.layers[2].centerSample.effects[0].layerInputs == ["input": 1])

        project.compositions[0].layers[2].transform.opacity = .number(75)
        let after = try #require(Evaluator(project: project).plan(comp.id, request))
        #expect(after.layers[2].centerSample.contentKey != plan.layers[2].centerSample.contentKey)
        #expect(after.key != plan.key)
        project.compositions[0].layers[2].matte = TrackMatte(layerID: layer.id)
        let cyclic = try #require(Evaluator(project: project).plan(comp.id, request))
        #expect(cyclic.diagnostics.contains { $0.kind == .cycle })
        #expect(cyclic.layers.compactMap(\.matte).count < 2)
    }

    @Test func missingMediaFontsAndNestingCyclesAreReported() throws {
        var comp = Composition()
        let missing = Layer(name: "Missing", source: .footage(assetID: UUID()), outPoint: comp.duration)
        let cycle = Layer.precomp(comp, in: comp)
        let text = Layer.text(TextDocument(text: "Text", style: TextStyle(fontName: "PhasmaNonexistentFont-mLg34vc")), in: comp)
        comp.layers = [missing, cycle, text]
        var project = Project()
        project.compositions = [comp]
        let plan = try #require(Evaluator(project: project).plan(comp.id, RenderRequest(time: .zero)))
        #expect(plan.layers.map(\.layerID) == [text.id])
        #expect(Set(plan.diagnostics.map(\.kind)) == [.missingMedia, .cycle, .missingFont])
    }

    @Test func camerasAndFull3DTransformsAreResolved() throws {
        var comp = Composition()
        let camera = Layer.camera(in: comp)
        var layer = Layer.solid(color: .white, in: comp)
        layer.switches.is3D = true
        layer.transform.anchorPoint = .vec3(0, 0, 0)
        layer.transform.position = .vec3(10, 20, 100)
        layer.transform.scale = .vec3(100, 100, 100)
        layer.transform.xRotation = .number(90)
        comp.layers = [camera, layer]
        var project = Project()
        project.compositions = [comp]
        let evaluation = Evaluator(project: project)
        let view = try #require(evaluation.cameraView(in: comp.id, at: .zero))
        let cameraSpace = view.matrix.apply(Vec3(Double(comp.size.width) / 2, Double(comp.size.height) / 2, 0))
        #expect(view.layerID == camera.id && cameraSpace == Vec3(0, 0, view.zoom))
        #expect(evaluation.cameraView(in: comp.id, at: comp.duration) == nil)
        let plan = try #require(evaluation.plan(comp.id, RenderRequest(time: .zero)))
        #expect(plan.layers.map(\.layerID) == [layer.id])
        let point = plan.layers[0].centerSample.transform.apply(Vec3(0, 5, 0))
        #expect(abs(point.y - 20) < 1e-9 && abs(point.z - 105) < 1e-9)
        #expect(plan.diagnostics.allSatisfy { $0.kind != .unsupported })
    }

    @Test func editAndConcurrentPlansHaveDeterministicKeys() throws {
        var comp = Composition()
        var layer = Layer.text(TextDocument(text: "Shared layout"), in: comp)
        layer.transform.rotation.expression = ExpressionSource("time * 2")
        comp.layers = [layer]
        var project = Project()
        project.compositions = [comp]
        let id = comp.id
        let evaluation = Evaluator(project: project)
        let request = RenderRequest(time: s(1))
        let original = try #require(evaluation.plan(id, request)).key
        DispatchQueue.concurrentPerform(iterations: 2) { _ in
            for _ in 0..<16 { #expect(evaluation.plan(id, request)?.key == original) }
        }
        project.compositions[0].layers[0].name = "New name"
        #expect(Evaluator(project: project).plan(comp.id, request)?.key == original)
    }
}

private extension MediaTime {
    static let fps23_976Duration = FrameRate.fps23_976.time(ofFrame: 72)
}
