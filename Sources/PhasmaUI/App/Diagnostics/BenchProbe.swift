// OWNER: Shell workstream (W8). Where the main thread's time goes during the bench (adapted from Kinema's
// BenchProbe): named sections add their thread CPU time while the bench runs (one Bool check otherwise).
// Sections may nest; `exclusive` is each section's own time with nested sections left out, so the
// breakdown adds up; `outermost` counts only time in sections not inside another.
import AppKit
import Darwin
import SwiftUI

@MainActor
enum BenchProbe {
    static var isEnabled = false
    /// Inclusive time per section: a section's own time plus every section inside it.
    private(set) static var totals: [String: Double] = [:]
    /// Exclusive time per section: what it did itself, sections inside it left out. These add up to
    /// `outermost`, so a breakdown of them never counts the same time twice.
    private(set) static var exclusive: [String: Double] = [:]
    private(set) static var outermost: Double = 0
    private static var depth = 0
    /// Time spent in sections nested directly inside each open section.
    private static var childTime: [Double] = []

    static func reset() {
        totals = [:]
        exclusive = [:]
        outermost = 0
        depth = 0
        childTime = []
    }

    static func measure<T>(_ name: String, _ body: () -> T) -> T {
        guard isEnabled else { return body() }
        let start = threadCPU()
        depth += 1
        childTime.append(0)
        defer {
            depth -= 1
            let spent = threadCPU() - start
            let inner = childTime.popLast() ?? 0
            totals[name, default: 0] += spent
            exclusive[name, default: 0] += max(spent - inner, 0)
            if childTime.isEmpty { outermost += spent } else { childTime[childTime.count - 1] += spent }
        }
        return body()
    }

    /// CPU time this thread has used, in seconds.
    nonisolated static func threadCPU() -> Double {
        var t = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t)
        return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
    }

    /// CPU time the whole process has used, in seconds.
    nonisolated static func processCPU() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6 + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
    }
}

/// A hosting view that names its panel for the bench: the time AppKit spends in its layout and display
/// passes (where SwiftUI re-evaluates the bodies that changed) goes to the bench's per-panel breakdown.
final class ProbedHostingView<Content: View>: NSHostingView<Content> {
    var probeName = "hosting view"
    private var isMeasuring = false

    convenience init(rootView: Content, probe: String) {
        self.init(rootView: rootView)
        probeName = probe
        sizingOptions = []
    }

    private func probe(_ body: () -> Void) {
        guard BenchProbe.isEnabled, !isMeasuring else { return body() }
        isMeasuring = true
        defer { isMeasuring = false }
        BenchProbe.measure(probeName, body)
    }

    override func layout() { probe { super.layout() } }
    override func updateConstraints() { probe { super.updateConstraints() } }
    override func viewWillDraw() { probe { super.viewWillDraw() } }
    override func display() { probe { super.display() } }
}
