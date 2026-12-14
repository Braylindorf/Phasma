// OWNER: Shell workstream (W8). Which diagnostics runner (if any) this launch is for.
import AppKit
import Foundation

@MainActor
public enum Diagnostics {
    nonisolated static var environment: [String: String] { ProcessInfo.processInfo.environment }

    /// True for snapshot, self-test and bench launches: no sound device, no system clipboard.
    nonisolated public static var isRunning: Bool {
        environment["PHASMA_SNAPSHOT"] != nil || environment["PHASMA_SELFTEST"] != nil || environment["PHASMA_BENCH"] != nil
    }

    /// Starts the requested runner. Returns true when one took over the launch.
    static func startIfRequested() -> Bool {
        if SnapshotRunner.startIfRequested() { return true }
        if Bench.startIfRequested() { return true }
        return SelfTest.startIfRequested()
    }
}
