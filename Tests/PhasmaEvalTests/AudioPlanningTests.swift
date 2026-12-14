import Foundation
import PhasmaCore
import PhasmaEval
import Testing

@Suite struct AudioPlanningTests {
    @Test func nestingAppliesEachClockEachLevelAndTheRootRange() throws {
        let audio = asset(duration: 8)
        var child = Composition(name: "Child", duration: time(5))
        var media = Layer.footage(audio, at: time(-1), in: child)
        media.inPoint = time(1)
        media.outPoint = time(4)
        media.audioLevels = .vec2(-3, -6)
        child.layers = [media]
        var root = Composition(duration: time(7))
        var nest = Layer.precomp(child, at: time(2), in: root)
        nest.stretch = 200
        nest.outPoint = time(12)
        nest.audioLevels = .vec2(-6, -2)
        var silent = Layer.footage(audio, in: root)
        silent.switches.isAudible = false
        root.layers = [nest, silent]
        var project = Project()
        project.assets = [audio]
        project.compositions = [root, child]
        let plan = Evaluator(project: project).audioPlan(for: root.id)
        let span = try #require(plan.spans.first)
        #expect(plan.spans.count == 1 && plan.duration == time(7) && plan.sampleRate == 48_000)
        #expect(span.assetID == audio.id && span.rate == 0.5)
        #expect(span.range == TimeRange(start: time(4), end: time(7)))
        #expect(span.sourceStart == time(2))
        #expect(span.levels == [AudioLevelPoint(time: time(4), left: -9, right: -8)])
        #expect(Evaluator(project: project).audioPlan(for: UUID()) == .silence)
    }

