// OWNER: lead (contract)
import Foundation
import Synchronization

/// Work the benchmark gate counts to prove that nothing happens when nothing should: text shaped
/// while only another layer moved, command buffers submitted while the app is idle.
public enum Activity: Int, CaseIterable, Sendable {
    /// One call into Core Text to shape a line or paragraph (PhasmaVector's text shaper).
    case textShaping
    /// One Metal command buffer committed by the compositor (frames, effects, exports).
    case renderSubmission
    /// One committed by the composition viewer's own drawing (presenting a frame, overlays).
    case viewerSubmission
    /// One committed by the timeline's canvases.
    case timelineSubmission
    /// One committed by the media layer (colour conversion, proxies, thumbnails).
    case mediaSubmission
}

/// Process-wide counters, safe from any thread and cheap enough to leave on in release builds
/// (one uncontended lock per event; these are per-frame and per-shaping events, never per-pixel).
/// Record at the place the work really happens, not where it is requested. Read deltas:
/// `let before = ActivityCounters.snapshot()` … `ActivityCounters.snapshot().since(before)`.
public enum ActivityCounters {
    public struct Snapshot: Hashable, Sendable {
        public var counts: [Int]
        public subscript(_ activity: Activity) -> Int { counts[activity.rawValue] }
        /// Every Metal submission, whoever made it.
        public var submissions: Int { self[.renderSubmission] + self[.viewerSubmission] + self[.timelineSubmission] + self[.mediaSubmission] }
        public func since(_ earlier: Snapshot) -> Snapshot { Snapshot(counts: zip(counts, earlier.counts).map { $0 - $1 }) }
    }

    private static let counts = Mutex([Int](repeating: 0, count: Activity.allCases.count))

    public static func record(_ activity: Activity, _ amount: Int = 1) {
        counts.withLock { $0[activity.rawValue] += amount }
    }

    public static func snapshot() -> Snapshot { Snapshot(counts: counts.withLock { $0 }) }
}
