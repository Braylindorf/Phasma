import Foundation
import PhasmaCore
import PhasmaEval
import PhasmaMedia
import PhasmaRender

struct PreviewRequest: Sendable {
    let evaluator: Evaluator
    let composition: Composition
    let time: MediaTime
    let scale: Double
    let intent: RenderIntent
    let generation: UInt64
    let cacheEpoch: UInt64
    let playbackFrames: Range<Int>
    var shutterSampleLimit: Int? = nil
    var opportunisticFill = false
    var isBeforeDeadline: (@Sendable () -> Bool)?
    var index: Int { composition.frameRate.frameIndex(at: time) }
    var draft: Bool { intent == .interactive }
}

struct PreparedPreview: Sendable {
    let picture: PreviewFrame
    let diagnostics: [PlanDiagnostic]
    let cacheHit: Bool
    var shutterSamples = 1
    var shutterSampleLimit: Int?
    var preparationMS: Double?
}

func snapped(_ time: MediaTime, in composition: Composition) -> MediaTime {
    let last = max(.zero, composition.duration - MediaTime(ticks: 1))
    return composition.frameRate.floor(min(max(time, .zero), last))
}

func workFrames(_ composition: Composition, wholeComposition: Bool = false) -> Range<Int> {
    let duration = TimeRange(start: .zero, end: composition.duration)
    let requested = wholeComposition ? duration : composition.workArea
    guard let span = requested.intersection(duration) else { return 0..<0 }
    let rate = composition.frameRate
    return rate.frameIndex(at: span.start)..<(rate.frameIndex(at: span.end - MediaTime(ticks: 1)) + 1)
}

extension PreviewEngine {
    var exactScaleLocked: Double { chosenResolution == .auto ? autoScale : chosenResolution.scale }

    func snapshotLocked(at time: MediaTime, scale: Double, intent: RenderIntent, composition: Composition) -> PreviewRequest {
        PreviewRequest(evaluator: current, composition: composition, time: time, scale: scale, intent: intent,
                       generation: generation, cacheEpoch: cacheEpoch,
                       playbackFrames: workFrames(composition, wholeComposition: wholeComposition))
    }

    func requestLocked(intent: RenderIntent) {
        invalidateLocked()
        interactive = intent == .interactive
        guard let active else { return }
        if !interactive, chosenResolution == .auto { autoScale = 1 }
        let underLoad = renderCost > active.frameRate.frameDuration.seconds
        let scale = interactive && chosenResolution == .auto ? min(autoScale, underLoad ? 0.25 : 0.5) : exactScaleLocked
        pending = snapshotLocked(at: time, scale: scale, intent: intent, composition: active)
        launchForegroundLocked()
        if interactive {
            let ticket = generation
            activity.enter()
            settleTask = Task.detached(priority: .userInitiated) { [weak self, settle, activity] in
                defer { activity.leave() }
                do { try await settle(); try Task.checkCancellation() } catch { return }
                guard let self else { return }
                lock.withLock {
                    guard generation == ticket else { return }
                    requestLocked(intent: .preview)
                }
            }
        }
    }

    func invalidateLocked() {
        generation &+= 1
        pending = nil
        settleTask?.cancel()
        settleTask = nil
        idleTask?.cancel()
        idleTask = nil
        if transport != nil { cache.statistics.finish(at: DispatchTime.now().uptimeNanoseconds) }
        transport?.cancel()
        transport = nil
        if let output {
            activity.enter()
            Task.detached(priority: .userInitiated) { [activity] in
                defer { activity.leave() }
                output.stop()
            }
        }
        output = nil
        if status.isPlaying || status.isCaching {
            status.isPlaying = false
            status.isCaching = false
            signalStatusLocked()
        }
    }

    private func launchForegroundLocked() {
        guard !foregroundRunning else { return }
        foregroundRunning = true
        activity.enter()
        Task.detached(priority: .userInitiated) { [weak self, activity] in
            defer { activity.leave() }
            while let job = self?.nextRequest() {
                guard let self else { return }
                do {
                    let result = try await prepare(job, currentOnly: true)
                    show(result, job: job, playing: false)
                } catch is CancellationError {
                    continue
                } catch {
                    report(error, for: job.generation)
                }
            }
        }
    }

    private func nextRequest() -> PreviewRequest? {
        lock.withLock {
            defer { pending = nil }
            if let pending { return pending }
            foregroundRunning = false
            scheduleIdleLocked()
            return nil
        }
    }

