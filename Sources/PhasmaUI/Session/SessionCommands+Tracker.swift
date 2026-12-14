// OWNER: Authoring workstream (B2). The motion tracker's commands, behind the Tracker panel and Animation ▸
// Track Motion. Track Motion puts a region on a movie footage layer for the viewer to place
// (`session.tracking`, shared with the viewer); Analyze follows it through the layer's visible range off
// the main thread (cancellable, with progress in the panel and the status area) and shows the path —
// analysis never changes the project; Apply makes "Track Null 1", an unparented 2D null whose Position
// keys follow the track, as one undoable step; Reset forgets it all. A layer that is 3D, isn't a movie,
// or whose source or timing changed since the analysis is refused with one sentence.
import Foundation
import PhasmaCore
import PhasmaEngine

/// Follows a region through a movie (`EngineServices.track` in the app; tests hand-build results).
public typealias MotionTracker = @Sendable (TrackRequest, @escaping @Sendable (Double) -> Void) async throws -> TrackResult

/// Turns a track of a footage layer into Position keys for a new null (`EngineServices.positionKeyframes`).
public typealias TrackBaker = @Sendable (TrackResult, TrackRequest, _ layerID: UUID, _ compositionID: UUID, Project) throws -> [Keyframe]

/// An analysis and what it was made from, so Apply can tell when it no longer fits.
struct AnalysedTrack {
    var request: TrackRequest
    var result: TrackResult
    var compositionID: UUID
    var layerID: UUID
    /// The layer's source and clock when the analysis ran.
    var timing: TrackTiming
}

/// The parts of a footage layer and its file that decide which source frame shows when.
struct TrackTiming: Equatable {
    var source: LayerSource
    var startTime: MediaTime
    var inPoint: MediaTime
    var outPoint: MediaTime
    var stretch: Double
    var isTimeRemapEnabled: Bool
    var timeRemap: AnimatedProperty?
    var asset: MediaAsset?

    init(_ layer: Layer, asset: MediaAsset?) {
        source = layer.source
        startTime = layer.startTime
        inPoint = layer.inPoint
        outPoint = layer.outPoint
        stretch = layer.stretch
        isTimeRemapEnabled = layer.isTimeRemapEnabled
        timeRemap = layer.isTimeRemapEnabled ? layer.timeRemap : nil
        self.asset = asset
    }
}

extension EditorSession {
    // MARK: Validation

    /// The movie footage layer the tracker would follow: the tracked one, or the one selected.
    var trackableLayer: Layer? {
        guard let composition else { return nil }
        if let id = tracking.layerID, let layer = composition.layer(id) { return layer }
        return selectedLayers.count == 1 ? selectedLayers[0] : nil
    }

    /// Why `layer` can't be tracked, or nil.
    func trackProblem(_ layer: Layer?) -> String? {
        guard composition != nil else { return CommandReason.noComposition }
        guard let layer else { return "Select one movie footage layer to track." }
        guard let assetID = layer.source.assetID, let asset = project.asset(assetID) else {
            return "“\(layer.name)” isn't footage: only a movie can be tracked."
        }
        guard asset.kind == .video, asset.hasVideo, asset.info.duration > .zero else {
            return "“\(layer.name)” is \(asset.kind == .image ? "a still" : "sound"): only a movie can be tracked."
        }
        if layer.switches.is3D { return "“\(layer.name)” is a 3D layer: turn off its 3D switch to track it." }
        return nil
    }

    /// Why Track Motion can't start now, or nil.
    public var trackMotionProblem: String? {
        if tracking.progress != nil { return "An analysis is running." }
        guard composition != nil else { return CommandReason.noComposition }
        guard selectedLayers.count == 1 else { return "Select one movie footage layer to track." }
        return trackProblem(selectedLayers[0])
    }

    public var analyzeTrackProblem: String? {
        if tracking.progress != nil { return "An analysis is running." }
        guard let id = tracking.layerID else { return "Choose Track Motion with a movie layer selected first." }
        guard let layer = composition?.layer(id) else { return "The tracked layer is gone." }
        if let problem = trackProblem(layer) { return problem }
        return tracking.region.map { $0.width >= 4 && $0.height >= 4 } == true ? nil : "Draw a region at least 4 pixels across."
    }

    public var applyTrackProblem: String? {
        if tracking.progress != nil { return "An analysis is running." }
        guard let analysed = extras.analysedTrack, tracking.layerID == analysed.layerID, !tracking.path.isEmpty else {
            return "Analyze the track first."
        }
        guard activeCompositionID == analysed.compositionID, let layer = composition?.layer(analysed.layerID) else {
            return "The tracked layer is gone."
        }
        if let problem = trackProblem(layer) { return problem }
        let asset = layer.source.assetID.flatMap(project.asset)
        if TrackTiming(layer, asset: asset) != analysed.timing || tracking.region != analysed.request.region {
            return "“\(layer.name)” changed since the analysis (its source, timing or region): analyze it again."
        }
        return nil
    }