    @Test func remapProducesForwardHoldAndReversedRunsAndSoloHidesSound() throws {
        let audio = asset(duration: 10)
        var comp = Composition(duration: time(6))
        var layer = Layer.footage(audio, in: comp)
        layer.outPoint = time(6)
        layer.isTimeRemapEnabled = true
        layer.timeRemap = AnimatedProperty(.number(1), keyframes: [
            Keyframe(time: .zero, value: .number(1)),
            Keyframe(time: time(2), value: .number(5), interpolationOut: .hold),
            Keyframe(time: time(4), value: .number(7)),
            Keyframe(time: time(6), value: .number(3)),
        ])
        layer.switches.isSolo = true
        comp.layers = [layer, .footage(audio, in: comp)]
        var project = Project()
        project.assets = [audio]
        project.compositions = [comp]
        let spans = Evaluator(project: project).audioPlan(for: comp.id).spans
        #expect(spans.map(\.range) == [TimeRange(start: .zero, end: time(2)),
                                       TimeRange(start: time(2), end: time(4)),
                                       TimeRange(start: time(4), end: time(6))])
        #expect(spans.map(\.rate) == [2, 0, -2])
        #expect(spans.map(\.sourceStart) == [time(1), time(5), time(7)])
    }

    @Test func reverseStartsOnLastPlayableTickAndNestedReverseCancelsRate() throws {
        let audio = asset(duration: 3)
        var comp = Composition(duration: time(3))
        var reverse = Layer.footage(audio, in: comp)
        reverse.stretch = -100
        comp.layers = [reverse]
        var outer = Composition(duration: time(3))
        var nest = Layer.precomp(comp, in: outer)
        nest.stretch = -100
        outer.layers = [nest]
        var project = Project()
        project.assets = [audio]
        project.compositions = [comp, outer]
        let evaluator = Evaluator(project: project)
        let span = try #require(evaluator.audioPlan(for: comp.id).spans.first)
        #expect(span.sourceStart == time(3) - MediaTime(ticks: 1))
        #expect(span.sourceStart.sampleIndex(at: 48_000) == 143_999)
        #expect(span.range == TimeRange(start: .zero, end: time(3)) && span.rate == -1)
        let flattened = try #require(evaluator.audioPlan(for: outer.id).spans.first)
        #expect(flattened.sourceStart == .zero && flattened.rate == 1)
        #expect(flattened.range == span.range)
    }

    @Test func easedLevelsFollowCoreSamplingAndHoldsJumpAtTheirBoundary() throws {
        let audio = asset(duration: 5)
        var comp = Composition(duration: time(5))
        var layer = Layer.footage(audio, in: comp)
        layer.audioLevels = AnimatedProperty(.vec2(.zero), keyframes: [
            Keyframe(time: .zero, value: .vec2(Vec2(-60, -9)), interpolationOut: .bezier,
                     easeOut: [TemporalEase(influence: 0.9, speed: 4), .easy]),
            Keyframe(time: time(3), value: .vec2(Vec2(-1, -37)), interpolationIn: .bezier, interpolationOut: .hold,
                     easeIn: [TemporalEase(influence: 0.1, speed: 65), .easy]),
            Keyframe(time: time(4), value: .vec2(Vec2(-12, -16))),
        ])
        comp.layers = [layer]
        var project = Project()
        project.assets = [audio]
        project.compositions = [comp]
        let span = try #require(Evaluator(project: project).audioPlan(for: comp.id).spans.first)
        #expect(span.levels.contains { $0.time == time(4) - MediaTime(ticks: 1) && $0.left == -1 && $0.right == -37 })
        #expect(span.levels.contains { $0.time == time(4) && $0.left == -12 && $0.right == -16 })
        var errors = [Double]()
        for i in 0...1000 {
            let at = time(Double(i) * 0.005)
            let expected = try #require(layer.audioLevels.value(at: at).vec2)
            let upper = try #require(span.levels.firstIndex { $0.time >= at })
            let a = span.levels[max(0, upper - 1)], b = span.levels[upper]
            let fraction = a.time == b.time ? 0 : (at - a.time).seconds / (b.time - a.time).seconds
            errors.append(abs((a.left + (b.left - a.left) * fraction) - expected.x))
            errors.append(abs((a.right + (b.right - a.right) * fraction) - expected.y))
        }
        #expect((errors.max() ?? .infinity) <= 0.1)
    }

    @Test func easedRemapRunsTrackTheSourceWithinHalfAnAudioSample() throws {
        let audio = asset(duration: 5)
        var comp = Composition(duration: time(2))
        var layer = Layer.footage(audio, in: comp)
        layer.isTimeRemapEnabled = true
        layer.timeRemap = AnimatedProperty(.number(1), keyframes: [
            Keyframe(time: .zero, value: .number(1), interpolationOut: .bezier, easeOut: [.easy]),
            Keyframe(time: time(2), value: .number(4), interpolationIn: .bezier, easeIn: [.easy]),
        ])
        comp.layers = [layer]
        var project = Project()
        project.assets = [audio]
        project.compositions = [comp]
        let spans = Evaluator(project: project).audioPlan(for: comp.id).spans
        #expect(spans.count > 1)
        var largest = 0.0
        for i in 0..<501 {
            let at = time(Double(i) * 0.0039)
            let span = try #require(spans.first { $0.range.contains(at) })
            let sampled = span.sourceStart + (at - span.range.start).scaled(by: span.rate)
            let expected = time(try #require(layer.timeRemap.value(at: at).number))
            largest = max(largest, abs((sampled - expected).seconds))
        }
        #expect(largest < 0.5 / 48_000)
    }

    private func asset(duration: Double) -> MediaAsset {
        MediaAsset(name: "Audio", url: URL(fileURLWithPath: "/tmp/phasma-eval-audio.caf"), kind: .audio,
                   info: MediaInfo(duration: time(duration), audio: AudioStreamInfo(sampleRate: 48_000, channelCount: 2, codec: "lpcm")))
    }

    private func time(_ seconds: Double) -> MediaTime { MediaTime(seconds: seconds) }
}