    func report(_ error: any Error, for ticket: UInt64) {
        lock.withLock {
            guard generation == ticket else { return }
            status.diagnostics = [PlanDiagnostic(.unsupported, error.localizedDescription)]
            signalStatusLocked()
        }
    }

    func prepare(_ job: PreviewRequest, currentOnly: Bool = false, playback: Bool = false,
                 renderMissing: Bool = true, retaining: Set<ContentKey> = []) async throws -> PreparedPreview {
        guard let result = try await prepareIfAvailable(job, currentOnly: currentOnly, playback: playback,
                                                        renderMissing: renderMissing, retaining: retaining) else {
            throw PhasmaError("The preview frame is not cached.")
        }
        return result
    }

    func preparePlayback(_ job: PreviewRequest, renderMissing: Bool) async throws -> PreparedPreview? {
        if job.shutterSampleLimit != nil {
            let position = FrameCache.Position(index: job.index, scale: job.scale)
            if lock.withLock({ cache.coverage[position] != nil }),
               let exact = try await prepareIfAvailable(job.at(index: job.index, shutterSampleLimit: nil),
                                                         currentOnly: true, playback: true, renderMissing: false) {
                return exact
            }
            guard renderMissing else { return nil }
        }
        return try await prepareIfAvailable(job, currentOnly: true, playback: true, renderMissing: renderMissing)
    }

