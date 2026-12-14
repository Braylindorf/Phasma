@preconcurrency import AVFoundation
import CoreVideo
import Foundation
import ImageIO
import PhasmaMedia
import UniformTypeIdentifiers
import PhasmaAudio
import PhasmaCore
import PhasmaEval
import PhasmaTestSupport
import Synchronization
import Testing
@testable import PhasmaEngine
@testable import PhasmaRender

@Suite struct ReferenceChecks {
    @Test func movingOneTitleReusesEveryLayerPictureAndMatchesUncached() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let services = try EngineServices()
        let reference = try await ReferenceComposition.make(.m1, in: directory, services: services)
        #expect(reference.composition.layers.filter(\.switches.isVisible).count == 48)
        let result = try await SignatureEdit.run(reference, services: services)
        #expect(result.pixelsMatch)
        #expect(result.pixelsMoved)
        #expect(result.newSources == 0)
        #expect(result.rasterized == 0)
        #expect(result.filtered == 0)
        #expect(result.adjustments == 0)
        #expect(result.metrics["other_text_shaped"] == Double(result.otherTextShaped))
    }

    @Test func uhdReferenceRendersRealKeyedFootageAtBothSizes() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let services = try EngineServices()
        let reference = try await ReferenceComposition.make(.m2, in: directory, services: services)
        let project = reference.project
        let id = reference.composition.id
        let engine = PreviewEngine(services: services, usesAudioDevice: false)
        engine.cacheBudgetBytes = 0
        engine.setProject(project, compositionID: id)
        let time = FrameRate.fps30.time(ofFrame: 107)
        let full = try await engine.frame(at: time)
        let half = try await engine.frame(at: time, scale: 0.5)
        #expect(full.size == .uhd4K && half.size == .hd1080)
        let evaluator = services.mediaPlanning(for: project).evaluator(for: project)
        let plan = try #require(evaluator.plan(id, RenderRequest(time: time, scale: 0.5)))
        let sources = try await services.gather(plan, project: project, access: .exact)
        #expect(plan.diagnostics.isEmpty && sources.missing.isEmpty)
        #expect(plan.mediaRequests.count == 2)
        #expect(sources.sources.frames.values.contains { $0.pixelFormat == PixelFormats.yuv10 })
        var backdrop = project
        backdrop.updateComposition(id) { $0.layers.removeAll { !$0.effects.isEmpty } }
        engine.setProject(backdrop, compositionID: id, changes: ChangeSet(from: project, to: backdrop))
        let plate = try await engine.frame(at: time, scale: 0.5)
        #expect(try pictureBytes(plate) != pictureBytes(half))
        try saveReferencePicture(half, name: "M2")
    }

    @Test func randomlyEditedReferenceAndRelinkedCopyMatchFreshRenders() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let services = try EngineServices()
        let reference = try await ReferenceComposition.make(.m1, in: directory, services: services)
        let comp = reference.composition
        let id = comp.id
        var project = reference.project
        project.updateComposition(id) { $0.workArea = .zero }
        let preview = PreviewEngine(services: services, usesAudioDevice: false)
        let uncached = PreviewEngine(services: try EngineServices(), usesAudioDevice: false)
        uncached.cacheBudgetBytes = 0
        uncached.services.compositor.setLayerCacheBudget(bytes: 0)
        preview.setProject(project, compositionID: id)
        var random: UInt64 = 19
        for _ in 0..<5 {
            let prior = project
            random = random &* 6_364_136_223_846_793_005 &+ 1
            let index = Int((random >> 32) % 24)
            project.updateLayer(comp.layers[index].id, in: id) { $0.transform.opacity = .number(Double(16 + random % 78)) }
            let change = ChangeSet(from: prior, to: project)
            preview.setProject(project, compositionID: id, changes: change)
            uncached.setProject(project, compositionID: id, changes: change)
            let time = comp.frameRate.time(ofFrame: Int((random >> 32) % 300))
            let expected = try await uncached.frame(at: time, scale: 0.5)
            let rendered = try await preview.frame(at: time, scale: 0.5)
            let hit = try await preview.frame(at: time, scale: 0.5)
            #expect(rendered.pixelBuffer === hit.pixelBuffer)
            #expect(try pictureBytes(hit) == pictureBytes(expected))
        }
        let time = comp.frameRate.time(ofFrame: 107)
        let picture = try await preview.frame(at: time, scale: 0.5)
        let path = directory.appending(path: "Before.phasma")
        try ProjectFile.write(project, to: path)
        let moved = directory.appending(path: "After.phasma")
        try FileManager.default.moveItem(at: path, to: moved)
        let old = try #require(project.assets.first?.url)
        let new = directory.appending(path: "relinked.png")
        try FileManager.default.moveItem(at: old, to: new)
        var relinked = try ProjectFile.read(from: moved)
        let assetIndex = try #require(relinked.assets.firstIndex { $0.url == old })
        relinked.assets[assetIndex].url = new
        relinked.assets[assetIndex].bookmark = nil
        try ProjectFile.write(relinked, to: moved)
        uncached.setProject(try ProjectFile.read(from: moved), compositionID: id)
        let reopened = try await uncached.frame(at: time, scale: 0.5)
        #expect(try pictureBytes(reopened) == pictureBytes(picture))
        try saveReferencePicture(reopened, name: "M1")
    }

    @Test func cachedPictureFollowsRealMixedClick() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let services = try EngineServices()
        let reference = try await ReferenceComposition.make(.m1, in: directory, services: services)
        let result = try await CachedPlaybackCheck.run(reference, services: services)
        #expect(result["frames"] == 6)
        #expect(result["dropped"] == 0)
        #expect(result["pixel_mismatches"] == 0)
        #expect(try #require(result["max_offset_ms"]) < 1000 / 60)
    }
}

