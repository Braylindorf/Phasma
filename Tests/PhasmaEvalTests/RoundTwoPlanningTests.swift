import Foundation
import PhasmaCore
import PhasmaEval
import Testing

@Suite struct RoundTwoPlanningTests {
    @Test func defaultCameraDollyAndProjectedHitTesting() throws {
        var comp = Composition(size: PixelSize(width: 360, height: 200))
        var card = Layer.solid(color: .white, size: PixelSize(width: 40, height: 20), in: comp)
        card.switches.is3D = true
        card.transform.anchorPoint = .vec3(0, 0, 0)
        card.transform.position = .vec3(200, 110, 0)
        comp.layers = [card]
        var project = Project()
        project.compositions = [comp]
        let initial = Evaluator(project: project)
        let fallback = try #require(initial.plan(comp.id, RenderRequest(time: .zero))?.camera)
        #expect(fallback.position == Vec3(180, 100, -500))
        #expect(fallback.viewProjection.apply(Vec2(20, 40)) == Vec2(20, 40))
        #expect(initial.compositionBounds(of: card.id, in: comp.id, at: .zero) == Rect(x: 200, y: 110, width: 40, height: 20))

        var camera = Layer.camera(in: comp)
        camera.transform.position = .vec3(180, 100, -250)
        project.compositions[0].layers.insert(camera, at: 0)
        let dolly = Evaluator(project: project)
        #expect(dolly.compositionBounds(of: card.id, in: comp.id, at: .zero) == Rect(x: 220, y: 120, width: 80, height: 40))
        #expect(dolly.hitTest(Vec2(260, 150), in: comp.id, at: .zero) == card.id)
        #expect(dolly.hitTest(Vec2(210, 115), in: comp.id, at: .zero) == nil)
        let projection = try #require(dolly.cameraView(for: comp.id, at: .zero))
        #expect(projection.viewProjection.apply(Vec3(220, 120, 100)).z > projection.viewProjection.apply(Vec3(220, 120, 0)).z)
    }

    @Test func oneNodeOrientationAndThreeDRunHitOrder() throws {
        var comp = Composition(size: PixelSize(width: 360, height: 200))
        var camera = Layer.camera(in: comp)
        camera.source = .camera(CameraData(zoom: 500, isTwoNode: false))
        camera.transform.position = .vec3(20, 30, -100)
        camera.transform.orientation = .vec3(0, 0, 90)
        camera.transform.yRotation = .number(90)
        var project = Project()
        comp.layers = [camera]
        project.compositions = [comp]
        let view = try #require(Evaluator(project: project).cameraView(for: comp.id, at: .zero))
        let center = view.viewProjection.apply(Vec3(20, 530, -100))
        #expect(abs(center.x - 180) < 1e-9 && abs(center.y - 100) < 1e-9)
        let side = view.viewProjection.apply(Vec3(20, 530, -115))
        #expect(abs(side.x - 195) < 1e-9 && abs(side.y - 100) < 1e-9)

        let size = PixelSize(width: 40, height: 40)
        var far = Layer.solid(color: .white, size: size, in: comp)
        far.switches.is3D = true
        far.transform.position = .vec3(180, 100, 200)
        var near = Layer.solid(color: .black, size: size, in: comp)
        near.switches.is3D = true
        near.transform.position = .vec3(180, 100, 0)
        project.compositions[0].layers = [far, near]
        let point = Vec2(180, 100)
        #expect(Evaluator(project: project).hitTest(point, in: comp.id, at: .zero) == near.id)
        var separator = Layer.solid(color: .black, size: size, in: comp)
        separator.transform.position = .vec2(30, 30)
        project.compositions[0].layers.insert(separator, at: 1)
        #expect(Evaluator(project: project).hitTest(point, in: comp.id, at: .zero) == far.id)
    }