    func prepareIfAvailable(_ job: PreviewRequest, currentOnly: Bool = false, playback: Bool = false,
                            renderMissing: Bool = true, retaining: Set<ContentKey> = [],
                            mediaRetries: Int = 1) async throws -> PreparedPreview? {
        @Sendable func checkCurrent() throws {
            try Task.checkCancellation()
            if job.isBeforeDeadline?() == false { throw CancellationError() }
            if currentOnly, self.lock.withLock({
                job.generation != self.generation || (job.opportunisticFill &&
                    (job.cacheEpoch != self.cacheEpoch || self.cache.budget == 0 || self.foregroundRunning))
            }) { throw CancellationError() }
        }
        let start = DispatchTime.now().uptimeNanoseconds
        let trace = playback ? PlaybackTrace.record : nil
        @Sendable func elapsed(since start: UInt64) -> Double {
            Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        }
        try checkCurrent()
        // A purge invalidates work already in flight. Jobs created by a running transport
        // must use the new epoch so the following frames can refill the RAM preview.
        let epoch = playback ? lock.withLock { cacheEpoch } : job.cacheEpoch
        let project = job.evaluator.project
        let media = services.mediaPlanning(for: project)
        let evaluator = evaluatorForMedia(media, base: job.evaluator)
        guard job.scale.isFinite, job.scale > 0, job.scale <= 16_384 / Double(max(job.composition.size.width, job.composition.size.height, 1)),
              var plan = evaluator.plan(job.composition.id, RenderRequest(time: job.time, scale: job.scale,
                    intent: job.intent, allowsMotionBlur: !job.draft, shutterSampleLimit: job.shutterSampleLimit)) else {
            throw PhasmaError("The requested preview size is invalid.")
        }
        plan.diagnostics += media.diagnostics(in: plan, project: project)
        let framePlan = plan
        let planMS = trace == nil ? 0 : elapsed(since: start)
        try checkCurrent()

        let exact = !job.draft && job.intent == .preview && job.shutterSampleLimit == nil
        let position = FrameCache.Position(index: job.index, scale: job.scale)
        let hit = exact ? lock.withLock { () -> VideoFrame? in
            guard epoch == cacheEpoch else { return nil }
            let result = cache.hit(plan.key, at: job.index)
            if job.generation == generation {
                setCoverageLocked(position, key: result.map { _ in plan.key })
            }
            return result
        } : nil

        func result(_ frame: VideoFrame, missing: [PlanDiagnostic], cacheHit: Bool, preparationMS: Double? = nil) -> PreparedPreview {
            let picture = VideoFrame(pixelBuffer: frame.pixelBuffer, time: job.time, color: frame.color, rotationDegrees: frame.rotationDegrees)
            return PreparedPreview(picture: PreviewFrame(frame: picture, time: job.time, scale: job.scale, isDraft: job.draft,
                compositionSize: plan.size, backgroundColor: plan.backgroundColor, key: plan.key), diagnostics: plan.diagnostics + missing, cacheHit: cacheHit, shutterSamples: plan.shutter.count,
                shutterSampleLimit: job.shutterSampleLimit, preparationMS: preparationMS)
        }
        if let hit {
            trace?(.preparation(index: job.index, scale: job.scale, cap: job.shutterSampleLimit, samples: plan.shutter.count,
                                cacheHit: true, plan: planMS, gather: 0, admission: 0, encode: 0, gpu: 0))
            return result(hit, missing: [], cacheHit: true)
        }
        guard renderMissing else { return nil }

        // A layer-input effect can cache the result of reading another layer. Its sampled input
        // key names the exact source, so give these drafts the exact decode as well.
        let nearby = job.draft && !framePlan.hasLayerInputs
        let gatherStart = trace == nil ? 0 : DispatchTime.now().uptimeNanoseconds
        let gathered = try await services.gather(framePlan, project: evaluator.project,
            access: nearby ? .scrub : (playback ? .playback(rate: 1) : .exact), preroll: playback, useProxies: media.useProxies)
        try checkCurrent()
        if !framePlan.mediaRequests.isEmpty, !services.mediaPlanning(for: project, proxyPolicy: media.useProxies).matches(media) {
            guard mediaRetries > 0 else { throw PhasmaError("The footage changed while its picture was being read.") }
            return try await prepareIfAvailable(job, currentOnly: currentOnly, playback: playback,
                                                renderMissing: renderMissing, retaining: retaining, mediaRetries: mediaRetries - 1)
        }
        let frame: VideoFrame
        let gatherMS = trace == nil ? 0 : elapsed(since: gatherStart)
        var admissions = 0
        var evictions = 0
        if let renderOverride {
            frame = try await renderOverride(plan)
        } else {
            let urgency: RenderUrgency = playback ? .playback : (Task.currentPriority == .utility ? .utility : .interactive)
            let retention = services.previewSourceRetention(in: framePlan, composition: job.composition, project: project,
                                                            sources: gathered.sources, usesProxies: media.useProxies)
            let admissionStart = trace == nil ? 0 : DispatchTime.now().uptimeNanoseconds
            let render = { @Sendable [services] in
                try checkCurrent()
                return try await services.compositor.renderPreview(framePlan, sources: gathered.sources,
                                                                    sourceRetention: retention, requestedAt: trace == nil ? nil : admissionStart,
                                                                    isBeforeDeadline: job.isBeforeDeadline)
            }
            let rendered: PreviewRenderResult
            if job.opportunisticFill {
                guard let spare = try await services.renderGate.runIfIdle(render) else { return nil }
                rendered = spare
            } else {
                rendered = try await services.renderGate.run(urgency: urgency, render)
            }
            trace?(.preparation(index: job.index, scale: job.scale, cap: job.shutterSampleLimit, samples: plan.shutter.count,
                                cacheHit: false, plan: planMS, gather: gatherMS, admission: rendered.admissionMS,
                                encode: rendered.encodeMS, gpu: rendered.gpuMS))
            frame = rendered.frame
            admissions = rendered.layerCacheAdmissions
            evictions = rendered.layerCacheEvictions
        }
        try checkCurrent()
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        lock.withLock {
            cache.diagnostics.layerCacheAdmissions += admissions
            cache.diagnostics.layerCacheEvictions += evictions
            guard job.generation == generation else { return }
            if playback {
                cache.statistics.recordPreparation(at: DispatchTime.now().uptimeNanoseconds, milliseconds: elapsed)
                cache.diagnostics.preparedFrames += 1
                cache.diagnostics.totalPreparationMilliseconds += elapsed
                cache.diagnostics.maxPreparationMilliseconds = max(cache.diagnostics.maxPreparationMilliseconds, elapsed)
            }
            guard epoch == cacheEpoch else { return }
            if chosenResolution == .auto, currentOnly, !job.opportunisticFill {
                let duration = elapsed / 1000
                renderCost = renderCost == 0 ? duration : 0.8 * renderCost + 0.2 * duration
            }
            if exact, gathered.missing.isEmpty {
                cache.insert(frame, key: plan.key, index: job.index, protect: job.playbackFrames,
                             around: job.composition.frameRate.frameIndex(at: time), retaining: retaining)
                if cache.contains(plan.key) { setCoverageLocked(position, key: plan.key) }
            }
        }
        return result(frame, missing: gathered.missing, cacheHit: false, preparationMS: elapsed)
    }

