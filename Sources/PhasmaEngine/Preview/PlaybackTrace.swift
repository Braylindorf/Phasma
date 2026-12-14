import Foundation

/// Probe hooks are scoped to a transport. The default path keeps no per-frame trace.
package enum PlaybackTrace {
    @TaskLocal package static var fixedShutter = false
    @TaskLocal package static var record: (@Sendable (Event) -> Void)?

    package enum Event: Sendable {
        case preparation(index: Int, scale: Double, cap: Int?, samples: Int, cacheHit: Bool,
                         plan: Double, gather: Double, admission: Double, encode: Double, gpu: Double)
        case deadline(sequence: Int, index: Int, scale: Double, cap: Int?, ready: Bool, delivered: Bool)
    }
}
