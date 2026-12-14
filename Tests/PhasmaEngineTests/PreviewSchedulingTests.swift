import CoreVideo
import Foundation
import PhasmaAudio
import PhasmaCore
import PhasmaMedia
import PhasmaTestSupport
import Synchronization
import Testing
@testable import PhasmaEngine

private final class ManualPreviewClock: PreviewClock {
    private let now = Mutex(MediaTime.zero)
    let deadlines = Mailbox<MediaTime>()
    private let changes = Mailbox<MediaTime>()

    var time: MediaTime { now.withLock { $0 } }

    func start(at time: MediaTime) { now.withLock { $0 = time } }
    func stop() {}

    func wait(until time: MediaTime) async throws {
        deadlines.send(time)
        if self.time < time { _ = await changes.first { $0 >= time } }
        try Task.checkCancellation()
    }

    func advance(to time: MediaTime) {
        now.withLock { $0 = time }
        changes.send(time)
    }
}

@Suite struct PreviewSchedulingTests {
    @Test func quiescenceWaitsForPreviewAndAnalysis() async throws {
        var (project, id) = movingSquareProject()
        project.compositions[0].workArea = .zero
        let services = try EngineServices()
        let started = Mailbox<Bool>()
        let release = Mailbox<Bool>()
        let preview = PreviewEngine(services: services, usesAudioDevice: false, clock: nil) { plan in
            started.send(true)
            _ = await release.first { $0 }
            return try await services.compositor.render(plan, sources: SourceFrames())
        }
        preview.setProject(project, compositionID: id)
        _ = await started.first { $0 }
        #expect(await preview.waitUntilQuiescent(timeout: .zero) == false)
        release.send(true)
        #expect(await preview.waitUntilQuiescent(timeout: .seconds(3)))

        let analysis = Task {
            try await services.analysis.run {
                started.send(true)
                _ = await release.first { $0 }
            }
        }
        _ = await started.first { $0 }
        #expect(await services.waitUntilQuiescent(timeout: .zero) == false)
        release.send(true)
        try await analysis.value
        #expect(await services.waitUntilQuiescent(timeout: .seconds(3)))
    }

    @Test func freshAndCachedRendersMatchAcrossEditsAndScales() async throws {
        var (project, id) = movingSquareProject()
        // Disable idle filling so each requested hit is attributable to this test.
        project.compositions[0].workArea = .zero
        let services = try EngineServices()
        let engine = PreviewEngine(services: services, usesAudioDevice: false)
        let fresh = PreviewEngine(services: services, usesAudioDevice: false)
        fresh.cacheBudgetBytes = 0
        var generator: UInt64 = 17
        for edit in 0..<6 {
            let before = project
            project.compositions[0].layers[0].transform.opacity = .number(Double(100 - edit * 11))
            let change = ChangeSet(from: before, to: project)
            engine.setProject(project, compositionID: id, changes: change)
            fresh.setProject(project, compositionID: id, changes: change)
            for step in 0..<7 {
                generator = generator &* 6_364_136_223_846_793_005 &+ 1
                let index = Int((generator >> 32) % 60)
                let time = FrameRate.fps30.time(ofFrame: index)
                let scale = step.isMultiple(of: 2) ? 1.0 : 0.5
                let rendered = try await engine.frame(at: time, scale: scale)
                let hit = try await engine.frame(at: time, scale: scale)
                let uncached = try await fresh.frame(at: time, scale: scale)
                #expect(rendered.pixelBuffer === hit.pixelBuffer)
                #expect(hit.time == time)
                #expect(try bytes(hit) == bytes(uncached))
            }
        }
    }

