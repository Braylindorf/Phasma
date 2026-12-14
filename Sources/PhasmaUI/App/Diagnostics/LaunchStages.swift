// OWNER: Authoring workstream (B2). Where launch time goes: each stage from process start to the first
// usable display, timed on the main thread in every launch (a clock read per stage) and written by the
// bench to bench.txt — process start to `main`, the main menu, the engine's services, the timeline's
// Metal renderer, the window and workspace, the first layout and the first display.
import Foundation
import QuartzCore

@MainActor
enum LaunchStages {
    /// (name, seconds since process start when it ended, seconds it took).
    private(set) static var stages: [(name: String, end: Double, duration: Double)] = []
    private static var last: Double?
    /// Stages are recorded until the first display; later windows (a new project) aren't launch.
    private static var isRecording = true

    /// Seconds since the process started.
    static func elapsed() -> Double { Date().timeIntervalSince(PhasmaLauncher.processStart) }

    /// Notes that `name` ended now; it took the time since the previous mark (or since process start).
    static func mark(_ name: String) {
        guard isRecording else { return }
        let now = elapsed()
        stages.append((name, now, now - (last ?? 0)))
        last = now
    }

    /// Times `body` as the stage `name`.
    static func measure<T>(_ name: String, _ body: () throws -> T) rethrows -> T {
        guard isRecording else { return try body() }
        let start = CACurrentMediaTime()
        defer {
            if name == "first_display" { isRecording = false }
            let duration = CACurrentMediaTime() - start
            let now = elapsed()
            stages.append((name, now, duration))
            last = now
        }
        return try body()
    }

    /// bench.txt lines: `launch_stage_<name>_ms: <duration> ms (ends at <t> s)`, in order.
    static func report() -> [String] {
        stages.map { stage in
            "launch_stage_\(stage.name)_ms: \(String(format: "%.1f", stage.duration * 1000)) ms (ends \(String(format: "%.3f", stage.end)) s after process start)"
        }
    }
}