    @Test func parentedCameraAndKeysRespect3DIncludingEffectInputs() throws {
        var comp = Composition(size: PixelSize(width: 360, height: 200))
        var rig = Layer.null(in: comp)
        rig.transform.anchorPoint = .vec2(0, 0)
        rig.transform.position = .vec2(25, 30)
        rig.transform.rotation = .number(90)
        var camera = Layer.camera(name: "Rig Camera", in: comp)
        camera.parentID = rig.id
        camera.transform.position = .vec3(180, 100, -500)
        var card = Layer.solid(color: .white, in: comp)
        card.switches.is3D = true
        var project = Project()
        comp.layers = [camera, rig, card]
        project.compositions = [comp]
        func plan() throws -> FramePlan {
            try #require(Evaluator(project: project).plan(comp.id, RenderRequest(time: .zero)))
        }
        let first = try plan()
        let projection = try #require(first.camera)
        #expect(abs(projection.position.x + 75) < 1e-9 && abs(projection.position.y - 210) < 1e-9)
        let parented = projection.viewProjection.apply(Vec2(-85, 230))
        #expect(abs(parented.x - 200) < 1e-9 && abs(parented.y - 110) < 1e-9)
        project.compositions[0].layers[0].transform.position = .vec3(180, 100, -250)
        let moved = try plan()
        #expect(first.key != moved.key)
        #expect(first.layers[0].centerSample.contentKey == moved.layers[0].centerSample.contentKey)
        #expect(first.layers[0].centerSample.placedKey != moved.layers[0].centerSample.placedKey)

        let effect = EffectDescriptor(id: "a3.camera-input-key", name: "Layer Input", category: "Test",
                                      parameters: [PropertySpec(id: "input", name: "Input", kind: .layer, defaultValue: .layer(nil))])
        EffectCatalog.register([effect])
        var consumer = Layer.solid(color: .black, in: comp)
        var instance = effect.makeInstance()
        instance.params["input"] = AnimatedProperty(.layer(card.id))
        consumer.effects = [instance]
        project.compositions[0].layers[2].switches.isVisible = false
        project.compositions[0].layers.insert(consumer, at: 0)
        let withInput = try plan()
        project.compositions[0].layers[1].transform.position = .vec3(180, 100, -125)
        let changedInput = try plan()
        #expect(withInput.layers.last?.centerSample.contentKey != changedInput.layers.last?.centerSample.contentKey)
        project.compositions[0].layers[0].effects = []
        let twoD = try plan()
        project.compositions[0].layers[1].transform.position = .vec3(180, 100, -500)
        #expect(twoD.camera == nil)
        #expect(try plan().key == twoD.key)
    }

    @Test func cameraVisibilityAndShutterCamerasKeepWorldSamples() throws {
        var comp = Composition(size: PixelSize(width: 360, height: 200))
        var camera = Layer.camera(name: "Top", in: comp)
        camera.inPoint = MediaTime(seconds: 1)
        camera.transform.position = AnimatedProperty(.vec3(Vec3(180, 100, -500)), keyframes: [
            Keyframe(time: .zero, value: .vec3(Vec3(180, 100, -500))),
            Keyframe(time: MediaTime(seconds: 2), value: .vec3(Vec3(180, 100, -250))),
        ])
        let lower = Layer.camera(name: "Lower", in: comp)
        var card = Layer.solid(color: .white, in: comp)
        card.switches.is3D = true
        card.switches.hasMotionBlur = true
        var project = Project()
        comp.layers = [camera, lower, card]
        project.compositions = [comp]
        let evaluator = Evaluator(project: project)
        #expect(evaluator.cameraView(in: comp.id, at: .zero)?.layerID == lower.id)
        let at = MediaTime(seconds: 1.5)
        #expect(evaluator.cameraView(in: comp.id, at: at)?.layerID == camera.id)
        let plan = try #require(evaluator.plan(comp.id, RenderRequest(time: at, intent: .final)))
        let world = evaluator.worldMatrix(of: card.id, in: comp.id, at: at)
        #expect(plan.shutter.count > 1 && plan.layers[0].samples.allSatisfy { $0.transform == world })
        // The camera's dolly reaches the renderer as one camera per shutter time.
        let cameras = try #require(plan.cameraSamples)
        #expect(cameras.count == plan.shutter.count && Set(cameras).count == cameras.count)
        #expect(cameras == plan.shutter.map { evaluator.cameraView(for: comp.id, at: $0) })
        #expect(Set(plan.layers[0].samples.map(\.placedKey)).count == plan.shutter.count)
        #expect(!plan.diagnostics.contains { $0.kind == .unsupported })
    }

