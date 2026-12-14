// OWNER: lead (contract). The public signatures and their documented meaning are fixed. The bodies are
// stand-ins that refuse or return nothing: the Engine workstream writes them in `Analysis/`.
import Foundation
import PhasmaCore

/// One region of one movie to follow through time.
///
/// Everything is in the **file's own terms** so an analysis can be cached and reused however the
/// footage is used in compositions: times are the file's source times, and the region is in the
/// file's **display pixels** (after its rotation and pixel aspect; origin at the top-left, y down —
/// the same space as a footage layer's own pixels). Conversion to and from Vision's normalised,
/// bottom-left rectangles happens inside the tracker, exactly once.
public struct TrackRequest: Hashable, Sendable {
    public var asset: MediaAsset
    /// The region to follow, as drawn at `seedTime`.
    public var region: Rect
    public var seedTime: MediaTime
    /// The stretch of the file to analyse (it contains `seedTime`). The tracker works outward from
    /// the seed, forward to the end and backward to the start.
    public var range: TimeRange

    public init(asset: MediaAsset, region: Rect, seedTime: MediaTime, range: TimeRange) {
        self.asset = asset
        self.region = region
        self.seedTime = seedTime
        self.range = range
    }
}

public struct TrackSample: Hashable, Sendable {
    /// The source time of the frame this sample was measured on (the file's native frame times).
    public var time: MediaTime
    /// The centre of the tracked region in display pixels.
    public var center: Vec2
    /// 0…1, the tracker's own confidence.
    public var confidence: Double

    public init(time: MediaTime, center: Vec2, confidence: Double) {
        self.time = time
        self.center = center
        self.confidence = confidence
    }
}

public struct TrackResult: Hashable, Sendable {
    /// Ascending by time, one per analysed frame, covering the stretch that was followed reliably.
    public var samples: [TrackSample]
    /// Nil when the whole range was followed. Otherwise one plain sentence saying where and why the
    /// track was lost ("The track was lost at 00:00:03:12: the region left the picture.").
    public var lossReason: String?

    public init(samples: [TrackSample], lossReason: String? = nil) {
        self.samples = samples
        self.lossReason = lossReason
    }
}

extension EngineServices {
    /// Follows a region through a movie with Apple's Vision framework, reading the **original** file
    /// (never a proxy). Runs off the main thread at utility priority, reports progress 0…1, and stops
    /// promptly when the calling task is cancelled (throwing `CancellationError`). Results are cached
    /// by the file's fingerprint, the region, the times and the algorithm's revision, so asking again
    /// is immediate. Changes nothing in any project. Throws a `PhasmaError` with a plain sentence when
    /// the file can't be read or has no picture.
    public func track(_ request: TrackRequest, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> TrackResult {
        try await trackRegion(request, progress: progress)
    }

    /// Turns a track of a footage layer's file into Position keyframes for a **new, unparented 2D
    /// null** in the same composition: for each composition frame where the layer is visible and the
    /// track has a sample, the file's source time is found through the layer's clock (start time,
    /// stretch, time remap, the asset's interpretation), the tracked centre is carried through the
    /// layer's sampled transform (and its parents'), and the resulting composition-pixel point becomes
    /// a keyframe at that composition time (a null starting at 0 has layer time = composition time).
    /// Keys are linear in time and space. Throws a `PhasmaError` when the layer isn't footage, is 3D,
    /// or the result is for a different file.
    public func positionKeyframes(for result: TrackResult, of request: TrackRequest, layer layerID: UUID,
                                  in compositionID: UUID, project: Project) throws -> [Keyframe] {
        try bakeTrack(result, request: request, layerID: layerID, compositionID: compositionID, project: project)
    }

    /// The waveform of **one layer's own audible contribution** to its composition, for the layer's
    /// row in the timeline: `columns` min/max pairs per channel covering `range` of composition time
    /// (half-open), with the layer's timing, stretch, reverse, time remap and levels applied, and
    /// silence where the layer is out of range. For a nested composition it is that composition's mix.
    /// Empty when the layer makes no sound. Runs at utility priority; cancel the task when the visible
    /// range changes.
    public func layerWaveform(layer layerID: UUID, in compositionID: UUID, project: Project, range: TimeRange,
                              columns: Int) async -> [[WaveformColumn]] {
        await waveformForLayer(layerID, compositionID: compositionID, project: project, range: range, columns: columns)
    }
}
