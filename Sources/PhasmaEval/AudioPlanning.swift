import Foundation
import PhasmaCore

/// An affine piece of a nested clock, anchored at an exact root tick.
private struct AudioClock {
    let range: TimeRange
    let origin: MediaTime
    let rate: Double

    func time(at root: MediaTime) -> MediaTime {
        origin + scaledTime(root - range.start, by: rate)
    }

    func restricted(to range: TimeRange) -> Self {
        Self(range: range, origin: time(at: range.start), rate: rate)
    }

    /// First root tick at or above the local edge for forward playback, or strictly below it
    /// for reverse playback. The opposite inequalities keep reverse half-open ranges disjoint.
    func crossing(_ edge: MediaTime) -> MediaTime {
        let offset = Double((edge - origin).ticks) / rate
        let ticks = rate > 0 ? offset.rounded(.up) : offset.rounded(.down) + 1
        return range.start + MediaTime(ticks: Int64(min(max(0, ticks), Double(range.duration.ticks))))
    }

    func clipped(to local: TimeRange) -> Self? {
        guard !local.isEmpty else { return nil }
        if rate == 0 { return local.contains(origin) ? self : nil }
        let start = crossing(rate > 0 ? local.start : local.end)
        let end = crossing(rate > 0 ? local.end : local.start)
        return end > start ? restricted(to: TimeRange(start: start, end: end)) : nil
    }
}

private struct AudioLevelSource {
    let clock: AudioClock
    let compositionID: UUID
    let layer: Layer
}

struct AudioPlanner {
    let evaluation: Evaluation

    func plan(_ composition: Composition) -> AudioPlan {
        let range = TimeRange(start: .zero, duration: composition.duration)
        var spans: [AudioSpan] = []
        visit(composition, clock: AudioClock(range: range, origin: .zero, rate: 1), ancestors: [],
              levels: [], into: &spans)
        return AudioPlan(sampleRate: evaluation.evaluator.project.audioSampleRate, duration: composition.duration,
                         spans: spans.sorted { $0.range.start < $1.range.start })
    }

    private func visit(_ composition: Composition, clock: AudioClock, ancestors: [UUID], levels: [AudioLevelSource],
                       into spans: inout [AudioSpan]) {
        guard ancestors.count < Evaluation.maxNesting, !ancestors.contains(composition.id),
              let clock = clock.clipped(to: TimeRange(start: .zero, duration: composition.duration)) else { return }
        let solo = composition.layers.contains { $0.switches.isSolo }
        for layer in composition.layers where layer.hasAudioProperties && layer.switches.isAudible && (!solo || layer.switches.isSolo) {
            guard let active = clock.clipped(to: layer.range) else { continue }
            let levelSource = AudioLevelSource(clock: active, compositionID: composition.id, layer: layer)
            let allLevels = levels + [levelSource]
            switch layer.source {
            case .footage(let id):
                guard let asset = evaluation.index.assets[id], asset.hasAudio else { continue }
                let timing = FootageTiming(asset)
                for mapped in sourceClocks(layer, comp: composition, duration: timing.duration, clock: active) {
                    for audible in fileClocks(mapped, timing: timing) {
                        spans.append(AudioSpan(assetID: id, range: audible.range, sourceStart: audible.origin, rate: audible.rate,
                                               levels: envelope(allLevels, in: audible.range)))
                    }
                }
            case .precomp(let id):
                guard let child = evaluation.index.compositions[id], id != composition.id, !ancestors.contains(id) else { continue }
                for mapped in sourceClocks(layer, comp: composition, duration: child.duration, clock: active) {
                    visit(child, clock: mapped, ancestors: ancestors + [composition.id], levels: allLevels, into: &spans)
                }
            default: break
            }
        }
    }

