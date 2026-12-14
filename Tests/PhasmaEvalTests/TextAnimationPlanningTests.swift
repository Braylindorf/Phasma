import Foundation
import PhasmaCore
@testable import PhasmaEval
import PhasmaVector
import Synchronization
import Testing

@Suite struct TextAnimationPlanningTests {
    @Test func boundsMissBuildsOnceAndBoundsHitLeavesOtherDensitiesLazy() throws {
        let text = SampledText(document: TextDocument(text: "🚀 \(UUID())", style: TextStyle(fontSize: 45)))
        let key = ContentKey(of: text)
        let builds = Mutex<[Double]>([])
        let build: @Sendable (SampledText, Double) -> DrawList = { text, density in
            builds.withLock { $0.append(density) }
            return VectorContents.drawList(text: text, rasterDensity: density)
        }

        let cold = preparedTextContent(key: key, text: text, rasterDensity: 0.5, build: build)
        #expect(builds.withLock { $0 } == [0.5])
        let half = cold.drawList()
        #expect(half.bounds == cold.bounds)
        #expect(builds.withLock { $0 } == [0.5])

        let high = preparedTextContent(key: key, text: text, rasterDensity: 2, build: build)
        #expect(builds.withLock { $0 } == [0.5])
        #expect(high.bounds == cold.bounds && high.key == cold.key)
        let double = high.drawList()
        #expect(builds.withLock { $0 } == [0.5, 2])
        #expect(double.bounds == half.bounds)
        #expect(high.drawList() == double)
        #expect(preparedTextContent(key: key, text: text, rasterDensity: 0.5, build: build).drawList() == half)
        #expect(builds.withLock { $0 } == [0.5, 2])
        guard case .image(let small)? = half.nodes.first, case .image(let large)? = double.nodes.first else {
            Issue.record("Expected the sampled text to start with a color glyph."); return
        }
        #expect(large.image.width >= small.image.width * 4 - 3)
    }