    @Test func cacheDeduplicatesSurfacesEvictsAndPurges() async throws {
        var (project, id) = movingSquareProject()
        project.compositions[0].workArea = .zero
        let engine = PreviewEngine(services: try EngineServices(), usesAudioDevice: false)
        let shown = Mailbox<PreviewFrame>()
        let observation = engine.observeFrames { shown.send($0) }
        engine.setProject(project, compositionID: id)
        _ = await shown.first { _ in true }
        observation.cancel()
        let rate = FrameRate.fps30
        let first = try await engine.frame(at: rate.time(ofFrame: 30))
        let oneFrame = engine.cacheUsageBytes
        #expect(oneFrame > 0)
        let second = try await engine.frame(at: rate.time(ofFrame: 31))
        #expect(first.pixelBuffer === second.pixelBuffer)
        #expect(second.time == rate.time(ofFrame: 31))
        #expect(engine.cacheUsageBytes == oneFrame)
        engine.cacheBudgetBytes = 1
        #expect(engine.cacheUsageBytes == 0)
        #expect(engine.cacheStates(in: 30..<32) == [.empty, .empty])
        engine.cacheBudgetBytes = oneFrame
        _ = try await engine.frame(at: rate.time(ofFrame: 15))
        #expect(engine.cacheStates(in: 15..<16) == [.cached])
        engine.handleMemoryPressure()
        #expect(engine.cacheUsageBytes == 0)
        #expect(engine.cacheStates(in: 15..<16) == [.empty])
    }

    @Test func pendingRenderDoesNotPresentAfterNewSeek() async throws {
        var (project, id) = movingSquareProject()
        project.compositions[0].workArea = .zero
        let services = try EngineServices()
        let started = Mailbox<MediaTime>()
        let release = Mailbox<Bool>()
        let blocked = Mutex(false)
        let engine = PreviewEngine(services: services, usesAudioDevice: false, clock: nil) { plan in
            if plan.time == .zero, blocked.withLock({ value in
                defer { value = true }
                return !value
            }) {
                started.send(.zero)
                _ = await release.first { $0 }
            }
            return try await services.compositor.render(plan, sources: SourceFrames())
        }
        let frames = Mailbox<PreviewFrame>()
        let observation = engine.observeFrames { frames.send($0) }
        engine.setProject(project, compositionID: id)
        #expect(await started.first { _ in true } == .zero)
        let rate = FrameRate.fps30
        engine.seek(to: rate.time(ofFrame: 10))
        let target = rate.time(ofFrame: 20)
        engine.seek(to: target)
        release.send(true)
        #expect(await frames.first { _ in true }?.time == target)
        observation.cancel()
    }

    @Test func modifiedFramesAreUnverifiedUntilTheNewPlanMatches() async throws {
        var (project, id) = movingSquareProject()
        project.compositions[0].workArea = .zero
        let services = try EngineServices()
        let block = Mutex(false)
        let entered = Mailbox<Bool>(), release = Mailbox<Bool>()
        let engine = PreviewEngine(services: services, usesAudioDevice: false, clock: nil) { plan in
            if block.withLock({ $0 }), plan.time == .zero {
                entered.send(true)
                _ = await release.first { $0 }
            }
            return try await services.compositor.render(plan, sources: SourceFrames())
        }
        let frames = Mailbox<PreviewFrame>(), states = Mailbox<PreviewStatus>()
        let frameObservation = engine.observeFrames { frames.send($0) }
        let statusObservation = engine.observeStatus { states.send($0) }
        engine.setProject(project, compositionID: id)
        _ = await frames.first { $0.time == .zero }
        let unchangedTime = FrameRate.fps30.time(ofFrame: 45)
        let before = try await engine.frame(at: unchangedTime)
        let old = project
        project.compositions[0].layers[0].transform.position.keyframes[0].value = .vec2(Vec2(35, 30))
        // Core's change set is precise: a key at 0 s reaches only as far as the next key at 1 s, so
        // it rightly leaves the frame at 1.5 s alone. Tell the engine "anything may have changed"
        // to exercise the unverified state.
        #expect(!ChangeSet(from: old, to: project).mayAffect(id, at: unchangedTime))
        #expect(ChangeSet(from: old, to: project).mayAffect(id, at: FrameRate.fps30.time(ofFrame: 10)))
        block.withLock { $0 = true }
        engine.setProject(project, compositionID: id, changes: .everything)
        _ = await entered.first { $0 }
        #expect(engine.cacheStates(in: 45..<46) == [.unverified])
        release.send(true)
        _ = await states.first { _ in engine.cacheStates(in: 45..<46) == [.cached] }
        let rekeyed = try await engine.frame(at: unchangedTime)
        #expect(rekeyed.pixelBuffer === before.pixelBuffer)
        frameObservation.cancel()
        statusObservation.cancel()
    }