struct SignatureEdit {
    let pixelsMatch: Bool
    let pixelsMoved: Bool
    let newSources: Int
    let rasterized: Int
    let filtered: Int
    let adjustments: Int
    let hits: Int
    let otherTextShaped: Int

    var metrics: [String: Double] {
        ["pixels_equal": pixelsMatch ? 1 : 0, "pixels_moved": pixelsMoved ? 1 : 0,
         "new_sources": Double(newSources), "rasterized": Double(rasterized), "filtered": Double(filtered),
         "adjustments": Double(adjustments), "layer_hits": Double(hits), "other_text_shaped": Double(otherTextShaped)]
    }

    static func run(_ reference: ReferenceComposition, services: EngineServices) async throws -> Self {
        let comp = reference.composition
        let original = reference.project
        let id = try #require(reference.movableTitle)
        let media = services.mediaPlanning(for: original)
        let request = RenderRequest(time: comp.frameRate.time(ofFrame: 19))
        let before = try #require(media.evaluator(for: original).plan(comp.id, request))
        let initial = try await services.gather(before, project: original, access: .exact)
        #expect(before.diagnostics.isEmpty && initial.missing.isEmpty)
        let first = try await services.compositor.measuredRender(before, sources: initial.sources)

        var changed = original
        changed.updateLayer(id, in: comp.id) { layer in
            for key in layer.transform.position.keyframes.indices {
                let property = layer.transform.position.keyframes[key].value
                if case let .vec2(position) = property {
                    layer.transform.position.keyframes[key].value = .vec2(position + Vec2(90, 32))
                }
            }
        }
        let activityBefore = ActivityCounters.snapshot()
        let after = try #require(media.evaluator(for: changed).plan(comp.id, request))
        let missingSources = after.mediaRequests.filter { request in
            guard let asset = changed.asset(request.assetID) else { return true }
            return services.media.cachedFrame(for: asset, at: request.time) == nil
        }
        let gathered = try await services.gather(after, project: changed, access: .exact)
        #expect(after.diagnostics.isEmpty && gathered.missing.isEmpty)
        let cached = try await services.compositor.measuredRender(after, sources: gathered.sources)
        // The edited title only moved, so its own outline can be reused too.
        let otherTextShaped = ActivityCounters.snapshot().since(activityBefore)[.textShaping]

        let fresh = try Compositor()
        fresh.setLayerCacheBudget(bytes: 0)
        let uncached = try await fresh.render(after, sources: gathered.sources)
        let bytes = try pictureBytes(cached.frame)
        return Self(pixelsMatch: try bytes == pictureBytes(uncached), pixelsMoved: try bytes != pictureBytes(first.frame),
                    newSources: missingSources.count, rasterized: cached.counts.vectors,
                    filtered: cached.counts.effects, adjustments: cached.counts.adjustments, hits: cached.counts.cacheHits,
                    otherTextShaped: otherTextShaped)
    }
}

