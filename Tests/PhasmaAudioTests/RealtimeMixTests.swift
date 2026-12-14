import Foundation
import PhasmaAudio
import PhasmaCore
import Testing

@Suite struct RealtimeMixTests {
    private let rate = 48_000.0
    private func time(_ sample: Int64) -> MediaTime { MediaTime(sample: sample, sampleRate: rate) }

    @Test func ratesAndDecibelRampsAreSampleAccurate() {
        let id = UUID()
        let source = MemoryAudioSource(sampleRate: rate, channels: [(0..<200).map { Float($0) / 200 }])
        let fourSamples = TimeRange(start: .zero, end: time(4))
        let reverse = AudioSpan(assetID: id, range: fourSamples, sourceStart: time(100), rate: -1,
                                levels: [AudioLevelPoint(time: .zero, left: 0, right: 0),
                                         AudioLevelPoint(time: time(4), left: -20, right: -40)])
        let stretch = AudioSpan(assetID: id, range: TimeRange(start: time(4), end: time(8)), sourceStart: time(100), rate: 0.5)
        let mixer = AudioMixer()
        mixer.setProgram(AudioProgram(plan: AudioPlan(duration: time(8), spans: [reverse, stretch]), sources: [id: source]))
        let samples = render(mixer, start: 0, count: 8)
        for frame in 0..<4 {
            #expect(abs(samples[0][frame] - Float(100 - frame) / 200 * pow(10, -Float(frame) / 4)) < 0.0001)
            #expect(abs(samples[1][frame] - Float(100 - frame) / 200 * pow(10, -Float(frame) / 2)) < 0.0001)
            #expect(abs(samples[0][4 + frame] - (100 + Float(frame) / 2) / 200) < 0.0001)
        }
    }

    @Test func sumsWithoutClippingAndPeaksMeasureTheMix() {
        let id = UUID()
        let source = MemoryAudioSource(sampleRate: rate, channels: [[Float](repeating: 0.75, count: 16)])
        let span = AudioSpan(assetID: id, range: TimeRange(start: .zero, end: time(16)))
        let mixer = AudioMixer()
        mixer.setProgram(AudioProgram(plan: AudioPlan(duration: time(16), spans: [span, span]), sources: [id: source]))
        let samples = render(mixer, start: -2, count: 6)
        #expect(samples[0] == [0, 0, 1.5, 1.5, 1.5, 1.5])
        #expect(mixer.takePeakLevels() == [1.5, 1.5])
    }

    @Test func swapsRampAndLoopingUsesTheHalfOpenSampleRange() {
        let id = UUID()
        let source = MemoryAudioSource(sampleRate: rate, channels: [[Float](repeating: 1, count: 1024)])
        let span = AudioSpan(assetID: id, range: TimeRange(start: time(2), end: time(4)))
        let mixer = AudioMixer()
        mixer.setProgram(AudioProgram(plan: AudioPlan(duration: time(1024), spans: [span]), sources: [id: source]))
        mixer.setPlaybackLoop(TimeRange(start: time(1), end: time(4)))
        #expect(render(mixer, start: 1, count: 7)[0] == [0, 1, 1, 0, 1, 1, 0])
        mixer.setPlaybackLoop(nil)
        let full = AudioSpan(assetID: id, range: TimeRange(start: .zero, end: time(1024)))
        mixer.setProgram(AudioProgram(plan: AudioPlan(duration: time(1024), spans: [full]), sources: [id: source]))
        #expect(render(mixer, start: 30, count: 16)[0].allSatisfy { $0 == 1 })
        mixer.setProgram(AudioProgram())
        let fade = render(mixer, start: 46, count: 256)[0]
        #expect(fade[0] > 0.99 && fade[191] == 0 && fade[255] == 0)
    }
}

func render(_ mixer: AudioMixer, start: Int64, count: Int) -> [[Float]] {
    var left = [Float](repeating: 0, count: count), right = left
    left.withUnsafeMutableBufferPointer { left in
        right.withUnsafeMutableBufferPointer { right in
            guard let l = left.baseAddress, let r = right.baseAddress else { return }
            [l, r].withUnsafeBufferPointer { mixer.render(from: start, frameCount: count, into: $0) }
        }
    }
    return [left, right]
}