    @Test func ramPlaybackShowsEachNumberedPictureAtItsClockBoundary() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let services = try EngineServices()
        let url = try TestMedia.makeMovie(in: directory, size: PixelSize(width: 128, height: 72),
                                          frameCount: 5, audio: false)
        let asset = try await services.media.importAsset(at: url)
        var composition = Composition(name: "Playback", size: PixelSize(width: 128, height: 72),
                                      frameRate: .fps30, duration: FrameRate.fps30.time(ofFrame: 5))
        composition.layers = [Layer.footage(asset, in: composition)]
        var project = Project()
        project.assets = [asset]
        project.compositions = [composition]
        let clock = ManualPreviewClock()
        let engine = PreviewEngine(services: services, usesAudioDevice: false, clock: clock)
        engine.loops = false
        let frames = Mailbox<PreviewFrame>(), status = Mailbox<PreviewStatus>()
        let frameObservation = engine.observeFrames { frames.send($0) }
        let stateObservation = engine.observeStatus { status.send($0) }
        engine.setProject(project, compositionID: composition.id)
        engine.cacheAndPlay()
        // Drive the fake presentation clock from the sample index of an offline-mixed click.
        let clickAt = composition.frameRate.time(ofFrame: 2).sampleIndex(at: 48_000)
        var samples = [Float](repeating: 0, count: 8000)
        samples[Int(clickAt)] = 1
        let clip = UUID()
        let audio = MemoryAudioSource(sampleRate: 48_000, channels: [samples])
        let mixer = AudioMixer(channelCount: 1)
        let duration = composition.duration
        let span = AudioSpan(assetID: clip, range: TimeRange(start: .zero, duration: duration))
        mixer.setProgram(AudioProgram(plan: AudioPlan(duration: duration, spans: [span]), sources: [clip: audio]))
        samples.withUnsafeMutableBufferPointer { buffer in
            if let base = buffer.baseAddress {
                [base].withUnsafeBufferPointer { mixer.render(from: 0, frameCount: buffer.count, into: $0) }
            }
        }
        let click = try #require(samples.firstIndex(of: 1))
        #expect(Int64(click) == clickAt)
        let clickTime = MediaTime(sample: Int64(click), sampleRate: 48_000)
        for index in 0..<5 {
            let time = composition.frameRate.time(ofFrame: index)
            if index > 0 {
                let deadline = try #require(await clock.deadlines.first { _ in true })
                #expect(deadline == time)
                clock.advance(to: index == 2 ? clickTime : time)
            }
            let picture = try #require(await frames.first { $0.time == time })
            #expect(abs((clock.time - picture.time).ticks) <= composition.frameRate.frameDuration.ticks / 2)
            #expect(TestMedia.frameIndex(in: try ContractSupport.bgra(picture.frame)) == index)
        }
        let end = try #require(await clock.deadlines.first { _ in true })
        clock.advance(to: end)
        let lastFrame = composition.frameRate.time(ofFrame: 4)
        _ = await status.first { !$0.isPlaying && !$0.isCaching && engine.currentTime == lastFrame }
        let stats = engine.playbackStatistics
        #expect(stats.deliveredFrames == 5)
        #expect(stats.droppedFrames == 0)
        #expect(stats.cacheHitFraction == 1)
        #expect(stats.cachedFrames == 5)
        #expect(stats.rangeFrames == 5)
        #expect(stats.preparationMilliseconds == nil)
        #expect(engine.cacheStates(in: 0..<5).allSatisfy { $0 == .cached })
        #expect(await engine.waitUntilQuiescent(timeout: .seconds(3)))
        let idle = engine.playbackStatistics
        #expect(idle.deliveredFrames == stats.deliveredFrames)
        #expect(idle.droppedFrames == stats.droppedFrames)
        #expect(idle.deliveredFramesPerSecond == stats.deliveredFramesPerSecond)
        #expect(idle.cacheHitFraction == stats.cacheHitFraction)