    @Test func conformingAndLoopingKeepPictureAndSoundInSync() throws {
        let size = PixelSize(width: 72, height: 48)
        var clip = MediaAsset(name: "Clip", url: URL(fileURLWithPath: "/tmp/a3-clip.mov"), kind: .video,
                              info: MediaInfo(duration: MediaTime(seconds: 1),
                                              video: VideoStreamInfo(encodedSize: size, displaySize: size, frameRate: .fps30),
                                              audio: AudioStreamInfo(sampleRate: 48_000, channelCount: 2)))
        clip.interpretation = MediaInterpretation(frameRate: .fps24, loopCount: 2)
        var comp = Composition()
        var layer = Layer.footage(clip, in: comp)
        layer.outPoint = MediaTime(seconds: 3)
        comp.layers = [layer]
        var project = Project()
        project.assets = [clip]
        project.compositions = [comp]
        func plan(_ frame: Int, _ intent: RenderIntent = .preview) throws -> FramePlan {
            try #require(Evaluator(project: project).plan(comp.id, RenderRequest(time: FrameRate.fps24.time(ofFrame: frame), intent: intent)))
        }
        func fileFrame(_ frame: Int) throws -> Int? {
            try plan(frame).mediaRequests.first.map { FrameRate.fps30.frameIndex(at: $0.time) }
        }
        #expect(try fileFrame(7) == 7)
        #expect(try fileFrame(29) == 29)
        #expect(try fileFrame(30) == 0)
        #expect(try fileFrame(37) == 7)
        #expect(try fileFrame(60) == 29)
        #expect(try plan(7).key == plan(37).key)
        #expect(try plan(7, .interactive).layers[0].centerSample.contentKey != plan(7).layers[0].centerSample.contentKey)
        let evaluation = Evaluator(project: project)
        #expect(evaluation.footageDuration(for: clip.id) == MediaTime(seconds: 2.5))
        let spans = evaluation.audioPlan(for: comp.id).spans
        #expect(spans.map(\.sourceStart) == [.zero, .zero])
        #expect(spans.map(\.rate) == [0.8, 0.8])
        #expect(spans.map(\.range) == [TimeRange(start: .zero, end: MediaTime(seconds: 1.25)),
                                      TimeRange(start: MediaTime(seconds: 1.25), end: MediaTime(seconds: 2.5))])
        let original = try plan(7)
        project.assets[0].interpretation.alpha = .straight
        #expect(try original.key != plan(7).key)

        project.compositions[0].layers[0].stretch = -100
        #expect(try fileFrame(0) == 29)
        #expect(try fileFrame(29) == 0)
        #expect(try fileFrame(30) == 29)
        let reversed = Evaluator(project: project).audioPlan(for: comp.id).spans
        #expect(reversed.map(\.range) == spans.map(\.range))
        #expect(reversed.map(\.rate) == [-0.8, -0.8])
        #expect(reversed.allSatisfy { $0.sourceStart.sampleIndex(at: 48_000) == 47_999 })
    }

    @Test func timeEffectKeyIncludesCompRateButStaticEffectKeyDoesNot() throws {
        let clock = EffectDescriptor(id: "a3.time-key", name: "Clock", category: "Test", parameters: [], usesTime: true)
        let still = EffectDescriptor(id: "a3.static-key", name: "Static", category: "Test", parameters: [])
        EffectCatalog.register([clock, still])
        var comp = Composition()
        var layer = Layer.solid(color: .white, in: comp)
        var project = Project()
        func key(effect: EffectDescriptor, rate: FrameRate) throws -> ContentKey {
            layer.effects = [effect.makeInstance()]
            comp.layers = [layer]
            comp.frameRate = rate
            project.compositions = [comp]
            let plan = try #require(Evaluator(project: project).plan(comp.id, RenderRequest(time: .zero)))
            return plan.layers[0].centerSample.contentKey
        }
        #expect(try key(effect: clock, rate: .fps30) != key(effect: clock, rate: .fps24))
        #expect(try key(effect: still, rate: .fps30) == key(effect: still, rate: .fps24))
    }
}
