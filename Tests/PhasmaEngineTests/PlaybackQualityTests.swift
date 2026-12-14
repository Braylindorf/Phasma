import Testing
@testable import PhasmaEngine

struct PlaybackQualityTests {
    @Test func autoLowersShutterBeforeResolution() {
        var quality = PlaybackQuality(blur: true, resolution: .auto)
        for expected in [(8, 1.0), (4, 1.0), (2, 1.0), (2, 0.5), (2, 0.25)] {
            #expect(quality.cap == expected.0 && quality.scale == expected.1)
            for frame in 0..<30 {
                quality.record(onTime: frame < 28, cost: 12, interval: 16)
            }
        }
        for _ in 0..<89 { quality.record(onTime: true, cost: 4, interval: 16) }
        #expect(quality.scale == 0.25)
        quality.record(onTime: true, cost: 4, interval: 16)
        #expect(quality.scale == 0.5)
    }

    @Test func fixedResolutionStaysFixedWhenPreparationIsSustainedOverBudget() {
        var quality = PlaybackQuality(blur: true, resolution: .full)
        for _ in 0..<90 { quality.record(onTime: true, cost: 15, interval: 16) }
        #expect(quality.cap == 2 && quality.scale == 1)
    }
}