        engine.play()
        // The first frame may already have been sent by the transport, but never the old totals.
        let restarted = engine.playbackStatistics
        #expect(restarted.deliveredFrames <= 1)
        #expect(restarted.deliveredFramesPerSecond == nil)
        #expect(restarted.droppedFrames == 0)
        engine.pause()
        clock.advance(to: end)
        frameObservation.cancel()
        stateObservation.cancel()
    }

    @Test func playbackDropsAFrameWhenTheClockHasPassedItsWindow() async throws {
        var (project, id) = movingSquareProject()
        let rate = FrameRate.fps30
        project.compositions[0].workArea = TimeRange(start: .zero, end: rate.time(ofFrame: 4))
        let clock = ManualPreviewClock()
        let engine = PreviewEngine(services: try EngineServices(), usesAudioDevice: false, clock: clock)
        engine.loops = false
        let frames = Mailbox<PreviewFrame>(), status = Mailbox<PreviewStatus>()
        let frameObservation = engine.observeFrames { frames.send($0) }
        let stateObservation = engine.observeStatus { status.send($0) }
        engine.setProject(project, compositionID: id)
        engine.cacheAndPlay()
        _ = await clock.deadlines.first { $0 == rate.time(ofFrame: 1) }
        clock.advance(to: rate.time(ofFrame: 2))
        _ = await status.first { $0.droppedFrames == 1 }
        let firstAfterDrop = await frames.first { $0.time > .zero }
        #expect(firstAfterDrop?.time == rate.time(ofFrame: 2))
        #expect(engine.playbackStatistics.droppedFrames == 1)
        #expect(engine.playbackStatistics.deliveredFrames == 2)
        engine.pause()
        frameObservation.cancel()
        stateObservation.cancel()
    }

    private func bytes(_ frame: VideoFrame) throws -> Data {
        let buffer = try ContractSupport.bgra(frame)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        var data = Data()
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        for row in 0..<frame.size.height {
            data.append(base.advanced(by: row * stride).assumingMemoryBound(to: UInt8.self), count: frame.size.width * 4)
        }
        return data
    }
}

extension PreviewSchedulingTests {
    @Test func dragEditsPresentADraftThenRefineWhenSettled() async throws {
        var (project, id) = movingSquareProject()
        project.compositions[0].workArea = .zero
        let services = try EngineServices()
        let settle = Mailbox<Bool>()
        let engine = PreviewEngine(services: services, usesAudioDevice: false, clock: nil, settle: {
            _ = await settle.first { $0 }
        })
        engine.resolution = .auto
        let frames = Mailbox<PreviewFrame>()
        let observation = engine.observeFrames { frames.send($0) }
        engine.setProject(project, compositionID: id)
        _ = await frames.first { !$0.isDraft }
        let original = project
        project.compositions[0].layers[0].transform.position = .vec2(90, 40)
        engine.setProject(project, compositionID: id, changes: ChangeSet(from: original, to: project), intent: .interactive)
        let draft = try #require(await frames.first { $0.isDraft })
        #expect([0.5, 0.25].contains(draft.scale))
        #expect(draft.frame.size == draft.compositionSize.scaled(by: draft.scale))
        settle.send(true)
        let exact = try #require(await frames.first { !$0.isDraft })
        #expect(exact.scale == 1 && exact.time == draft.time)
        #expect(engine.cacheStates(in: 0..<1) == [.cached])
        observation.cancel()
    }
}

extension PreviewSchedulingTests {
    @Test func previewsEntireCompositionWithoutEditingTheWorkArea() async throws {
        var (project, id) = movingSquareProject()
        let rate = FrameRate.fps30
        let work = TimeRange(start: rate.time(ofFrame: 1), end: rate.time(ofFrame: 3))
        project.compositions[0].workArea = work
        let clock = ManualPreviewClock()
        let engine = PreviewEngine(services: try EngineServices(), usesAudioDevice: false, clock: clock)
        engine.cacheBudgetBytes = 0
        engine.previewsEntireComposition = true
        engine.setProject(project, compositionID: id)
        #expect(engine.evaluator.project.composition(id)?.workArea == work)

        let shows = Mailbox<PreviewFrame>()
        let observation = engine.observeFrames { [weak engine] frame in
            if engine?.isPlaying == true { shows.send(frame) }
        }
        defer { observation.cancel(); engine.pause(); clock.advance(to: MediaTime(ticks: .max)) }
        engine.play()
        let first = try #require(await shows.first { _ in true })
        #expect(first.time == .zero)
        let next = try #require(await clock.deadlines.first { _ in true })
        #expect(next == rate.time(ofFrame: 1))
    }

