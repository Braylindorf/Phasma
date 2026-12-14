import Foundation
import PhasmaCore
import PhasmaEval
import Testing

@Suite struct FrameBlendTests {
    private struct Scene {
        var asset: MediaAsset
        var comp: Composition

        init(native: FrameRate = .fps24, composition: FrameRate = FrameRate(120), frames: Int = 4) {
            comp = Composition(frameRate: composition)
            let size = PixelSize(width: 60, height: 40)
            asset = MediaAsset(name: "Plate", url: URL(fileURLWithPath: "/tmp/b4-plate.mov"), kind: .video,
                               info: MediaInfo(duration: native.time(ofFrame: frames),
                                               video: VideoStreamInfo(encodedSize: size, displaySize: size, frameRate: native)))
            var layer = Layer.footage(asset, in: comp)
            layer.outPoint = comp.duration
            layer.switches.blendsFrames = true
            comp.layers = [layer]
        }

        func plan(_ time: MediaTime, intent: RenderIntent = .preview) throws -> FramePlan {
            var project = Project()
            project.assets = [asset]
            project.compositions = [comp]
            return try #require(Evaluator(project: project).plan(comp.id, RenderRequest(time: time, intent: intent)))
        }

        func verify(_ content: PlannedContent, frame: Int, second: Int? = nil, weight: Double = 0) throws {
            let rate = try #require(asset.info.video?.frameRate)
            let expected = MediaFrameRequest(assetID: asset.id, time: rate.time(ofFrame: frame))
            if let second {
                guard case .mediaBlend(let a, let b, let actual, let size) = content else {
                    Issue.record("Expected a frame mix.")
                    return
                }
                #expect(a == expected)
                #expect(b == MediaFrameRequest(assetID: asset.id, time: rate.time(ofFrame: second)))
                #expect(abs(actual - weight) < 1e-10)
                #expect(size == asset.info.video?.displaySize)
            } else {
                guard case .media(let request, _) = content else {
                    Issue.record("Expected a single frame.")
                    return
                }
                #expect(request == expected)
            }
        }
    }

    @Test func stretchConformAndReverseUseNativeRequestsAndConformedWeights() throws {
        var scene = Scene()
        // The Core clock uses 100/stretch. At 50%, 120 fps output against 30 fps conformed
        // footage produces one half-source-frame step per output frame.
        scene.asset.interpretation.frameRate = .fps30
        scene.comp.layers[0].stretch = 50
        let t = scene.comp.frameRate
        let mixed = try scene.plan(t.time(ofFrame: 1))
        try scene.verify(mixed.layers[0].centerSample.content, frame: 0, second: 1, weight: 0.5)
        try scene.verify(scene.plan(t.time(ofFrame: 2)).layers[0].centerSample.content, frame: 1)
        try scene.verify(scene.plan(t.time(ofFrame: 3)).layers[0].centerSample.content, frame: 1, second: 2, weight: 0.5)
        #expect(mixed.mediaRequests.count == 2)
        #expect(try mixed.key != scene.plan(t.time(ofFrame: 1) + MediaTime(ticks: 100)).key)
        let first = try scene.plan(.zero)
        scene.comp.layers[0].switches.blendsFrames = false
        #expect(try scene.plan(.zero).key == first.key)
        try scene.verify(scene.plan(t.time(ofFrame: 1)).layers[0].centerSample.content, frame: 0)
        scene.comp.layers[0].switches.blendsFrames = true
        try scene.verify(scene.plan(t.time(ofFrame: 1), intent: .interactive).layers[0].centerSample.content, frame: 0)

        scene.comp.layers[0].stretch = 100
        let quarter = try scene.plan(t.time(ofFrame: 1))
        try scene.verify(quarter.layers[0].centerSample.content, frame: 0, second: 1, weight: 0.25)
        scene.comp.layers[0].stretch = -100
        try scene.verify(scene.plan(.zero).layers[0].centerSample.content, frame: 3)
        try scene.verify(scene.plan(t.time(ofFrame: 1)).layers[0].centerSample.content, frame: 2, second: 3, weight: 0.75)
        let reversed = try scene.plan(t.time(ofFrame: 11))
        try scene.verify(reversed.layers[0].centerSample.content, frame: 0, second: 1, weight: 0.25)
        #expect(reversed.key == quarter.key)
    }

