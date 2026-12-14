// OWNER: Authoring workstream (B2). What the app does while nobody is doing anything, for the bench's idle
// rows: process and main-thread CPU, Metal command buffers by subsystem (`ActivityCounters`, goal 0),
// how many times the main run loop woke (timers, display links, events: each is a wakeup the idle app
// shouldn't need) and the process's idle-exit and interrupt wakeups from the kernel's accounting.
import AppKit
import Darwin
import PhasmaCore

@MainActor
struct IdleSample {
    var wall: Double
    var processCPU: Double
    var mainCPU: Double
    var activity: ActivityCounters.Snapshot
    /// Times the main run loop woke from waiting, the one wake that ends the sample left out.
    var mainWakeups: Int
    /// Package idle exits plus interrupt wakeups of the whole process (nil when unavailable).
    var processWakeups: Int?

    /// Samples `seconds` of whatever the app does by itself.
    static func take(seconds: Double) async -> IdleSample {
        let counter = WakeCounter()
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, 0) { _, _ in
            MainActor.assumeIsolated { counter.count += 1 }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        defer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
        let activity = ActivityCounters.snapshot(), wakeups = kernelWakeups()
        let process = BenchProbe.processCPU(), main = BenchProbe.threadCPU(), start = CACurrentMediaTime()
        try? await Task.sleep(for: .seconds(seconds))
        let wall = CACurrentMediaTime() - start
        return IdleSample(wall: wall, processCPU: BenchProbe.processCPU() - process, mainCPU: BenchProbe.threadCPU() - main,
                          activity: ActivityCounters.snapshot().since(activity), mainWakeups: max(counter.count - 1, 0),
                          processWakeups: zip2(kernelWakeups(), wakeups).map { $0 - $1 })
    }

    @MainActor final class WakeCounter { var count = 0 }

    private static func zip2(_ a: Int?, _ b: Int?) -> (Int, Int)? { if let a, let b { (a, b) } else { nil } }

    /// The kernel's count of this process's idle exits and interrupt wakeups.
    nonisolated static func kernelWakeups() -> Int? {
        var info = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        guard status == 0 else { return nil }
        return Int(info.ri_pkg_idle_wkups + info.ri_interrupt_wkups)
    }
}

/// A controller that keeps its own per-gesture cost counters (the viewer's and the timeline's, B1's).
/// The bench reports them beside its probe when the controller adopts this; until it does, the probe's
/// exclusive sections are the breakdown.
@MainActor
protocol GestureCostReporting: AnyObject {
    /// Main-thread seconds by named stage (hit-testing, the model edit, the overlay, …) since the last reset.
    var gestureCosts: [String: Double] { get }
    func resetGestureCosts()
}

extension Bench {
    static func resetGestureCosts(_ objects: [AnyObject]) {
        for case let reporter as GestureCostReporting in objects { reporter.resetGestureCosts() }
    }

    /// The controllers' own counters, per event, when they keep them.
    static func gestureCostLines(_ objects: [AnyObject], events: Int) -> [String] {
        objects.compactMap { $0 as? GestureCostReporting }.flatMap { reporter in
            ["  \(type(of: reporter)) counters:"] + reporter.gestureCosts.sorted { $0.value > $1.value }.map { name, total in
                "    \(name): \(String(format: "%.3f", total / Double(events) * 1000)) ms/event"
            }
        }
    }
}
