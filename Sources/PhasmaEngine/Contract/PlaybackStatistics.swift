// OWNER: lead (contract). What the playback statistics readout shows and how it is read. The Engine
// workstream owns how the numbers are collected (`Preview/PlaybackStatisticsCollection.swift`).
import Foundation
import PhasmaCore

/// How playback is going, for the statistics readout (View ▸ Show Playback Statistics).
///
/// **Pulled, not pushed.** Nothing here is delivered per frame and nothing here belongs in SwiftUI
/// observation: a readout reads `PreviewEngine.playbackStatistics` on its own timer (a few times a
/// second, only while playing, plus once when playback stops) and draws it in AppKit. Reading is cheap
/// (a copy under the engine lock) and never waits on rendering.
///
/// "Delivered" is the engine handing a frame to its frame observers at its deadline. What the
/// viewer actually put on screen is the viewer's own count (`ViewerView.presentedFrameCount`); a
/// readout that shows both labels them separately.
public struct PlaybackStatistics: Hashable, Sendable {
    /// True while playing (including RAM playback after a fill).
    public var isPlaying = false
    /// True while the RAM preview is being filled before playback.
    public var isCaching = false
    /// The composition's frame rate, frames per second (0 with nothing shown).
    public var targetFramesPerSecond: Double = 0
    /// Frames delivered per second over the most recent second of playback (a rolling window on a
    /// monotonic clock), or nil before a full window has passed since playback started.
    public var deliveredFramesPerSecond: Double?
    /// Frames delivered since playback last started.
    public var deliveredFrames = 0
    /// Frames late or skipped since playback last started (the same count as `PreviewStatus`).
    public var droppedFrames = 0
    /// Of the frames delivered since playback started, how many came from the RAM preview (0…1), or
    /// nil before the first.
    public var cacheHitFraction: Double?
    /// The mean wall time to prepare a frame that was not cached (plan, decode, render), in
    /// milliseconds, over the frames prepared in the most recent second; nil when none were prepared.
    public var preparationMilliseconds: Double?
    /// The resolution playback is delivering (1, 0.5, 1/3, 0.25).
    public var deliveredScale = 1.0
    /// Frames of the previewed range (the work area, or the whole composition) cached at the
    /// delivered resolution.
    public var cachedFrames = 0
    /// Frames in the previewed range.
    public var rangeFrames = 0
    /// Resident cache memory at the moment of reading.
    public var memory = EngineMemoryUsage(previewBytes: 0, mediaBytes: 0, layerBytes: 0, texturePoolBytes: 0)

    public init() {}
}

extension PreviewEngine {
    /// The statistics now. Safe from any thread; cheap; never blocks on rendering.
    public var playbackStatistics: PlaybackStatistics { collectPlaybackStatistics() }
}