    @Test func remapHoldRampAndTickTolerance() throws {
        var scene = Scene(native: .fps30)
        let frame = FrameRate.fps30.frameDuration
        let t = MediaTime(seconds: 1)
        scene.comp.layers[0].isTimeRemapEnabled = true
        scene.comp.layers[0].timeRemap = AnimatedProperty(.number(frame.seconds), keyframes: [
            Keyframe(time: .zero, value: .number(frame.seconds), interpolationOut: .hold),
            Keyframe(time: t, value: .number(frame.seconds)),
            Keyframe(time: t + t, value: .number(2 * frame.seconds))
        ])
        let hold = try scene.plan(MediaTime(seconds: 0.5))
        try scene.verify(hold.layers[0].centerSample.content, frame: 1)
        #expect(try hold.key == scene.plan(.zero).key)
        let ramp = try scene.plan(MediaTime(seconds: 1.5))
        try scene.verify(ramp.layers[0].centerSample.content, frame: 1, second: 2, weight: 0.5)
        for tick in [-1, 1] as [Int64] {
            scene.comp.layers[0].timeRemap = .number((frame + MediaTime(ticks: tick)).seconds)
            let plan = try scene.plan(.zero)
            try scene.verify(plan.layers[0].centerSample.content, frame: 1)
            #expect(plan.key == hold.key)
        }
    }

    @Test func wrapOnlyWhenAnotherPassFollowsAndStillsStaySingle() throws {
        var scene = Scene(native: .fps30)
        let t = scene.comp.frameRate
        try scene.verify(scene.plan(t.time(ofFrame: 14)).layers[0].centerSample.content, frame: 3)
        scene.asset.interpretation.loopCount = 2
        try scene.verify(scene.plan(t.time(ofFrame: 14)).layers[0].centerSample.content, frame: 3, second: 0, weight: 0.5)
        try scene.verify(scene.plan(t.time(ofFrame: 16)).layers[0].centerSample.content, frame: 0)
        try scene.verify(scene.plan(t.time(ofFrame: 30)).layers[0].centerSample.content, frame: 3)
        scene.comp.layers[0].stretch = -100
        try scene.verify(scene.plan(t.time(ofFrame: 14)).layers[0].centerSample.content, frame: 3, second: 0, weight: 0.5)
        scene.asset.kind = .image
        try scene.verify(scene.plan(t.time(ofFrame: 14)).layers[0].centerSample.content, frame: 0)
    }

    @Test func shutterAndNestingKeepOneSourcePairAtTheFrameTime() throws {
        var scene = Scene(native: .fps30)
        let time = scene.comp.frameRate.time(ofFrame: 2)
        scene.comp.layers[0].inPoint = time
        scene.comp.layers[0].switches.hasMotionBlur = true
        scene.comp.motionBlurEnabled = true
        let blurred = try scene.plan(time, intent: .final)
        #expect(blurred.shutter.count > 1)
        #expect(blurred.shutter.contains { $0 < time })
        for sample in blurred.layers[0].samples {
            #expect(sample.isActive)
            try scene.verify(sample.content, frame: 0, second: 1, weight: 0.5)
        }
        var parent = Composition(frameRate: scene.comp.frameRate)
        var nestedLayer = Layer.precomp(scene.comp, in: parent)
        nestedLayer.startTime = -time
        parent.layers = [nestedLayer]
        var project = Project()
        project.assets = [scene.asset]
        project.compositions = [parent, scene.comp]
        let outer = try #require(Evaluator(project: project).plan(parent.id, RenderRequest(time: .zero)))
        guard case .composition(let inner) = outer.layers[0].centerSample.content else {
            Issue.record("Expected a nested frame plan.")
            return
        }
        #expect(inner.time == time)
        try scene.verify(inner.layers[0].centerSample.content, frame: 0, second: 1, weight: 0.5)
        #expect(outer.mediaRequests == blurred.mediaRequests)
    }

    @Test func colorInterpretationInvalidatesOnlyItsPictureAndReaders() throws {
        let descriptor = EffectDescriptor(id: "b4.sample-color-input", name: "Input", category: "Tests",
                                          parameters: [PropertySpec(id: "layer", name: "Layer", kind: .layer, defaultValue: .layer(nil))])
        EffectCatalog.register([descriptor])
        var scene = Scene()
        let plate = scene.comp.layers[0].id
        var consumer = Layer.solid(color: .white, in: scene.comp)
        var effect = descriptor.makeInstance()
        effect.params["layer"] = AnimatedProperty(.layer(plate))
        consumer.effects = [effect]
        let other = Layer.solid(color: .black, in: scene.comp)
        scene.comp.layers += [consumer, other]
        func keys() throws -> [ContentKey] { try scene.plan(.zero).layers.map { $0.centerSample.contentKey } }
        let initial = try keys()
        scene.asset.interpretation.primariesOverride = .p3
        let retagged = try keys()
        #expect(retagged[0] == initial[0])
        #expect(retagged[1] != initial[1] && retagged[2] != initial[2])
        scene.asset.interpretation.transferOverride = .linear
        let linear = try keys()
        #expect(linear[0] == retagged[0])
        #expect(linear[1] != retagged[1] && linear[2] != retagged[2])
    }
}
