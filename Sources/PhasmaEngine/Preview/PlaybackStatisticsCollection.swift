// OWNER: Engine workstream. Collects PlaybackStatistics under the engine lock.
import Foundation
import PhasmaCore

/// Cumulative preview work. A purge counts clearing the RAM preview, whether requested explicitly
/// or by the system's pressure handler. Layer counts are from this preview's render transactions.
package struct PreviewPlaybackDiagnostics: Sendable {
    package var previewCachePurges = 0
    package var previewCacheEvictions = 0
    package var layerCacheAdmissions = 0
    package var layerCacheEvictions = 0
    package var preparedFrames = 0
    package var totalPreparationMilliseconds = 0.0
    package var maxPreparationMilliseconds = 0.0
}

struct PlaybackStatisticsCollection {
    private static let window: UInt64 = 1_000_000_000
    private var started: UInt64?
    private var stopped: UInt64?
    private var deliveries: [UInt64] = []
    private var preparations: [(at: UInt64, milliseconds: Double)] = []
    private var hits = 0
    private var delivered = 0
    private var deliveredScale: Double?
    private(set) var deliveredShutter: SIMD2<Int>?

    mutating func finish(at now: UInt64) {
        if stopped == nil { stopped = now }
    }

    mutating func recordDelivery(at now: UInt64, hit: Bool, scale: Double, shutter: SIMD2<Int>? = nil) {
        if started == nil { started = now }
        delivered += 1
        if hit { hits += 1 }
        deliveredScale = scale
        deliveredShutter = shutter
        let expired = deliveries.prefix(while: { now - $0 >= Self.window }).count
        deliveries.removeFirst(max(0, expired - 1))
        deliveries.append(now)
    }

    mutating func recordPreparation(at now: UInt64, milliseconds: Double) {
        preparations.removeFirst(preparations.prefix(while: { now - $0.at >= Self.window }).count)
        preparations.append((now, milliseconds))
    }

    func read(at now: UInt64, into statistics: inout PlaybackStatistics) {
        let end = stopped ?? now
        statistics.deliveredFrames = delivered
        if let deliveredScale { statistics.deliveredScale = deliveredScale }
        if delivered > 0 { statistics.cacheHitFraction = Double(hits) / Double(delivered) }
        if let started, end - started >= Self.window {
            // Measure cadence across the window boundary so fractional rates stay fractional.
            // When delivery stalls, include time since the latest frame in the elapsed span.
            let inWindow = deliveries.drop(while: { end - $0 >= Self.window })
            if let last = inWindow.last {
                let firstIndex = max(deliveries.startIndex, inWindow.startIndex - 1)
                let first = deliveries[firstIndex]
                let intervals = deliveries.endIndex - firstIndex - 1
                if intervals > 0, last > first {
                    let meanSpacing = (last - first) / UInt64(intervals)
                    let tail = end - last
                    let overdue = tail > meanSpacing ? tail - meanSpacing : 0
                    let span = last - first + overdue
                    statistics.deliveredFramesPerSecond = Double(intervals) * Double(Self.window) / Double(span)
                } else {
                    statistics.deliveredFramesPerSecond = Double(inWindow.count)
                }
            } else {
                statistics.deliveredFramesPerSecond = 0
            }
        }
        var count = 0
        var total = 0.0
        for preparation in preparations where end - preparation.at < Self.window {
            count += 1
            total += preparation.milliseconds
        }
        if count > 0 { statistics.preparationMilliseconds = total / Double(count) }
    }
}

extension PreviewEngine {
    /// Work and cache events attributable to this preview, read without scheduling a frame.
    package var playbackDiagnostics: PreviewPlaybackDiagnostics { lock.withLock { cache.diagnostics } }

    /// The most recently delivered shutter sample count and the authored count.
    package var deliveredPlaybackShutter: SIMD2<Int>? { lock.withLock { cache.statistics.deliveredShutter } }

    func collectPlaybackStatistics() -> PlaybackStatistics {
        var statistics = lock.withLock { () -> PlaybackStatistics in
            var s = PlaybackStatistics()
            s.isPlaying = status.isPlaying
            s.isCaching = status.isCaching
            s.droppedFrames = status.droppedFrames
            s.deliveredScale = status.deliveredScale
            cache.statistics.read(at: DispatchTime.now().uptimeNanoseconds, into: &s)
            if let active {
                s.targetFramesPerSecond = active.frameRate.fps
                let range = workFrames(active, wholeComposition: wholeComposition)
                s.rangeFrames = range.count
                s.cachedFrames = cache.verifiedCount(in: range, scale: s.deliveredScale)
            }
            return s
        }
        statistics.memory = memoryCacheUsage
        return statistics
    }
}