    @Test func entranceKeysHoldAfterGestureAndFollowTrimmedInPoints() throws {
        var comp = Composition()
        let title = sequenceTitle(in: comp)
        var copy = title
        copy.id = UUID()
        copy.inPoint = MediaTime(seconds: 0.5)
        comp.layers = [title, copy]
        let evaluator = evaluator(for: comp)
        let middle = try #require(evaluator.plan(comp.id, RenderRequest(time: MediaTime(seconds: 0.75))))
        #expect(middle.layers.count == 2)
        #expect(middle.layers[0].centerSample.contentKey != middle.layers[1].centerSample.contentKey)
        let held = try #require(evaluator.plan(comp.id, RenderRequest(time: MediaTime(seconds: 2))))
        #expect(held.layers[0].centerSample.contentKey == held.layers[1].centerSample.contentKey)

        comp.trimLayer(title.id, inPoint: copy.inPoint)
        let trimmed = self.evaluator(for: comp)
        let beforeTrim = try #require(trimmed.plan(comp.id, RenderRequest(time: MediaTime(seconds: 0.25))))
        #expect(beforeTrim.layers.isEmpty)
        // Layer order in the frame plan is bottom first, so the edited title is last.
        for quarter in 2...11 {
            let time = MediaTime(seconds: Double(quarter) / 4)
            let a = try #require(evaluator.plan(comp.id, RenderRequest(time: time))?.layers.last).centerSample
            let b = try #require(trimmed.plan(comp.id, RenderRequest(time: time))?.layers.last).centerSample
            #expect((a.contentKey == b.contentKey) == (quarter >= 6))
            if quarter >= 6 { #expect(b.contentKey == held.layers[0].centerSample.contentKey) }
        }
        #expect(comp.layers[0].startTime == title.startTime)
    }

    @Test func frozenWigglyKeyHoldsAcrossLayerTimes() throws {
        var comp = Composition()
        var title = Layer.text(TextDocument(text: "Frozen wiggle"), in: comp)
        var data = try #require(title.source.text)
        data.animators = [TextAnimator(selectors: [.wiggly(properties: ["wigglesPerSecond": .number(0)])],
                                       properties: ["position": .vec2(0, 43)])]
        title.source = .text(data)
        comp.layers = [title]
        let evaluator = evaluator(for: comp)
        let a = try #require(evaluator.plan(comp.id, RenderRequest(time: .zero))?.layers.first).centerSample
        let b = try #require(evaluator.plan(comp.id, RenderRequest(time: MediaTime(seconds: 2)))?.layers.first).centerSample
        #expect(a.contentKey == b.contentKey)
        #expect(a.bounds == b.bounds)
    }

    @Test func internalTextUsesFullPreviewShutterWithStationaryBounds() throws {
        var comp = Composition()
        comp.motionBlurEnabled = true
        comp.motionBlur = MotionBlurSettings(shutterAngle: 180, shutterPhase: -90, samplesPerFrame: 8)
        var title = Layer.text(TextDocument(text: "H    x    H"), in: comp)
        title.switches.hasMotionBlur = true
        let middle = TextRangeSelector(unit: .charactersExcludingSpaces, properties: [
            "start": .number(33), "end": .number(67), "smoothness": .number(0),
        ])
        let movement = AnimatedProperty(.vec2(.zero), keyframes: [
            Keyframe(time: .zero, value: .vec2(.zero)),
            Keyframe(time: MediaTime(seconds: 1), value: .vec2(Vec2(36, 0))),
        ])
        var data = try #require(title.source.text)
        data.animators = [TextAnimator(selectors: [middle], properties: ["position": movement])]
        title.source = .text(data)
        comp.layers = [title]
        let evaluator = evaluator(for: comp)
        let request = RenderRequest(time: MediaTime(seconds: 0.5))
        let plan = try #require(evaluator.plan(comp.id, request))
        let layer = try #require(plan.layers.first)
        #expect(plan.shutter.count == 8 && layer.samples.count == 8)
        #expect(Set(layer.samples.map(\.bounds)).count == 1)
        #expect(Set(layer.samples.map(\.contentKey)).count == 8)
        let playback = try #require(evaluator.plan(comp.id, RenderRequest(time: request.time, shutterSampleLimit: 4)))
        #expect(playback.shutter.count == 2 && playback.key != plan.key)
        #expect(Set(playback.layers[0].samples.map(\.contentKey)).count == 2)
        let settled = try #require(evaluator.plan(comp.id, RenderRequest(time: MediaTime(seconds: 2))))
        #expect(settled.shutter.count == 8)
        let held = try #require(evaluator.plan(comp.id, RenderRequest(time: settled.time, shutterSampleLimit: 4)))
        #expect(held.shutter == [settled.time] && held.key != settled.key)
        #expect(Set(settled.layers.flatMap(\.samples).map(\.contentKey)).count == 1)
    }

    @Test func textOnPathReportsIgnoredOriginalLineClip() throws {
        var comp = Composition()
        var layer = sequenceTitle(in: comp)
        var data = try #require(layer.source.text)
        data.animators[0].clipID = TextAnimatorClip.originalLine
        let path = BezierPath(vertices: [PathVertex(x: 20, y: 100), PathVertex(x: 700, y: 100)], isClosed: false)
        let mask = Mask(path: path, mode: .none)
        data.pathOptions = TextPathOptions(maskID: mask.id)
        layer.masks = [mask]
        layer.source = .text(data)
        comp.layers = [layer]
        let plan = try #require(evaluator(for: comp).plan(comp.id, RenderRequest(time: .zero)))
        let warning = try #require(plan.diagnostics.first { $0.kind == .unsupported })
        #expect(warning.layerID == layer.id && warning.message.contains("line clip"))
    }

    private func sequenceTitle(in comp: Composition) -> Layer {
        let document = TextDocument(text: "Follow the cut")
        var layer = Layer.text(document, in: comp)
        let timing = TextSequenceTiming(anchorID: TextSequenceAnchor.layerIn, duration: MediaTime(seconds: 1))
        let animator = TextAnimator(selectors: [.sequence(unit: .words, timing: timing)],
                                    properties: ["position": .vec2(0, 50)])
        layer.source = .text(TextLayerData(document, animators: [animator]))
        return layer
    }

    private func evaluator(for comp: Composition) -> Evaluator {
        var project = Project()
        project.compositions = [comp]
        return Evaluator(project: project)
    }
}