    private func fileClocks(_ mapped: AudioClock, timing: FootageTiming) -> [AudioClock] {
        guard timing.cycle > .zero,
              let playable = mapped.clipped(to: TimeRange(start: .zero, duration: timing.duration)) else { return [] }
        if timing.rate == 1, timing.cycle == timing.duration { return [playable] }

        let last = playable.time(at: playable.range.end - MediaTime(ticks: 1))
        let firstCycle = max(0, min(playable.origin.ticks, last.ticks) / timing.cycle.ticks)
        let finalCycle = min(timing.duration.ticks - 1, max(playable.origin.ticks, last.ticks)) / timing.cycle.ticks
        guard firstCycle <= finalCycle else { return [] }
        return (firstCycle...finalCycle).compactMap { index in
            let start = MediaTime(ticks: index * timing.cycle.ticks)
            guard let run = playable.clipped(to: TimeRange(start: start, duration: timing.cycle)) else { return nil }
            let origin = scaledTime(run.origin - start, by: timing.rate)
            let completeCycle = scaledTime(timing.cycle, by: timing.rate) == timing.fileDuration
            let fileClock = AudioClock(range: run.range,
                                       origin: completeCycle ? min(origin, timing.fileDuration - MediaTime(ticks: 1)) : origin,
                                       rate: run.rate * timing.rate)
            return completeCycle ? fileClock : fileClock.clipped(to: TimeRange(start: .zero, duration: timing.fileDuration))
        }
    }

    private func sourceClocks(_ layer: Layer, comp: Composition, duration: MediaTime, clock: AudioClock) -> [AudioClock] {
        guard layer.isTimeRemapEnabled else {
            let speed = layer.stretch == 0 || !layer.stretch.isFinite ? 1 : 100 / layer.stretch
            let rate = clock.rate * speed
            guard rate.isFinite else { return [] }
            let reverseOrigin = max(.zero, duration - MediaTime(ticks: 1))
            let origin = sourceTimeFromStretch(layer, at: clock.origin, duration: reverseOrigin)
            return [AudioClock(range: clock.range, origin: origin, rate: rate)]
        }

        func source(_ root: MediaTime) -> MediaTime {
            evaluation.sourceTime(layer, in: comp, at: clock.time(at: root), duration: duration)
        }
        if clock.rate == 0 || (layer.timeRemap.keyframes.isEmpty && layer.timeRemap.expression?.isEnabled != true) {
            return [AudioClock(range: clock.range, origin: source(clock.range.start), rate: 0)]
        }

        let property = layer.timeRemap
        let dynamic = property.expression?.isEnabled == true
        let cuts = splitPoints(property, startTime: layer.startTime, clock: clock, in: clock.range, bracketHolds: dynamic)
        // A quarter of a conformed audio sample is the source-time approximation budget.
        let sampleRate = evaluation.evaluator.project.audioSampleRate
        let tolerance = Double(MediaTime.ticksPerSecond) / max(48_000, sampleRate) * 0.25
        let maxInterval = dynamic ? comp.frameRate.frameDuration : nil
        var result: [AudioClock] = []
        for (a, b) in zip(cuts, cuts.dropFirst()) {
            let origin = source(a)
            let range = TimeRange(start: a, end: b)
            if b - a == MediaTime(ticks: 1) {
                result.append(AudioClock(range: range, origin: origin, rate: 0))
                continue
            }
            if !dynamic {
                let midpoint = clock.time(at: a + MediaTime(ticks: (b - a).ticks / 2)) - layer.startTime
                let upper = property.index(atOrAfter: midpoint)
                if let upper, upper > 0 {
                    let first = property.keyframes[upper - 1], second = property.keyframes[upper]
                    if first.interpolationOut != .bezier, second.interpolationIn != .bezier, first.interpolationOut != .hold {
                        let delta = (second.value.number ?? 0) - (first.value.number ?? 0)
                        let rate = delta / (second.time - first.time).seconds * clock.rate
                        if rate.isFinite {
                            result.append(AudioClock(range: range, origin: origin, rate: rate))
                            continue
                        }
                    } else if first.interpolationOut != .hold {
                        approximateClock(a, origin, b, source(b), source: source, tolerance: tolerance,
                                         maxInterval: maxInterval, into: &result)
                        continue
                    }
                }
                result.append(AudioClock(range: range, origin: origin, rate: 0))
            } else {
                approximateClock(a, origin, b, source(b), source: source, tolerance: tolerance,
                                 maxInterval: maxInterval, into: &result)
            }
        }
        return result
    }