enum CachedPlaybackCheck {
    static func run(_ reference: ReferenceComposition, services: EngineServices) async throws -> [String: Double] {
        var project = reference.project
        let id = reference.composition.id
        let rate = reference.composition.frameRate
        let count = 6
        let end = rate.time(ofFrame: count)
        let clickFrame = 2
        let atSample = rate.time(ofFrame: clickFrame).sampleIndex(at: 48_000) + 7
        let clickURL = reference.project.assets[0].url.deletingLastPathComponent().appendingPathComponent("clock-click.wav")
        try writeClick(atSample, to: clickURL, samples: Int(end.sampleIndex(at: 48_000)))
        let click = try await services.media.importAsset(at: clickURL)
        project.assets.append(click)
        project.updateComposition(id) {
            $0.workArea = TimeRange(start: .zero, end: end)
            $0.layers.removeAll { !$0.switches.isVisible }
            $0.layers.append(.footage(click, in: $0))
        }

        let clock = SamplePreviewClock()
        let engine = PreviewEngine(services: services, usesAudioDevice: false, clock: clock)
        engine.resolution = .half
        engine.loops = false
        let (pictures, pictureOut) = AsyncStream<PreviewFrame>.makeStream()
        let (statuses, statusOut) = AsyncStream<PreviewStatus>.makeStream()
        let observer = engine.observeFrames {
            if engine.currentStatus.isPlaying { pictureOut.yield($0) }
        }
        let status = engine.observeStatus { statusOut.yield($0) }
        defer { withExtendedLifetime((observer, status)) {} }

        let plan = Evaluator(project: project).audioPlan(for: id)
        let audio = try await services.makeAudioProgram(plan, project: project, progressive: false)
        let mixer = AudioMixer(sampleRate: plan.sampleRate)
        mixer.setProgram(audio)
        var left = [Float](repeating: 0, count: Int(end.sampleIndex(at: 48_000)))
        var right = left
        try left.withUnsafeMutableBufferPointer { l in
            try right.withUnsafeMutableBufferPointer { r in
                let destinations = try [#require(l.baseAddress), #require(r.baseAddress)]
                destinations.withUnsafeBufferPointer { mixer.render(from: 0, frameCount: l.count, into: $0) }
            }
        }
        let impulse = try #require(left.firstIndex { $0 > 0.9 })
        #expect(Int64(impulse) == atSample)

        // Prepare an independent exact render for each frame and compare every delivered cache hit.
        let exact = PreviewEngine(services: try EngineServices(), usesAudioDevice: false)
        exact.cacheBudgetBytes = 0
        exact.setProject(project, compositionID: id)
        var checks: [Data] = []
        for index in 0..<count {
            checks.append(try await pictureBytes(exact.frame(at: rate.time(ofFrame: index), scale: 0.5)))
        }

        engine.setProject(project, compositionID: id)
        engine.cacheAndPlay()
        var frames = pictures.makeAsyncIterator()
        var deadlines = clock.deadlines.makeAsyncIterator()
        var errors: [Double] = []
        var mismatches = 0
        for index in 0..<count {
            let target = rate.time(ofFrame: index)
            if index > 0 {
                let deadline = try #require(await deadlines.next())
                try #require(deadline == target)
                clock.advance(to: index == clickFrame ? MediaTime(sample: Int64(impulse), sampleRate: 48_000) : target)
            }
            let frame = try #require(await frames.next())
            try #require(frame.time == target)
            if try pictureBytes(frame.frame) != checks[index] { mismatches += 1 }
            errors.append(abs((clock.time - frame.time).seconds) * 1000)
        }
        let lastDeadline = try #require(await deadlines.next())
        clock.advance(to: lastDeadline)
        for await state in statuses where !state.isPlaying && !state.isCaching && engine.currentTime == rate.time(ofFrame: count - 1) {
            break
        }
        let cached = engine.cacheStates(in: 0..<count).filter { $0 == .cached }.count
        return ["frames": Double(errors.count), "dropped": Double(engine.currentStatus.droppedFrames),
                "pixel_mismatches": Double(mismatches), "max_offset_ms": errors.max() ?? .infinity,
                "cached": Double(cached)]
    }

    private static func writeClick(_ sample: Int64, to url: URL, samples: Int) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples)))
        let channels = try #require(buffer.floatChannelData)
        buffer.frameLength = AVAudioFrameCount(samples)
        for index in 0..<2 {
            channels[index].initialize(repeating: 0, count: samples)
            channels[index][Int(sample)] = 1
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }
}

private final class SamplePreviewClock: PreviewClock {
    private struct State {
        var time = MediaTime.zero
        var wake: CheckedContinuation<Void, Never>?
    }
    private let state = Mutex(State())
    let deadlines: AsyncStream<MediaTime>
    private let deadline: AsyncStream<MediaTime>.Continuation

    init() { (deadlines, deadline) = AsyncStream.makeStream() }
    var time: MediaTime { state.withLock { $0.time } }
    func start(at time: MediaTime) { advance(to: time) }
    func stop() { advance(to: MediaTime(ticks: .max)) }

    func wait(until target: MediaTime) async throws {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let shouldWait = state.withLock {
                    guard $0.time < target, !Task.isCancelled else { return false }
                    $0.wake = continuation
                    return true
                }
                deadline.yield(target)
                if !shouldWait { continuation.resume() }
            }
        } onCancel: { self.stop() }
        try Task.checkCancellation()
    }

    func advance(to time: MediaTime) {
        let wake = state.withLock { current in
            current.time = time
            let pending = current.wake
            current.wake = nil
            return pending
        }
        wake?.resume()
    }
}

func pictureBytes(_ frame: VideoFrame) throws -> Data {
    let buffer = try ContractSupport.bgra(frame)
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let base = try #require(CVPixelBufferGetBaseAddress(buffer))
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    let width = frame.size.width * 4
    var data = Data(capacity: width * frame.size.height)
    for row in 0..<frame.size.height {
        data.append(base.advanced(by: row * stride).assumingMemoryBound(to: UInt8.self), count: width)
    }
    return data
}


private func saveReferencePicture(_ frame: VideoFrame, name: String) throws {
    guard let directory = ProcessInfo.processInfo.environment["PHASMA_REFERENCE_PICTURES"] else { return }
    let url = URL(fileURLWithPath: directory).appending(path: name + ".png")
    let image = try #require(PixelBuffers.cgImage(from: try ContractSupport.bgra(frame)))
    let output = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(output, image, nil)
    try #require(CGImageDestinationFinalize(output))
}
