// OWNER: Interface workstream (U2, Round 5B). Collapses a burst of reports from engine threads into one
// hop to the main thread: the first `raise()` since the last `lower()` returns true (hop now), the rest
// return false (a hop is already on its way and will see their news).
import os

nonisolated final class CoalescedFlag: Sendable {
    // Its own unfair lock guards it; touched once per engine report and once per main-thread hop.
    private let state = OSAllocatedUnfairLock(initialState: false)

    /// Marks a hop as due. True when the caller should send it (none was pending).
    func raise() -> Bool {
        state.withLock { pending in
            defer { pending = true }
            return !pending
        }
    }

    /// The hop arrived: the next report sends another.
    func lower() { state.withLock { $0 = false } }
}
