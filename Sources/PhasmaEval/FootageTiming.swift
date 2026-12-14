import Foundation
import PhasmaCore

/// The conformed clock runs across all repeats, then maps back to the original file.
struct FootageTiming {
    let cycle: MediaTime
    let duration: MediaTime
    let rate: Double
    let nativeRate: FrameRate?
    let conformedRate: FrameRate?
    let fileDuration: MediaTime

    init(_ asset: MediaAsset) {
        fileDuration = max(.zero, asset.info.duration)
        nativeRate = asset.info.video?.frameRate
        conformedRate = asset.interpretation.frameRate ?? nativeRate
        if let nativeRate, let conformedRate, nativeRate != conformedRate, fileDuration > .zero {
            rate = conformedRate.fps / nativeRate.fps
            let frames = nativeRate.frameIndex(at: fileDuration - MediaTime(ticks: 1)) + 1
            cycle = conformedRate.time(ofFrame: frames)
        } else {
            rate = 1
            cycle = fileDuration
        }
        duration = MediaTime(ticks: MediaTime.mulDiv(cycle.ticks, Int64(max(1, asset.interpretation.loopCount)), 1, rounding: .down))
    }

    func frame(at time: MediaTime) -> MediaTime {
        guard let nativeRate, let conformedRate, cycle > .zero else { return .zero }
        // Preserve the held first/last frame at the edges of a layer extended past its source.
        let bounded = min(max(.zero, time), duration - MediaTime(ticks: 1))
        let local = MediaTime(ticks: bounded.ticks % cycle.ticks)
        return nativeRate.time(ofFrame: conformedRate.frameIndex(at: local))
    }

    /// A continuous reverse clock starts on the last frame's sample, rather than just
    /// inside its trailing edge (the origin used when selecting discrete frames).
    var reverseBlendOrigin: MediaTime {
        guard let conformedRate, cycle > .zero, duration > .zero else { return .zero }
        let lastTick = duration.ticks - 1
        let local = MediaTime(ticks: lastTick % cycle.ticks)
        return MediaTime(ticks: lastTick - local.ticks) + conformedRate.floor(local)
    }

    /// Adjacent original-file sample times and the second sample's share, measured on
    /// the conformed clock. The order is independent of playback direction.
    func blend(at time: MediaTime) -> (first: MediaTime, second: MediaTime, weight: Double)? {
        guard let nativeRate, let conformedRate, cycle > .zero, time > .zero, time < duration else { return nil }
        let local = MediaTime(ticks: time.ticks % cycle.ticks)
        let index = conformedRate.frameIndex(at: local)
        let start = conformedRate.time(ofFrame: index)
        let next = conformedRate.time(ofFrame: index + 1)
        let first = nativeRate.time(ofFrame: index)
        let offset = (local - start).ticks
        guard offset > 1 else { return (first, first, 0) }
        let interval = min(cycle, next) - start
        let second: MediaTime
        if next < cycle {
            second = nativeRate.time(ofFrame: index + 1)
        } else if time - local + cycle < duration {
            second = .zero
        } else {
            return (first, first, 0)
        }
        guard first != second else { return (first, first, 0) }
        if interval.ticks - offset <= 1 { return (second, second, 0) }
        return (first, second, Double(offset) / Double(interval.ticks))
    }
}


extension Evaluator {
    /// The conformed duration of a footage asset, including repeats. Stills have no finite duration.
    public func footageDuration(for assetID: UUID) -> MediaTime? {
        guard let asset = index.assets[assetID], asset.kind != .image else { return nil }
        return FootageTiming(asset).duration
    }
}
