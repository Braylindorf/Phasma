import Foundation
import PhasmaAudio
import PhasmaCore
import Synchronization

/// A bounded, nonblocking handoff from playback render tasks to the clock consumer.
private final class PlaybackPicture: Sendable {
    private struct State: Sendable {
        var picture: PreparedPreview?
        var readyAt: MediaTime?
        var finished = false
    }
    private let state = Synchronization.Mutex(State())
    var picture: PreparedPreview? { state.withLock { $0.picture } }
    var finished: Bool { state.withLock { $0.finished } }
    var readyAt: MediaTime? { state.withLock { $0.readyAt } }

    func complete(_ picture: PreparedPreview?, at time: MediaTime) {
        state.withLock {
            $0.picture = picture
            $0.readyAt = picture == nil ? nil : time
            $0.finished = true
        }
    }
}

private final class TransportOwner: @unchecked Sendable {
    weak var engine: PreviewEngine?
    init(_ engine: PreviewEngine) { self.engine = engine }
}

extension PreviewEngine {
    func startLocked(fill: Bool, replacing: Bool = false) {
        guard replacing || transport == nil || (fill && status.isPlaying) else { return }
        guard let active, !workFrames(active, wholeComposition: wholeComposition).isEmpty else { return }
        invalidateLocked()
        interactive = false
        status.isPlaying = !fill
        status.isCaching = fill
        status.droppedFrames = 0
        cache.statistics = PlaybackStatisticsCollection()
        status.diagnostics = []
        signalStatusLocked()
        let job = snapshotLocked(at: time, scale: exactScaleLocked, intent: .preview, composition: active)
        let owner = TransportOwner(self)
        let trace = PlaybackTrace.record
        let resolution = chosenResolution
        let fixed = PlaybackTrace.fixedShutter
        activity.enter()
        transport = Task.detached(priority: fill ? .utility : .userInitiated) { [services, activity] in
            defer { activity.leave() }
            await PlaybackTrace.$record.withValue(trace) {
                await Self.runTransport(job, fill: fill, resolution: resolution, fixed: fixed, owner: owner, services: services)
            }
        }
    }

    private static func runTransport(_ original: PreviewRequest, fill: Bool, resolution: PreviewResolution, fixed: Bool, owner: TransportOwner, services: EngineServices) async {
        await services.renderGate.beginPreview()
        await runDuringPreview(original, fill: fill, resolution: resolution, fixed: fixed, owner: owner, services: services)
        await services.renderGate.endPreview()
    }

    private static func canUseBlur(in job: PreviewRequest) -> Bool {
        var visited = Set<UUID>()
        var work = [job.composition]
        while let comp = work.popLast() {
            guard visited.insert(comp.id).inserted else { continue }
            if comp.motionBlurEnabled, comp.motionBlur.shutterAngle > 0, comp.motionBlur.samplesPerFrame > 1,
               comp.layers.contains(where: { $0.switches.hasMotionBlur && $0.source.hasPicture }) { return true }
            work += comp.layers.compactMap { layer in
                layer.source.compositionID.flatMap(job.evaluator.project.composition)
            }
        }
        return false
    }