    private func approximateClock(_ start: MediaTime, _ lo: MediaTime, _ end: MediaTime, _ hi: MediaTime,
                                  source: (MediaTime) -> MediaTime, tolerance: Double, maxInterval: MediaTime?,
                                  into result: inout [AudioClock]) {
        let width = end - start
        let probes = interiorProbes(start, end)
        let rate = Double((hi - lo).ticks) / Double(width.ticks)
        let split = !probes.isEmpty && ((maxInterval.map { width > $0 } ?? false) || probes.contains {
            let predicted = Double(($0 - start).ticks) * rate
            return abs(Double((source($0) - lo).ticks) - predicted) > tolerance
        })
        if split {
            let mid = start + MediaTime(ticks: width.ticks / 2)
            let value = source(mid)
            approximateClock(start, lo, mid, value, source: source, tolerance: tolerance, maxInterval: maxInterval, into: &result)
            approximateClock(mid, value, end, hi, source: source, tolerance: tolerance, maxInterval: maxInterval, into: &result)
        } else {
            result.append(AudioClock(range: TimeRange(start: start, end: end), origin: lo, rate: rate))
        }
    }

    private func envelope(_ sources: [AudioLevelSource], in range: TimeRange) -> [AudioLevelPoint] {
        func levels(_ root: MediaTime) -> Vec2 {
            sources.reduce(.zero) { sum, source in
                let at = source.clock.time(at: root)
                let value = evaluation.sample(source.layer.audioLevels, path: .audioLevels, layer: source.layer,
                                              in: source.compositionID, at: at)
                return sum + (value.vec2 ?? .zero)
            }
        }

        let animated = sources.filter {
            $0.clock.rate != 0 && ($0.layer.audioLevels.keyframes.count > 1 || $0.layer.audioLevels.expression?.isEnabled == true)
        }
        let first = levels(range.start)
        var points = [AudioLevelPoint(time: range.start, left: first.x, right: first.y)]
        guard !animated.isEmpty else { return points }
        var cuts: Set<MediaTime> = [range.start, range.end]
        for source in animated {
            cuts.formUnion(splitPoints(source.layer.audioLevels, startTime: source.layer.startTime,
                                        clock: source.clock, in: range, bracketHolds: true))
        }
        let maxInterval = animated.contains { $0.layer.audioLevels.expression?.isEnabled == true }
            ? MediaTime(ticks: MediaTime.ticksPerSecond / 120) : nil

        func append(_ a: MediaTime, _ left: Vec2, _ b: MediaTime, _ right: Vec2) {
            let width = b - a
            let probes = interiorProbes(a, b)
            if !probes.isEmpty, (maxInterval.map { width > $0 } ?? false) || probes.contains(where: { probe in
                let approximate = left + (right - left) * (Double((probe - a).ticks) / Double(width.ticks))
                let error = levels(probe) - approximate
                return max(abs(error.x), abs(error.y)) > 0.04
            }) {
                let mid = a + MediaTime(ticks: width.ticks / 2)
                let exact = levels(mid)
                append(a, left, mid, exact)
                append(mid, exact, b, right)
            } else {
                points.append(AudioLevelPoint(time: b, left: right.x, right: right.y))
            }
        }

        let sorted = cuts.sorted()
        var previous = first
        for (a, b) in zip(sorted, sorted.dropFirst()) {
            let value = levels(b)
            append(a, previous, b, value)
            previous = value
        }
        return points
    }

    private func splitPoints(_ property: AnimatedProperty, startTime: MediaTime, clock: AudioClock,
                             in range: TimeRange, bracketHolds: Bool) -> [MediaTime] {
        var cuts: Set<MediaTime> = [range.start, range.end]
        guard clock.rate != 0 else { return cuts.sorted() }
        for i in property.keyframes.indices {
            let cut = clock.crossing(startTime + property.keyframes[i].time)
            if cut > range.start, cut < range.end { cuts.insert(cut) }
            if bracketHolds, i > 0, property.keyframes[i - 1].interpolationOut == .hold {
                let before = cut - MediaTime(ticks: 1)
                if before > range.start, before < range.end { cuts.insert(before) }
            }
        }
        return cuts.sorted()
    }

    private func interiorProbes(_ start: MediaTime, _ end: MediaTime) -> [MediaTime] {
        let width = (end - start).ticks
        guard width > 1 else { return [] }
        let quarter = width / 4
        let middle = start + MediaTime(ticks: width / 2)
        return quarter > 0 ? [start + MediaTime(ticks: quarter), middle, end - MediaTime(ticks: quarter)] : [middle]
    }
}