    @Test func previewsSharingServicesDivideTheSameMemoryBudget() throws {
        let services = try EngineServices()
        let first = PreviewEngine(services: services, usesAudioDevice: false)
        let reserve = first.lock.withLock { first.cache.budget }
        let second = PreviewEngine(services: services, usesAudioDevice: false)
        #expect(first.lock.withLock { first.cache.budget } == reserve / 2)
        #expect(second.lock.withLock { second.cache.budget } == reserve / 2)
        first.cacheBudgetBytes = .max
        let actual = first.lock.withLock { first.cache.budget }
        #expect(actual > reserve && actual < .max)
        #expect(second.lock.withLock { second.cache.budget } == reserve / 2)
    }
}

extension PreviewSchedulingTests {
    @Test func nearbyDraftNeverBecomesAnExactCacheEntry() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let services = try EngineServices()
        let url = try TestMedia.makeMovie(in: directory, frameCount: 30, audio: false, keyFrameInterval: 15)
        let asset = try await services.media.importAsset(at: url)
        let size = try #require(asset.info.video?.displaySize)
        var comp = Composition(name: "Numbered Footage", size: size, duration: MediaTime(seconds: 1))
        comp.layers = [.footage(asset, in: comp)]
        comp.workArea = .zero
        var project = Project()
        project.assets = [asset]
        project.compositions = [comp]
        let engine = PreviewEngine(services: services, usesAudioDevice: false, clock: nil, settle: {
            try await Task.sleep(for: .seconds(60))
        })
        let shown = Mailbox<PreviewFrame>()
        let observer = engine.observeFrames { shown.send($0) }
        defer { observer.cancel() }
        engine.setProject(project, compositionID: comp.id)
        _ = try #require(await shown.first { !$0.isDraft && $0.time == .zero })
        let index = 23
        let target = comp.frameRate.time(ofFrame: index)
        engine.seek(to: target, intent: .interactive)
        let draft = try #require(await shown.first { $0.isDraft && $0.time == target })
        #expect(TestMedia.frameIndex(in: try ContractSupport.bgra(draft.frame)) == 0)
        #expect(engine.cacheStates(in: index..<(index + 1)) == [.empty])
        engine.seek(to: target, intent: .preview)
        let exact = try #require(await shown.first { !$0.isDraft && $0.time == target })
        #expect(TestMedia.frameIndex(in: try ContractSupport.bgra(exact.frame)) == index)
        let cached = try await engine.frame(at: target)
        #expect(cached.pixelBuffer === exact.frame.pixelBuffer)
    }
}

extension PreviewSchedulingTests {
    @Test func rollingPlaybackStatisticsUseMonotonicCadence() throws {
        var collection = PlaybackStatisticsCollection()
        var statistics = PlaybackStatistics()
        let interval: UInt64 = 33_366_667
        collection.recordPreparation(at: 0, milliseconds: 100)
        for index in 0..<30 {
            collection.recordDelivery(at: UInt64(index) * interval, hit: index.isMultiple(of: 2), scale: 0.5)
        }
        collection.read(at: 29 * interval, into: &statistics)
        #expect(statistics.deliveredFramesPerSecond == nil)
        #expect(statistics.preparationMilliseconds == 100)
        collection.recordPreparation(at: 29 * interval, milliseconds: 4)
        collection.recordPreparation(at: 30 * interval, milliseconds: 6)
        collection.recordDelivery(at: 30 * interval, hit: true, scale: 0.5)
        statistics = PlaybackStatistics()
        collection.read(at: 30 * interval, into: &statistics)
        #expect(abs(try #require(statistics.deliveredFramesPerSecond) - FrameRate.fps29_97.fps) < 0.0001)
        #expect(statistics.cacheHitFraction == 16.0 / 31)
        #expect(statistics.deliveredFrames == 31)
        #expect(statistics.deliveredScale == 0.5)
        #expect(statistics.preparationMilliseconds == 5)

        // A stalled playback ages out. A stopped playback keeps its last snapshot.
        var stalled = PlaybackStatistics()
        collection.read(at: 2_500_000_000, into: &stalled)
        #expect(stalled.deliveredFramesPerSecond == 0)
        #expect(stalled.preparationMilliseconds == nil)
        collection.finish(at: 30 * interval)
        var stopped = PlaybackStatistics()
        collection.read(at: 2_500_000_000, into: &stopped)
        #expect(stopped == statistics)
    }
}
