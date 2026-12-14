// OWNER: lead (contract). These pin what the Audio contract means. Don't edit; if one is wrong, say so in
// your report. No test ever sends sound to a device.
import Foundation
import Testing
import PhasmaCore
import PhasmaTestSupport
@testable import PhasmaAudio

@Suite struct MixerContract {
    private func render(_ mixer: AudioMixer, from start: Int64, count: Int) -> [[Float]] {
        var left = [Float](repeating: 9, count: count), right = [Float](repeating: 9, count: count)
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                let channels = [l.baseAddress!, r.baseAddress!]
                channels.withUnsafeBufferPointer { mixer.render(from: start, frameCount: count, into: $0) }
            }
        }
        return [left, right]
    }

    @Test func aSpanSoundsInItsRangeAtItsLevel() {
        let asset = UUID()
        let source = MemoryAudioSource(sampleRate: 48_000, channels: [[Float]](repeating: [Float](repeating: 0.5, count: 48_000), count: 2))
        // One second of sound placed from 0.5 s to 1.0 s of the composition, starting 0.25 s into the
        // file, 6 dB down on the left and silent on the right.
        let span = AudioSpan(assetID: asset, range: TimeRange(start: MediaTime(seconds: 0.5), duration: MediaTime(seconds: 0.5)),
                             sourceStart: MediaTime(seconds: 0.25), levels: [AudioLevelPoint(time: MediaTime(seconds: 0.5), left: -6.0206, right: -200)])
        let plan = AudioPlan(sampleRate: 48_000, duration: MediaTime(seconds: 2), spans: [span])
        #expect(plan.assetIDs == [asset])
        let program = AudioProgram(plan: plan, sources: [asset: source])
        #expect(program.sampleRate == 48_000 && program.frameCount == 96_000)
        let mixer = AudioMixer(sampleRate: 48_000, channelCount: 2)
        mixer.setProgram(program)

        let before = render(mixer, from: 23_000, count: 512)
        #expect(before[0].allSatisfy { $0 == 0 } && before[1].allSatisfy { $0 == 0 })
        let during = render(mixer, from: 30_000, count: 512)
        #expect(during[0].allSatisfy { abs($0 - 0.25) < 0.001 })
        #expect(during[1].allSatisfy { $0 == 0 })
        let edge = render(mixer, from: 47_900, count: 512)   // crosses the span's end at frame 48,000
        #expect(abs(edge[0][99] - 0.25) < 0.001 && edge[0][100] == 0)
        let after = render(mixer, from: 60_000, count: 512)
        #expect(after[0].allSatisfy { $0 == 0 })
        #expect(abs((mixer.takePeakLevels().first ?? 0) - 0.25) < 0.001)
        #expect(mixer.takePeakLevels().allSatisfy { $0 == 0 }) // taking resets
    }

    @Test func silenceAndMissingSources() {
        let mixer = AudioMixer()
        mixer.setProgram(AudioProgram())
        #expect(render(mixer, from: 0, count: 256).allSatisfy { $0.allSatisfy { $0 == 0 } })
        let plan = AudioPlan(sampleRate: 48_000, duration: MediaTime(seconds: 1),
                             spans: [AudioSpan(assetID: UUID(), range: TimeRange(start: .zero, duration: MediaTime(seconds: 1)))])
        mixer.setProgram(AudioProgram(plan: plan, sources: [:]))
        #expect(render(mixer, from: 0, count: 256).allSatisfy { $0.allSatisfy { $0 == 0 } })
    }

    @Test func anOutputWithoutADeviceKeepsTime() throws {
        let output = AudioOutput(mixer: AudioMixer(), usesDevice: false)
        #expect(!output.isRunning)
        try output.start(at: MediaTime(seconds: 5))
        #expect(output.isRunning && output.currentTime >= MediaTime(seconds: 5))
        output.stop()
        #expect(!output.isRunning)
        output.volume = 2
        #expect(output.volume == 1)
    }
}
