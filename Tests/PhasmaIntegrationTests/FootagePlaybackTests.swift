import CoreVideo
import Darwin
import Foundation
import PhasmaCore
import PhasmaMedia
import PhasmaRender
import PhasmaTestSupport
import Synchronization
import Testing
@testable import PhasmaEngine

@Suite(.serialized)
struct FootagePlaybackTests {
    /// Opt-in timing and memory probe. Functional tests drive a controlled clock instead.
    @Test func releaseProbe() async throws {
        guard let mode = ProcessInfo.processInfo.environment["PHASMA_FOOTAGE_PROBE"] else { return }
        let environment = ProcessInfo.processInfo.environment
        let external = mode == "reference"
        let referencePath = environment["PHASMA_FOOTAGE_REFERENCE"]
        if external && (referencePath.map { FileManager.default.fileExists(atPath: $0) } != true) {
            print("FOOTAGE reference skipped because the clip is unavailable.")
            return
        }
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let uhd = mode.hasPrefix("uhd")
        let rate = FrameRate.fps30
        let sourceRate: FrameRate = switch mode {
        case let value where value.hasPrefix("hd24"): .fps24
        case let value where value.hasPrefix("hd60"): .fps60
        case let value where value.hasPrefix("hd2997"): .fps29_97
        default: .fps30
        }
        let size = uhd ? PixelSize(width: 3840, height: 2160) : .hd1080
        let seconds = external ? (environment["PHASMA_FOOTAGE_SECONDS"].flatMap(Int.init) ?? 36) : 12
        let count = seconds * rate.numerator
        let duration = rate.time(ofFrame: count)
        let fileCount = sourceRate.frameIndex(at: duration) + 1
        let url: URL
        if external, let referencePath {
            url = URL(fileURLWithPath: referencePath)
        } else if uhd || sourceRate == .fps29_97 {
            // MovieWriter sets the media timescale, so fractional-rate samples land exactly on
            // the source grid. TestMedia's default writer timescale rounds some NTSC samples.
            url = directory.appendingPathComponent("plate.mp4")
            let settings = ExportSettings(container: .mp4, videoCodec: uhd ? .hevc10 : .h264, includeAudio: false)
            let writer = try MovieWriter(url: url, settings: settings, size: size, frameRate: sourceRate)
            for index in 0..<fileCount {
                let time = sourceRate.time(ofFrame: index)
                let buffer = try TestMedia.makeFrame(index: index, size: size)
                try await writer.append(VideoFrame(pixelBuffer: buffer, time: time), at: time)
            }
            try await writer.finish(videoEnd: sourceRate.time(ofFrame: fileCount))
        } else {
            url = try TestMedia.makeMovie(in: directory, size: size, frameRate: sourceRate, frameCount: fileCount,
                                          audio: true, keyFrameInterval: 60)
        }

        let services = try EngineServices()
        let asset = try await services.media.importAsset(at: url)
        if uhd { try #require(asset.info.video?.bitDepth == 10) }
        var composition = Composition(name: "Playback probe", size: size, frameRate: rate,
                                      duration: external ? asset.info.duration : duration)
        var layer = Layer.footage(asset, in: composition)
        layer.switches.isAudible = environment["PHASMA_FOOTAGE_NO_AUDIO"] == nil
        composition.layers = [layer]
        composition.workArea = TimeRange(start: .zero, end: min(duration, composition.duration))
        var project = Project()
        project.assets = [asset]
        project.compositions = [composition]
        let preview = PreviewEngine(services: services, usesAudioDevice: false)
        preview.resolution = mode.hasSuffix("-auto") ? .auto : .full
        preview.loops = false
        if !external { try await services.compositor.warmUp() }
        let delivered = Mutex<[Int: (picture: Int?, scale: Double)]>([:])
        let firstFrameAt = Mutex<UInt64?>(nil)
        let frames = preview.observeFrames { frame in
            let index = rate.frameIndex(at: frame.time)
            let picture = external ? nil : TestMedia.frameIndex(in: frame.frame.pixelBuffer)
            firstFrameAt.withLock { if $0 == nil { $0 = DispatchTime.now().uptimeNanoseconds } }
            delivered.withLock { $0[index] = (picture, frame.scale) }
        }
        defer { frames.cancel(); preview.pause() }
        let started = DispatchTime.now().uptimeNanoseconds
        preview.setProject(project, compositionID: composition.id)
        preview.play()

        var purged = false
        var peak: UInt64 = 0
        var ledger = preview.memoryCacheUsage
        let end = ContinuousClock.now + .seconds(seconds + 15)
        var lastWindow = -1
        repeat {
            if mode.hasSuffix("-purge"), !purged, preview.currentTime.seconds >= 4 {
                purged = true
                preview.handleMemoryPressure()
            }
            let footprint = processFootprint()
            if footprint > peak {
                peak = footprint
                ledger = preview.memoryCacheUsage
            }
            if external {
                let window = rate.frameIndex(at: preview.currentTime) / 60
                if window > lastWindow {
                    lastWindow = window
                    let stats = preview.playbackStatistics
                    let work = preview.playbackDiagnostics
                    print("FOOTAGE window \(window), drops \(stats.droppedFrames), prepare \(stats.preparationMilliseconds ?? 0) ms, RAM evictions \(work.previewCacheEvictions), layer evictions \(work.layerCacheEvictions), ledger \(stats.memory)")
                }
            }
            try await Task.sleep(for: .milliseconds(100))
        } while preview.isPlaying && ContinuousClock.now < end
        preview.delivery.sync {}
        #expect(!preview.isPlaying)
        let samples = delivered.withLock { $0 }
        let expected = workFrames(composition).count
        let windows = stride(from: 0, to: expected, by: 60).map { start in
            samples.keys.count(where: { (start..<(start + 60)).contains($0) })
        }
        let incorrect = samples.filter { index, sample in
            !external && sample.picture != sourceRate.frameIndex(at: rate.time(ofFrame: index))
        }.keys.sorted()
        let scales = samples.keys.sorted().compactMap { samples[$0]?.scale }
        let scaleChanges = zip(scales, scales.dropFirst()).count(where: { $0.0 != $0.1 })
        let startup = firstFrameAt.withLock { $0.map { Double($0 - started) / 1e6 } }
        print("FOOTAGE \(mode): \(samples.count)/\(expected), start \(startup ?? 0) ms, 2s windows \(windows), drops \(preview.currentStatus.droppedFrames), scales \(Set(scales)) (\(scaleChanges) changes), incorrect \(incorrect)")
        print("FOOTAGE memory bytes: physical \(peak), preview \(ledger.previewBytes), media \(ledger.mediaBytes), layer \(ledger.layerBytes), pool \(ledger.texturePoolBytes)")
        print("FOOTAGE snapshot: \(preview.playbackStatistics)")
        print("FOOTAGE work: \(preview.playbackDiagnostics), \(services.media.pictureStoreDiagnostics)")
        #expect(incorrect.isEmpty)
        if expected >= 360 { #expect(preview.playbackDiagnostics.previewCacheEvictions > 0) }
        if uhd || sourceRate == .fps60 { #expect(services.media.pictureStoreDiagnostics.decodedEvictions > 0) }
        if purged { #expect(preview.cacheUsageBytes > 0) }
    }

    private func processFootprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { info in
            info.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? info.phys_footprint : 0
    }
}

extension FootagePlaybackTests {
    @Test(arguments: [FrameRate.fps24, .fps30, .fps60])
    func coldPlaybackShowsNumberedFramesAcrossEvictionsAndLoop(sourceRate: FrameRate) async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let size = PixelSize(width: 320, height: 180)
        let url = try TestMedia.makeMovie(in: directory, size: size, frameRate: sourceRate, frameCount: 120,
                                          audio: false, keyFrameInterval: 60)
        let services = try EngineServices()
        let asset = try await services.media.importAsset(at: url)
        let rate = FrameRate.fps30
        var composition = Composition(name: "Numbered footage", size: size, frameRate: rate,
                                      duration: rate.time(ofFrame: 60))
        composition.layers = [.footage(asset, in: composition)]
        composition.workArea = TimeRange(start: rate.time(ofFrame: 10), end: rate.time(ofFrame: 40))
        var project = Project()
        project.assets = [asset]
        project.compositions = [composition]

        let clock = SteppedFootageClock()
        let preview = PreviewEngine(services: services, usesAudioDevice: false, clock: clock)
        // Evict with small, cheap frames. The release probe checks the unmodified budgets at HD/UHD.
        preview.cacheBudgetBytes = 2 << 20
        let shown = Mutex<[(time: MediaTime, index: Int?)]>([])
        let events = FootageEvents(preview, clock: clock) { frame in
            let index = TestMedia.frameIndex(in: frame.frame.pixelBuffer)
            shown.withLock { $0.append((frame.time, index)) }
        }
        defer { events.cancel(); preview.pause() }

        preview.setProject(project, compositionID: composition.id)
        let start = 24
        preview.seek(to: rate.time(ofFrame: start))
        preview.play()
        for sequence in 0..<40 {
            let index = sequence < 16 ? start + sequence : 10 + (sequence - 16)
            let time = rate.time(ofFrame: index)
            if sequence > 0 {
                try await events.step(clock, to: rate.time(ofFrame: start + sequence), showing: index)
            }
            try await events.wait(for: "playback delivery \(sequence + 1) at frame \(index)") {
                preview.playbackStatistics.deliveredFrames == sequence + 1 &&
                    shown.withLock { $0.last?.time == time }
            }
            #expect(shown.withLock { $0.last?.index } == sourceRate.frameIndex(at: time))
        }
        let statistics = preview.playbackStatistics
        #expect(statistics.deliveredFrames == 40)
        #expect(statistics.droppedFrames == 0)
        #expect(statistics.cacheHitFraction != nil)
        #expect(statistics.rangeFrames == 30)
        #expect(statistics.cachedFrames > 0 && statistics.cachedFrames < statistics.rangeFrames)
        #expect(preview.playbackDiagnostics.previewCacheEvictions > 0)
        if sourceRate == .fps24 {
            #expect(preview.playbackDiagnostics.layerCacheEvictions > 0)
            #expect(preview.playbackDiagnostics.layerCacheAdmissions - preview.playbackDiagnostics.layerCacheEvictions <= 4)
        }

        preview.seek(to: rate.time(ofFrame: 31))
        try await events.wait(for: "the seek to frame 31") {
            !preview.isPlaying && shown.withLock { $0.last?.time == rate.time(ofFrame: 31) }
        }
        #expect(shown.withLock { $0.last?.index } == sourceRate.frameIndex(at: rate.time(ofFrame: 31)))
    }

    @Test func loopDeliversAFrameEvictedAfterPreparation() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let rate = FrameRate.fps30
        let url = try TestMedia.makeMovie(in: directory, frameRate: rate, frameCount: 6, audio: false)
        let services = try EngineServices()
        let asset = try await services.media.importAsset(at: url)
        var composition = Composition(name: "Short loop", size: try #require(asset.info.video?.displaySize),
                                      frameRate: rate, duration: rate.time(ofFrame: 6))
        composition.layers = [.footage(asset, in: composition)]
        composition.workArea = TimeRange(start: rate.time(ofFrame: 1), end: rate.time(ofFrame: 4))
        var project = Project()
        project.assets = [asset]
        project.compositions = [composition]

        let clock = SteppedFootageClock()
        let preview = PreviewEngine(services: services, usesAudioDevice: false, clock: clock)
        let shown = Mutex<PreviewFrame?>(nil)
        let events = FootageEvents(preview, clock: clock) { frame in shown.withLock { $0 = frame } }
        defer { events.cancel(); preview.pause() }
        preview.seek(to: rate.time(ofFrame: 3))
        preview.setProject(project, compositionID: composition.id)
        preview.play()

        let wrap = rate.time(ofFrame: 4)
        try await events.wait(for: "the first frame of the loop to prepare") { clock.isPrepared(for: wrap) }
        try #require(preview.cacheStates(in: 1..<2) == [.cached])
        preview.cacheBudgetBytes = 0
        try #require(preview.cacheStates(in: 1..<2) == [.empty])

        try await events.step(clock, to: wrap, showing: 1)
        try await events.wait(for: "the evicted picture to play at the loop boundary") {
            shown.withLock { $0?.time == rate.time(ofFrame: 1) }
        }
        let picture = try #require(shown.withLock { $0?.frame })
        #expect(TestMedia.frameIndex(in: picture.pixelBuffer) == 1)
        #expect(preview.playbackStatistics.droppedFrames == 0)
    }

    @Test func advancingPlateUsesTransientConversionsAndMatchesUncachedPixels() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let services = try EngineServices()
        let url = try TestMedia.makeMovie(in: directory, frameCount: 12, audio: false)
        let plate = try await services.media.importAsset(at: url)
        let stillURL = try TestMedia.makeStill(in: directory)
        let still = try await services.media.importAsset(at: stillURL)
        let size = try #require(plate.info.video?.displaySize)
        let rate = FrameRate.fps30
        var composition = Composition(name: "Plate", size: size, frameRate: rate, duration: rate.time(ofFrame: 16))
        composition.workArea = .zero
        composition.layers = [.footage(plate, in: composition)]
        var project = Project()
        project.assets = [plate, still]
        project.compositions = [composition]
        let preview = PreviewEngine(services: services, usesAudioDevice: false)
        let shown = Mutex<MediaTime?>(nil)
        let events = FootageEvents(preview) { frame in shown.withLock { $0 = frame.time } }
        defer { events.cancel() }
        preview.setProject(project, compositionID: composition.id)
        try await events.wait(for: "the initial preview frame") { shown.withLock { $0 == .zero } }

        for scale in [1.0, 0.5] {
            let time = rate.time(ofFrame: 5)
            let frame = try await preview.frame(at: time, scale: scale)
            let evaluator = services.mediaPlanning(for: project).evaluator(for: project)
            let plan = try #require(evaluator.plan(composition.id, RenderRequest(time: time, scale: scale)))
            let sources = try await services.gather(plan, project: project, access: .exact)
            // A separate compositor with no persistent layer cache is the pixel reference.
            let uncached = try PhasmaRender.Compositor()
            uncached.setLayerCacheBudget(bytes: 0)
            let reference = try await uncached.render(plan, sources: sources.sources)
            #expect(try pixelBytes(frame) == pixelBytes(reference))
            #expect(TestMedia.frameIndex(in: frame.pixelBuffer) == 5)
        }
        #expect(preview.playbackDiagnostics.layerCacheAdmissions == 0)
        #expect(services.compositor.cacheUsage.layerCacheBytes == 0)
        #expect(preview.cacheUsageBytes > 0)

        // Extend the layer beyond the movie. A held source can reuse its converted layer when
        // finishing a different destination frame (here a cache purge simulates a re-render).
        composition.layers[0].outPoint = composition.duration
        project.compositions[0] = composition
        preview.setProject(project, compositionID: composition.id)
        let held = rate.time(ofFrame: 14)
        let first = try await preview.frame(at: held)
        let heldAdmissions = preview.playbackDiagnostics.layerCacheAdmissions
        #expect(heldAdmissions == 1)
        preview.purgeCache()
        let second = try await preview.frame(at: held)
        #expect(try pixelBytes(first) == pixelBytes(second))
        #expect(preview.playbackDiagnostics.layerCacheAdmissions == heldAdmissions)

        composition.layers = [.footage(still, in: composition)]
        project.compositions[0] = composition
        preview.setProject(project, compositionID: composition.id)
        _ = try await preview.frame(at: .zero)
        let stillAdmissions = preview.playbackDiagnostics.layerCacheAdmissions
        #expect(stillAdmissions > heldAdmissions)
        preview.purgeCache()
        _ = try await preview.frame(at: rate.time(ofFrame: 1))
        #expect(preview.playbackDiagnostics.layerCacheAdmissions == stillAdmissions)
    }

    private func pixelBytes(_ video: VideoFrame) throws -> Data {
        let picture = video.pixelBuffer
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(picture))
        let stride = CVPixelBufferGetBytesPerRow(picture)
        var result = Data()
        for row in 0..<video.size.height {
            result.append(base.advanced(by: row * stride).assumingMemoryBound(to: UInt8.self), count: video.size.width * 4)
        }
        return result
    }
}