    // MARK: Commands

    /// Animation ▸ Track Motion: starts tracking the selected movie layer with a region at the centre
    /// of its picture, which the viewer shows for placing.
    @discardableResult
    public func startTracking() -> Bool {
        if let problem = trackMotionProblem { statusMessage = problem; return false }
        guard let layer = selectedLayers.first, let size = layer.source.assetID.flatMap(project.asset)?.info.video?.displaySize else { return false }
        cancelTrackingTask()
        extras.analysedTrack = nil
        var state = TrackingState()
        state.layerID = layer.id
        let side = max(16, Double(min(size.width, size.height)) / 6).rounded()
        state.region = Rect(x: (Double(size.width) - side) / 2, y: (Double(size.height) - side) / 2, width: side, height: side)
        state.isChoosingRegion = true
        tracking = state
        statusMessage = "Place the region over a detail that stays in view, then click Analyze."
        return true
    }

    /// Analyze: follows the region from the playhead forward and backward through the layer's visible
    /// range. Calls `completion` (on the main actor) when it finishes, fails or is cancelled.
    public func analyzeTrack(completion: (@MainActor () -> Void)? = nil) {
        if let problem = analyzeTrackProblem { statusMessage = problem; completion?(); return }
        guard let composition, let layerID = tracking.layerID, let layer = composition.layer(layerID),
              let asset = layer.source.assetID.flatMap(project.asset), let region = tracking.region else { completion?(); return }
        let frames = visibleFrames(of: layer, in: composition)
        guard let first = frames.first else { statusMessage = "“\(layer.name)” isn't visible in the composition."; completion?(); return }
        let sources = frames.map { sourceTime(of: layer, asset: asset, at: $0) }
        let fileFrame = asset.info.video?.frameRate.frameDuration ?? composition.frameRate.frameDuration
        let lower = max(.zero, sources.min() ?? .zero)
        let upper = min(asset.info.duration, (sources.max() ?? .zero) + fileFrame)
        guard lower < upper else { statusMessage = "“\(layer.name)” shows none of its movie in the composition."; completion?(); return }
        let playhead = layer.isActive(at: currentTime) ? playheadFrame : first
        let seed = min(max(sourceTime(of: layer, asset: asset, at: playhead), lower), upper - fileFrame)
        let request = TrackRequest(asset: asset, region: region, seedTime: seed, range: TimeRange(start: lower, end: upper))
        let timing = TrackTiming(layer, asset: asset)
        let compositionID = composition.id
        let tracker: MotionTracker = extras.motionTracker ?? { [services] request, progress in try await services.track(request, progress: progress) }

        cancelTrackingTask()
        var state = tracking
        state.isChoosingRegion = false
        state.progress = 0
        state.path = []
        state.lossReason = nil
        tracking = state
        extras.analysedTrack = nil
        let job = SessionJob(title: "Tracking \(layer.name)")
        extras.beginJob(job)
        extras.trackingJobID = job.id
        statusMessage = nil
        extras.trackingTask = Task { @MainActor [weak self] in
            let outcome: Result<TrackResult, Error>
            do {
                let jobID = job.id
                let result = try await tracker(request) { [weak self] value in
                    Task { @MainActor in self?.noteTrackingProgress(value, job: jobID) }
                }
                try Task.checkCancellation()
                outcome = .success(result)
            } catch {
                outcome = .failure(error)
            }
            guard let self else { return }
            self.extras.endJob(job.id)
            self.extras.trackingTask = nil
            self.extras.trackingJobID = nil
            var next = self.tracking
            next.progress = nil
            switch outcome {
            case .success(let result) where next.layerID == layerID:
                next.path = self.compositionPath(of: result, layer: layer, asset: asset, frames: frames)
                next.lossReason = result.lossReason
                self.extras.analysedTrack = AnalysedTrack(request: request, result: result, compositionID: compositionID, layerID: layerID, timing: timing)
                self.statusMessage = result.lossReason ?? (next.path.isEmpty ? "The tracker found nothing to follow." : "Tracked \(next.path.count) frames. Click Apply to make a null that follows them.")
            case .success:
                break
            case .failure(let error) where error is CancellationError:
                self.statusMessage = "Tracking was cancelled."
            case .failure(let error):
                self.statusMessage = (error as? PhasmaError)?.description ?? "“\(layer.name)” couldn't be tracked: \(error.localizedDescription)"
            }
            self.tracking = next
            completion?()
        }
    }

    /// Stops an analysis in progress (the region and any earlier path stay).
    public func cancelTrackAnalysis() {
        guard extras.trackingTask != nil else { return }
        extras.trackingTask?.cancel()
    }

    /// Reset: stops any analysis and forgets the tracker's state.
    public func resetTracking() {
        cancelTrackingTask()
        extras.analysedTrack = nil
        if tracking != TrackingState() { tracking = TrackingState() }
    }

