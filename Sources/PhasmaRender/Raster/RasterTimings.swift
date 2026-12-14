import Foundation

/// Optional CPU phase timings. Only collected by the release render benchmark.
final class RasterTimings {
    struct Totals {
        var hashAndNormalize: UInt64 = 0
        var flatten: UInt64 = 0
        var sweep: UInt64 = 0
        var upload: UInt64 = 0
        var encode: UInt64 = 0
        var atlasPasses = 0
        var directFillPasses = 0
        var isolatedGroups = 0
        var spans = 0
    }

    static let enabled = ProcessInfo.processInfo.environment["PHASMA_RENDER_BENCH"] != nil
    private(set) var totals = Totals()

    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    func add(_ phase: WritableKeyPath<Totals, UInt64>, since start: UInt64) {
        totals[keyPath: phase] += Self.now() - start
    }

    func count(_ counter: WritableKeyPath<Totals, Int>, _ amount: Int = 1) {
        totals[keyPath: counter] += amount
    }
}