    private static func runDuringPreview(_ original: PreviewRequest, fill: Bool, resolution: PreviewResolution, fixed: Bool, owner: TransportOwner, services: EngineServices) async {
        let ticket = original.generation
        defer { owner.engine?.finishTransport(ticket) }
        var range = original.playbackFrames
        var diagnostics: [PlanDiagnostic] = []
        let audioPlan = original.evaluator.audioPlan(for: original.composition.id)
        guard let (clock, mixer) = owner.engine?.makePlaybackClock(audioPlan, ticket: ticket) else { return }
        let audio = Task(priority: .userInitiated) {
            guard let mixer, !audioPlan.spans.isEmpty else { return }
            _ = try? await services.makeAudioProgram(audioPlan, project: original.evaluator.project, progressive: true) {
                mixer.setProgram($0)
            }
        }
        defer { audio.cancel(); clock.stop() }
        do {
            if fill {
                var keys = Set<ContentKey>()
                var end = range.lowerBound
                for index in range {
                    guard let prepared = try await owner.engine?.prepare(original.at(index: index), currentOnly: true, retaining: keys),
                          owner.engine?.isResident(prepared.picture.key) == true else { break }
                    keys.insert(prepared.picture.key)
                    end = index + 1
                }
                if end < range.upperBound {
                    let message = end == range.lowerBound ? "No frames in the work area fit in the RAM preview."
                        : "The RAM preview holds frames \(range.lowerBound + 1) through \(end) of the composition."
                    diagnostics = [PlanDiagnostic(.unsupported, message)]
                    owner.engine?.setPlaybackDiagnostics(diagnostics, ticket: ticket)
                }
                range = range.lowerBound..<end
                guard !range.isEmpty else { return }
                await withTaskCancellationHandler { await audio.value } onCancel: { audio.cancel() }
            }
            try Task.checkCancellation()
            owner.engine?.markPlaying(ticket)
            let start = range.contains(original.index) && !fill ? original.index : range.lowerBound
            let rate = original.composition.frameRate
            let blur = !fixed && canUseBlur(in: original)
            var quality = PlaybackQuality(blur: blur, resolution: resolution)
            func request(_ index: Int) -> PreviewRequest {
                return original.at(index: index, scale: fill ? original.scale : quality.scale,
                                   shutterSampleLimit: fill ? nil : quality.cap)
            }
            let first = request(start)
            let loopRange = TimeRange(start: rate.time(ofFrame: range.lowerBound), end: rate.time(ofFrame: range.upperBound))
            mixer?.setPlaybackLoop(owner.engine?.loops == true ? loopRange : nil)
            guard let prepared = try await owner.engine?.preparePlayback(first, renderMissing: !fill) else { return }
            try Task.checkCancellation()
            let controlledClock = owner.engine?.clockOverride
            // Prime one more frame before the clock starts, so the bounded look-ahead can absorb
            // jitter immediately. Cache-only playback and the manual clock already have a lead.
            let prime = !fill && controlledClock == nil && start + 1 < range.upperBound
                ? try await owner.engine?.preparePlayback(request(start + 1), renderMissing: true) : nil
            try Task.checkCancellation()
            try clock.start(at: first.time)
            try await clock.waitForFirstFrame()
            try Task.checkCancellation()
            owner.engine?.deliverPlayback(prepared, job: first, diagnostics: diagnostics)
            PlaybackTrace.record?(.deadline(sequence: 0, index: start, scale: first.scale, cap: prepared.shutterSampleLimit, ready: true, delivered: true))

            await withTaskGroup(of: Void.self) { group in
                var jobs: [Int: PlaybackPicture] = [:]
                var sequence = 1
                var requested = 1
                var spare: (task: Task<Void, Never>, slot: PlaybackPicture)?
                var readyStreak = 0
                var missedPrevious = false
                if let prime {
                    let slot = PlaybackPicture()
                    slot.complete(prime, at: first.time)
                    jobs[1] = slot
                    requested = 2
                }
                let duration = rate.time(ofFrame: range.upperBound) - rate.time(ofFrame: range.lowerBound)
                let end = rate.time(ofFrame: range.upperBound)
                let beforeWrap = range.upperBound - start
                let half = rate.frameDuration.scaled(by: 0.5)
                let intervalMS = rate.frameDuration.seconds * 1000
                // Ready pictures are cheap compared with missed deadlines during a GPU stall.
                // Keep at most five ahead for shuttered playback and still prepare only two at once.
                let lookAhead = blur && !fill ? 6 : 3
                func point(_ sequence: Int) -> (index: Int, deadline: MediaTime) {
                    if sequence < beforeWrap {
                        let index = start + sequence
                        return (index, rate.time(ofFrame: index))
                    }
                    let offset = sequence - beforeWrap
                    let index = range.lowerBound + offset % range.count
                    return (index, end + duration.scaled(by: Double(offset / range.count))
                            + (rate.time(ofFrame: index) - rate.time(ofFrame: range.lowerBound)))
                }

                while !Task.isCancelled, let looping = owner.engine?.loops {
                    if sequence >= beforeWrap && !looping {
                        try? await clock.wait(until: point(sequence).deadline)
                        break
                    }
                    for key in Array(jobs.keys) where key < sequence && jobs[key]?.finished == true { jobs[key] = nil }
                    if missedPrevious && blur && !fill && controlledClock == nil && requested == sequence {
                        // If the producer has fallen behind the clock, give the next render a
                        // fresh lead. Continuing to submit work on the deadline can miss every
                        // frame even while the GPU could present one every other interval.
                        requested += 1
                    }
                    // Ready slots no longer consume one of the two preparation slots.
                    while jobs.values.count(where: { !$0.finished }) < 2,
                          requested < sequence + lookAhead, requested < beforeWrap || looping {
                        let (index, deadline) = point(requested)
                        var requestedJob = request(index)
                        if blur, !fill, controlledClock == nil {
                            requestedJob.isBeforeDeadline = { clock.time < deadline + half }
                        }
                        let job = requestedJob
                        let slot = PlaybackPicture()
                        jobs[requested] = slot
                        requested += 1
                        group.addTask {
                            let picture = try? await owner.engine?.preparePlayback(job, renderMissing: !fill)
                            slot.complete(picture, at: clock.time)
                            if picture != nil { controlledClock?.didPrepareFrame(for: deadline) }
                        }
                    }
                    let target = point(sequence)
                    do { try await clock.wait(until: target.deadline); try Task.checkCancellation() }
                    catch { break }
                    var picture = jobs[sequence]?.picture
                    let ready = jobs[sequence]?.readyAt.map { $0 <= target.deadline } ?? false
                    // Cached ranges can be read directly at a deadline even when a prefetch task
                    // hasn't yet been scheduled on this core.
                    if picture == nil, clock.time < target.deadline + half {
                        picture = try? await owner.engine?.preparePlayback(request(target.index), renderMissing: false)
                    }
                    if picture == nil, blur, !fill, controlledClock == nil, jobs[sequence]?.finished == false {
                        // The audio clock keeps running. Give a nearly-ready picture a small part
                        // of the existing half-frame presentation window before recording a drop.
                        let grace = rate.frameDuration.scaled(by: 0.375)
                        do { try await clock.wait(until: target.deadline + grace); try Task.checkCancellation() }
                        catch { break }
                        picture = jobs[sequence]?.picture
                    }
                    let now = clock.time
                    let delivered = picture != nil && now < target.deadline + half
                    missedPrevious = !delivered
                    if let trace = PlaybackTrace.record {
                        trace(.deadline(sequence: sequence, index: target.index, scale: picture?.picture.scale ?? original.scale,
                                        cap: picture?.shutterSampleLimit, ready: ready, delivered: delivered))
                    }
                    if let picture, delivered {
                        owner.engine?.deliverPlayback(picture, job: original.at(index: target.index, scale: picture.picture.scale),
                                                      diagnostics: diagnostics)
                    } else {
                        owner.engine?.countDrop(ticket)
                    }
                    if !fill && !fixed {
                        let priorScale = quality.scale
                        quality.record(onTime: delivered && (ready || picture?.cacheHit == true), cost: picture?.preparationMS, interval: intervalMS)
                        if priorScale != quality.scale { owner.engine?.setPlaybackScale(quality.scale, ticket: ticket) }
                    }
                    if !fill, !fixed, controlledClock == nil {
                        if spare?.slot.finished == true { spare = nil }
                        readyStreak = delivered && ready ? readyStreak + 1 : 0
                        let ahead = jobs[sequence + 1]?.picture != nil && jobs[sequence + 2]?.picture != nil
                        if !ahead || readyStreak == 0 {
                            spare?.task.cancel()
                        } else if spare == nil, readyStreak >= 8, let picture, !picture.cacheHit, picture.shutterSampleLimit != nil,
                                  let cost = picture.preparationMS,
                                  cost * Double(original.composition.motionBlur.samplesPerFrame) / Double(picture.shutterSamples) < 0.6 * intervalMS,
                                  let exact = owner.engine?.spareExactJob(for: request(target.index)) {
                            let slot = PlaybackPicture()
                            let task = Task.detached(priority: .utility) {
                                _ = try? await owner.engine?.prepareIfAvailable(exact, currentOnly: true)
                                slot.complete(nil, at: .zero)
                            }
                            spare = (task, slot)
                        }
                    }
                    if jobs[sequence]?.finished == true { jobs[sequence] = nil }
                    sequence += 1
                    requested = max(requested, sequence)
                }
                group.cancelAll()
                if let spare {
                    spare.task.cancel()
                    await spare.task.value
                }
            }
        } catch is CancellationError {
            return
        } catch {
            owner.engine?.report(error, for: ticket)
        }
    }