    func spareExactJob(for job: PreviewRequest) -> PreviewRequest? {
        lock.withLock {
            let position = FrameCache.Position(index: job.index, scale: job.scale)
            guard generation == job.generation, cacheEpoch == job.cacheEpoch, cache.budget > 0,
                  !foregroundRunning, cache.coverage[position]?.verified != true else { return nil }
            var exact = job.at(index: job.index, shutterSampleLimit: nil)
            exact.opportunisticFill = true
            exact.isBeforeDeadline = nil
            return exact
        }
    }

    func refreshChangedMedia() {
        guard let prior = lock.withLock({ mediaEvaluator }) else { return }
        let media = services.mediaPlanning(for: prior.base.project)
        guard !media.matches(prior.media) else { return }
        lock.withLock {
            guard current === prior.base, transport == nil, !interactive else { return }
            requestLocked(intent: .preview)
        }
    }

    private func evaluatorForMedia(_ media: MediaPlanning, base: Evaluator) -> Evaluator {
        if let cached = lock.withLock({ mediaEvaluator }),
           cached.base === base, cached.media.matches(media) {
            return cached.evaluator
        }
        if media.keys.isEmpty { return base }
        let evaluator = media.evaluator(for: base.project)
        lock.withLock {
            guard current === base else { return }
            if mediaEvaluator != nil {
                for position in cache.coverage.keys { cache.coverage[position]?.verified = false }
                signalStatusLocked()
            }
            mediaEvaluator = (base, media, evaluator)
        }
        return evaluator
    }

    private func setCoverageLocked(_ position: FrameCache.Position, key: ContentKey?) {
        let old = cache.coverage[position]
        guard old?.key != key || old?.verified == false else { return }
        cache.coverage[position] = key.map { FrameCache.Coverage(key: $0, verified: true) }
        signalStatusLocked()
    }

    func scheduleIdleLocked() {
        guard !foregroundRunning, !interactive, transport == nil, idleTask == nil,
              cache.budget > 0, let active else { return }
        let job = snapshotLocked(at: time, scale: exactScaleLocked, intent: .preview, composition: active)
        let positions = cache.coverage.compactMap { !$0.value.verified ? $0.key : nil }
        activity.enter()
        idleTask = Task.detached(priority: .utility) { [weak self, activity] in
            defer {
                self?.finishIdle(job)
                activity.leave()
            }
            for position in positions {
                guard !Task.isCancelled, let self else { return }
                let candidate = job.at(index: position.index, scale: position.scale)
                _ = try? await prepareIfAvailable(candidate, currentOnly: true, renderMissing: false)
            }
            let work = job.playbackFrames
            let center = min(max(job.index, work.lowerBound), max(work.lowerBound, work.upperBound - 1))
            var filledKeys = Set<ContentKey>()
            fill: for distance in 0..<max(center - work.lowerBound + 1, work.upperBound - center) where !work.isEmpty {
                for index in distance == 0 ? [center] : [center + distance, center - distance] where work.contains(index) {
                    guard !Task.isCancelled, let self else { return }
                    let candidate = job.at(index: index)
                    guard let result = try? await prepare(candidate, currentOnly: true, retaining: filledKeys) else { return }
                    let key = result.picture.key
                    guard lock.withLock({ generation == job.generation && cacheEpoch == job.cacheEpoch && cache.contains(key) }) else {
                        break fill
                    }
                    filledKeys.insert(key)
                }
            }
        }
    }

    private func finishIdle(_ job: PreviewRequest) {
        lock.withLock {
            if generation == job.generation, cacheEpoch == job.cacheEpoch { idleTask = nil }
        }
    }
}

extension PreviewRequest {
    func at(index: Int, scale: Double? = nil) -> Self {
        at(index: index, scale: scale, shutterSampleLimit: shutterSampleLimit)
    }

    func at(index: Int, scale: Double? = nil, shutterSampleLimit: Int?) -> Self {
        .init(evaluator: evaluator, composition: composition, time: composition.frameRate.time(ofFrame: index),
              scale: scale ?? self.scale, intent: intent, generation: generation, cacheEpoch: cacheEpoch,
              playbackFrames: playbackFrames, shutterSampleLimit: shutterSampleLimit, opportunisticFill: opportunisticFill,
              isBeforeDeadline: isBeforeDeadline)
    }
}


private extension FramePlan {
    var hasLayerInputs: Bool {
        layers.contains { layer in
            layer.samples.contains { sample in
                if sample.effects.contains(where: { !$0.layerInputs.isEmpty }) { return true }
                if case .composition(let child) = sample.content { return child.hasLayerInputs }
                return false
            }
        }
    }
}