private final class SteppedFootageClock: PreviewClock {
    private let current = Mutex(MediaTime.zero)
    private let prepared = Mutex((deadlines: Set<MediaTime>(), wake: AsyncStream<Void>.Continuation?.none))
    private let changes = AsyncStream<MediaTime>.makeStream(bufferingPolicy: .bufferingNewest(1))

    var time: MediaTime { current.withLock { $0 } }
    func start(at time: MediaTime) { advance(to: time) }
    func advance(to time: MediaTime) {
        current.withLock { $0 = time }
        changes.continuation.yield(time)
    }
    func stop() {}

    func didPrepareFrame(for deadline: MediaTime) {
        let wake = prepared.withLock {
            $0.deadlines.insert(deadline)
            return $0.wake
        }
        wake?.yield()
    }

    func isPrepared(for deadline: MediaTime) -> Bool { prepared.withLock { $0.deadlines.contains(deadline) } }

    func signalPreparations(to wake: AsyncStream<Void>.Continuation) { prepared.withLock { $0.wake = wake } }

    func wait(until time: MediaTime) async throws {
        if self.time < time {
            for await value in changes.stream where value >= time { break }
        }
        try Task.checkCancellation()
    }
}

private struct FootageEvents {
    private let preview: PreviewEngine
    private let frames: EngineObservation
    private let status: EngineObservation
    private let events = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))

    init(_ preview: PreviewEngine, clock: SteppedFootageClock? = nil,
         onFrame: @escaping @Sendable (PreviewFrame) -> Void = { _ in }) {
        self.preview = preview
        let wake = events.continuation
        frames = preview.observeFrames { frame in
            onFrame(frame)
            wake.yield()
        }
        status = preview.observeStatus { _ in wake.yield() }
        clock?.signalPreparations(to: wake)
    }

    func cancel() {
        frames.cancel()
        status.cancel()
        events.continuation.finish()
    }

    func step(_ clock: SteppedFootageClock, to deadline: MediaTime, showing index: Int) async throws {
        // The transport can show a look-ahead picture after the RAM cache evicts it.
        // The deadline identifies the look-ahead slot even when a frame index repeats.
        try await wait(for: "frame \(index) to prepare for deadline \(deadline.ticks) ticks", detail: {
            "Clock \(clock.time.ticks) ticks, frame \(index) cache \(preview.cacheStates(in: index..<(index + 1)))."
        }) {
            clock.isPrepared(for: deadline)
        }
        clock.advance(to: deadline)
    }

    func wait(for expected: String, timeout: Duration = .seconds(20), detail: () -> String = { "" },
              until condition: () -> Bool) async throws {
        if condition() { return }
        let deadline = ContinuousClock.now + timeout
        let watchdog = Task { [wake = events.continuation] in
            try await Task.sleep(until: deadline, clock: .continuous)
            wake.finish()
        }
        defer { watchdog.cancel() }
        for await _ in events.stream {
            if condition() { return }
        }
        try Task.checkCancellation()
        let statistics = preview.playbackStatistics
        let status = preview.currentStatus
        throw PhasmaError("Timed out waiting for \(expected). Playhead \(preview.currentTime.ticks) ticks, " +
                          "playing \(status.isPlaying), caching \(status.isCaching), delivered \(statistics.deliveredFrames), " +
                          "drops \(status.droppedFrames), cached \(statistics.cachedFrames)/\(statistics.rangeFrames), " +
                          "diagnostics \(status.diagnostics). \(detail())")
    }
}