    private func deliverPlayback(_ prepared: PreparedPreview, job: PreviewRequest, diagnostics: [PlanDiagnostic]) {
        lock.withLock {
            guard generation == job.generation else { return }
            cache.statistics.recordDelivery(at: DispatchTime.now().uptimeNanoseconds, hit: prepared.cacheHit,
                                            scale: prepared.picture.scale,
                                            shutter: prepared.shutterSamples > 1 || prepared.shutterSampleLimit != nil
                                                ? SIMD2(prepared.shutterSamples, job.composition.motionBlur.samplesPerFrame) : nil)
        }
        show(prepared, job: job, playing: true, extras: diagnostics)
    }

    private func isResident(_ key: ContentKey) -> Bool { lock.withLock { cache.contains(key) } }

    private func finishTransport(_ ticket: UInt64) {
        lock.withLock {
            guard generation == ticket else { return }
            cache.statistics.finish(at: DispatchTime.now().uptimeNanoseconds)
            transport = nil
            output = nil
            status.isPlaying = false
            status.isCaching = false
            signalStatusLocked()
            scheduleIdleLocked()
        }
    }

    private func makePlaybackClock(_ plan: AudioPlan, ticket: UInt64) -> ((any PreviewClock), AudioMixer?)? {
        lock.withLock {
            guard generation == ticket else { return nil }
            return (makeClockLocked(sampleRate: plan.sampleRate, hasSound: !plan.spans.isEmpty), output?.mixer)
        }
    }

    private func markPlaying(_ ticket: UInt64) {
        lock.withLock {
            guard generation == ticket else { return }
            status.isCaching = false
            status.isPlaying = true
            signalStatusLocked()
        }
    }

    private func setPlaybackDiagnostics(_ diagnostics: [PlanDiagnostic], ticket: UInt64) {
        lock.withLock {
            guard generation == ticket else { return }
            status.diagnostics = diagnostics
            signalStatusLocked()
        }
    }

    private func countDrop(_ ticket: UInt64) {
        lock.withLock {
            guard generation == ticket else { return }
            status.droppedFrames += 1
            signalStatusLocked()
        }
    }

    private func setPlaybackScale(_ scale: Double, ticket: UInt64) {
        lock.withLock {
            guard generation == ticket, chosenResolution == .auto else { return }
            autoScale = scale
        }
    }
}
