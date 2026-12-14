import Foundation
import PhasmaCore
import Testing
@testable import PhasmaRender

@Suite struct RenderSubmissionTests {
    // ActivityCounters is process-wide. Run this suite alone for exact deltas.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PHASMA_TEST_SUBMISSIONS"] == "1"))
    func countsActualCommitsThroughWarmUpCacheAndExport() async throws {
        let renderer = try Compositor()
        let idle = ActivityCounters.snapshot()
        try await renderer.warmUp()
        #expect(ActivityCounters.snapshot().since(idle).submissions == 0)

        let layer = RenderFixture.solid(RenderFixture.red, effects: [RenderFixture.invert()])
        let plan = RenderFixture.plan([layer])
        let sources = SourceFrames()
        let cold = try await renderer.measuredRender(plan, sources: sources)
        let first = ActivityCounters.snapshot()
        #expect(first.since(idle)[.renderSubmission] == 1)
        #expect(cold.counts.effects == 1)

        let cached = try await renderer.measuredRender(plan, sources: sources)
        let second = ActivityCounters.snapshot()
        #expect(second.since(first)[.renderSubmission] == 1)
        #expect(cached.counts.effects == 0 && cached.counts.cacheHits == 1)

        let yuv = try await renderer.renderYUV(plan, sources: sources, tenBit: true)
        let exported = ActivityCounters.snapshot()
        #expect(exported.since(second)[.renderSubmission] == 1)

        let color = try await ViewerPixel.read(yuv, uv: SIMD2(0.5, 0.5))
        let inspected = ActivityCounters.snapshot().since(exported)
        #expect(color != nil)
        #expect(inspected[.viewerSubmission] == 1 && inspected[.renderSubmission] == 0)
    }
}