extension FootagePlaybackTests {
    @Test func playingTransportRefillsAfterMemoryPressure() async throws {
        let services = try EngineServices()
        let clock = SteppedFootageClock()
        let preview = PreviewEngine(services: services, usesAudioDevice: false, clock: clock)
        let events = FootageEvents(preview, clock: clock)
        defer { events.cancel(); preview.pause() }
        let rate = FrameRate.fps30
        var composition = Composition(name: "Plate under pressure", size: PixelSize(width: 32, height: 32),
                                      frameRate: rate, duration: rate.time(ofFrame: 12))
        var solid = Layer.solid(name: "Tile", color: .white, size: PixelSize(width: 8, height: 8), in: composition)
        solid.transform.position.keyframes = [
            Keyframe(time: .zero, value: .vec2(Vec2(4, 4))),
            Keyframe(time: composition.duration, value: .vec2(Vec2(28, 28))),
        ]
        composition.layers = [solid]
        var project = Project()
        project.compositions = [composition]
        preview.setProject(project, compositionID: composition.id)
        preview.play()
        try await events.wait(for: "the first delivery and both prepared look-ahead frames") {
            preview.playbackStatistics.deliveredFrames == 1 && (1..<3).allSatisfy {
                clock.isPrepared(for: rate.time(ofFrame: $0))
            }
        }
        try #require(preview.cacheStates(in: 1..<3) == [.cached, .cached])

        preview.handleMemoryPressure()
        #expect(preview.cacheUsageBytes == 0)
        #expect(preview.playbackDiagnostics.previewCachePurges == 1)
        clock.advance(to: rate.time(ofFrame: 1))
        try await events.wait(for: "frame 3 to refill after memory pressure") {
            preview.cacheStates(in: 3..<4) == [.cached]
        }
        #expect(preview.isPlaying)
        #expect(preview.playbackStatistics.cachedFrames > 0)
    }
}
