// OWNER: lead (contract). PhasmaEval builds an audio plan from the document; PhasmaAudio mixes it.
import Foundation

/// One point of a level envelope. Levels between points are linear in decibels.
public struct AudioLevelPoint: Hashable, Sendable {
    /// Composition time of the plan's root composition.
    public var time: MediaTime
    /// Decibels; −120 or less is silence.
    public var left: Double
    public var right: Double

    public init(time: MediaTime, left: Double, right: Double) {
        self.time = time
        self.left = left
        self.right = right
    }
}

/// One stretch of one file's sound in a composition, with nesting already flattened: where it sounds
/// in the root composition's time, which part of the file it plays, how fast, and how loud.
public struct AudioSpan: Hashable, Sendable {
    public var assetID: UUID
    /// When it sounds, in the root composition's time.
    public var range: TimeRange
    /// The file's time at `range.start`.
    public var sourceStart: MediaTime
    /// Seconds of source per second of composition: 1 = normal, 0.5 = half speed, −1 = backward.
    /// (Time-remapped layers are approximated by spans of constant rate.)
    public var rate: Double
    /// The level envelope, sorted by time; before the first point and after the last it holds.
    /// Empty = 0 dB. Levels of every enclosing nested layer are already added in.
    public var levels: [AudioLevelPoint]

    public init(assetID: UUID, range: TimeRange, sourceStart: MediaTime = .zero, rate: Double = 1, levels: [AudioLevelPoint] = []) {
        self.assetID = assetID
        self.range = range
        self.sourceStart = sourceStart
        self.rate = rate
        self.levels = levels
    }
}

/// The sound of a composition: every audible span, flattened. An immutable value, built off the audio
/// thread and handed to the mixer whole.
public struct AudioPlan: Hashable, Sendable {
    public var sampleRate: Double
    public var duration: MediaTime
    public var spans: [AudioSpan]

    public init(sampleRate: Double = 48_000, duration: MediaTime = .zero, spans: [AudioSpan] = []) {
        self.sampleRate = sampleRate
        self.duration = duration
        self.spans = spans
    }

    public static let silence = AudioPlan()

    /// The files whose sound the plan uses (so the caller knows what to conform).
    public var assetIDs: Set<UUID> { Set(spans.map(\.assetID)) }
}
