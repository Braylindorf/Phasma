import Foundation
import PhasmaAudio
import PhasmaCore
import PhasmaEval
import PhasmaTestSupport
import Testing
@testable import PhasmaEngine

@Suite struct NestedAudioTests {
    @Test func nestedSlowReverseSoundMixesAtComputedPositionsAndLevels() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let services = try EngineServices()
        let rate = 48_000.0
        let frequency = 157.0
        let tone = try TestMedia.makeTone(in: directory, seconds: 1, frequency: frequency, sampleRate: rate)
        let asset = try await services.media.importAsset(at: tone)

        let second = MediaTime(seconds: 1)
        var child = Composition(name: "Reverse the Tone", duration: second)
        var sound = Layer.footage(asset, in: child)
        sound.stretch = -100
        sound.audioLevels = AnimatedProperty(.vec2(.zero), keyframes: [
            Keyframe(time: .zero, value: .vec2(Vec2(0, -6))),
            Keyframe(time: second, value: .vec2(Vec2(-12, -16))),
        ])
        child.layers = [sound]
        var root = Composition(name: "Stretch the Precomposition", duration: MediaTime(seconds: 2))
        var nested = Layer.precomp(child, in: root)
        nested.stretch = 200
        nested.outPoint = root.duration
        nested.audioLevels = .vec2(-4, -2)
        root.layers = [nested]
        var project = Project()
        project.assets = [asset]
        project.compositions = [root, child]

        let plan = Evaluator(project: project).audioPlan(for: root.id)
        #expect(plan.spans.count == 1)
        #expect(plan.spans.first?.rate == -0.5)
        let program = try await services.makeAudioProgram(plan, project: project, progressive: false)
        let mixer = AudioMixer(sampleRate: rate)
        mixer.setProgram(program)
        let firstSample: Int64 = 9000
        var left = [Float](repeating: 0, count: 4096), right = left
        try left.withUnsafeMutableBufferPointer { lhs in
            try right.withUnsafeMutableBufferPointer { rhs in
                let pointers = try [#require(lhs.baseAddress), #require(rhs.baseAddress)]
                pointers.withUnsafeBufferPointer { mixer.render(from: firstSample, frameCount: lhs.count, into: $0) }
            }
        }
        var error: Double = 0
        for index in left.indices {
            let time = Double(firstSample + Int64(index)) / rate
            let childTime = time / 2
            let source = 0.25 * sin((1 - childTime) * frequency * 2 * .pi)
            let expectedLeft = source * pow(10, (-4 - childTime * 12) / 20)
            let expectedRight = source * pow(10, (-8 - childTime * 10) / 20)
            error = max(error, abs(Double(left[index]) - expectedLeft), abs(Double(right[index]) - expectedRight))
        }
        #expect(error < 0.002)
    }
}