    /// Apply: adds "Track Null 1" above the tracked layer with Position keys that follow the track,
    /// as one undoable step, and selects it. Returns the null's id.
    @discardableResult
    public func applyTrack() -> UUID? {
        if let problem = applyTrackProblem { statusMessage = problem; return nil }
        guard let analysed = extras.analysedTrack, let composition else { return nil }
        let keys: [Keyframe]
        do {
            keys = try extras.trackBaker(analysed.result, analysed.request, analysed.layerID, analysed.compositionID, project)
        } catch {
            statusMessage = (error as? PhasmaError)?.description ?? "The track couldn't be applied: \(error.localizedDescription)"
            return nil
        }
        guard let firstKey = keys.first else { statusMessage = "The track has no points inside the layer's range."; return nil }
        var null = Layer.null(name: uniqueLayerName("Track Null 1"), in: composition)
        null.startTime = .zero
        null.inPoint = .zero
        null.outPoint = composition.duration
        null.transform.position = AnimatedProperty(firstKey.value, keyframes: keys, isSpatial: true)
        let index = composition.layerIndex(analysed.layerID)
        guard insertNewLayer(null, named: "Apply Track", at: index) else { return nil }
        statusMessage = "“\(null.name)” follows the track: parent layers to it to move them with the picture."
        return null.id
    }

    // MARK: Internals

    func noteTrackingProgress(_ value: Double, job: UUID) {
        guard extras.trackingJobID == job, tracking.progress != nil else { return }
        let rounded = (min(max(value, 0), 1) * 100).rounded() / 100
        extras.updateJob(job, progress: rounded)
        if tracking.progress != rounded { tracking.progress = rounded }
    }

    func cancelTrackingTask() {
        extras.trackingTask?.cancel()
        extras.trackingTask = nil
        if let job = extras.trackingJobID { extras.endJob(job) }
        extras.trackingJobID = nil
        if tracking.progress != nil { tracking.progress = nil }
    }

    /// Composition frames where the layer shows, inside the composition.
    func visibleFrames(of layer: Layer, in composition: Composition) -> [MediaTime] {
        let rate = composition.frameRate
        let start = max(layer.inPoint, .zero), end = min(layer.outPoint, composition.duration)
        guard start < end else { return [] }
        var frames: [MediaTime] = []
        var index = rate.frameIndex(at: start)
        if rate.time(ofFrame: index) < start { index += 1 }
        while rate.time(ofFrame: index) < end {
            frames.append(rate.time(ofFrame: index))
            index += 1
        }
        return frames
    }

    /// The file time a footage layer shows at composition time `time`: its clock (start, stretch or
    /// time remap with its expression) and the file's interpreted frame rate and loops.
    func sourceTime(of layer: Layer, asset: MediaAsset, at time: MediaTime) -> MediaTime {
        var source: MediaTime
        if layer.isTimeRemapEnabled {
            let remapped = activeCompositionID.flatMap { id in
                preview.evaluator.value(of: PropertyAddress(compositionID: id, layerID: layer.id, path: .timeRemap), at: time)?.number
            } ?? layer.timeRemap.value(at: layer.layerTime(at: time)).number ?? 0
            source = MediaTime(seconds: remapped)
        } else {
            source = layer.sourceTime(at: time, sourceDuration: asset.info.duration)
        }
        if let assumed = asset.interpretation.frameRate, let native = asset.info.video?.frameRate, assumed.fps > 0 {
            source = source.scaled(by: assumed.fps / native.fps)
        }
        let duration = asset.info.duration
        if asset.interpretation.loopCount > 1, duration > .zero, source >= duration {
            source = MediaTime(ticks: source.ticks % duration.ticks)
        }
        return source
    }

    /// The track's centres at each composition frame the layer shows (in the layer's own pixels).
    func compositionPath(of result: TrackResult, layer: Layer, asset: MediaAsset, frames: [MediaTime]) -> [TrackingState.TrackedPoint] {
        guard !result.samples.isEmpty else { return [] }
        let half = (asset.info.video?.frameRate.frameDuration ?? MediaTime(seconds: 1.0 / 30)).ticks / 2
        let samples = result.samples
        return frames.compactMap { time in
            let source = sourceTime(of: layer, asset: asset, at: time)
            // The sample nearest the source time, if one was measured within half a file frame.
            var low = 0, high = samples.count
            while low < high {
                let mid = (low + high) / 2
                if samples[mid].time < source { low = mid + 1 } else { high = mid }
            }
            let candidates = [low - 1, low].filter { samples.indices.contains($0) }
            guard let best = candidates.min(by: { abs((samples[$0].time - source).ticks) < abs((samples[$1].time - source).ticks) }),
                  abs((samples[best].time - source).ticks) <= half else { return nil }
            return TrackingState.TrackedPoint(time: time, point: samples[best].center)
        }
    }
}
