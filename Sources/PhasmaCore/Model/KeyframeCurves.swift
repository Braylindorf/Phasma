import Foundation
import simd

extension AnimatedProperty {
    /// The signed speed of a scalar, or the magnitude of a vector's velocity in units per second.
    public func speed(at time: MediaTime) -> Double {
        let rates = velocity(at: time)
        if kind == .number { return rates.first ?? 0 }
        return rates.reduce(0) { $0 + $1 * $1 }.squareRoot()
    }

    /// Uniform samples including both endpoints, using the same sampler as the evaluator.
    public func valueCurve(in range: TimeRange, samples: Int) -> [(time: MediaTime, value: PropertyValue)] {
        guard samples > 0 else { return [] }
        return (0..<samples).map {
            let time = range.start + range.duration.scaled(by: Double($0) / Double(max(1, samples - 1)))
            return (time, value(at: time))
        }
    }

    /// Changes selected sides. A newly curved side starts with the existing segment's slope.
    public mutating func convertInterpolation(in incoming: KeyInterpolation?, out outgoing: KeyInterpolation?, of ids: Set<UUID>) {
        var updated = keyframes
        for i in updated.indices where ids.contains(updated[i].id) {
            if let incoming {
                if incoming == .bezier && updated[i].interpolationIn != .bezier && i > 0 {
                    updated[i].easeIn = segmentSlope(at: i - 1).map { TemporalEase(speed: $0) }
                }
                updated[i].interpolationIn = incoming
                updated[i].isAutoBezier = false
            }
            if let outgoing {
                if outgoing == .bezier && updated[i].interpolationOut != .bezier && i + 1 < updated.count {
                    updated[i].easeOut = segmentSlope(at: i).map { TemporalEase(speed: $0) }
                }
                updated[i].interpolationOut = outgoing
                updated[i].isAutoBezier = false
            }
        }
        keyframes = updated
    }

    /// Gives each selected key a common incoming and outgoing slope. Extrema come to rest.
    /// Spatial tangents use the Bézier form of the uniform Catmull–Rom spline.
    public mutating func makeAutoBezier(keys ids: Set<UUID>) {
        var updated = keyframes
        if isSpatial {
            for i in updated.indices where ids.contains(updated[i].id) {
                guard let before = keyframes[max(i - 1, 0)].value.vec3,
                      let after = keyframes[min(i + 1, updated.count - 1)].value.vec3 else { continue }
                let tangent = (after - before) / 6
                updated[i].spatialIn = i > 0 ? -tangent : nil
                updated[i].spatialOut = i + 1 < updated.count ? tangent : nil
            }
            keyframes = updated
        }
        for i in updated.indices where ids.contains(updated[i].id) {
            let before = i > 0 ? segmentSlope(at: i - 1) : nil
            let after = i + 1 < updated.count ? segmentSlope(at: i) : nil
            let slopes: [Double]
            if let before, let after {
                slopes = zip(before, after).map { x, y in
                    x * y > 0 ? 2 / (1 / x + 1 / y) : 0
                }
            } else {
                slopes = before ?? after ?? [0]
            }
            let eases = slopes.map { TemporalEase(influence: 1.0 / 3, speed: $0) }
            updated[i].interpolationIn = .bezier
            updated[i].interpolationOut = .bezier
            updated[i].easeIn = eases
            updated[i].easeOut = eases
            updated[i].isAutoBezier = true
        }
        keyframes = updated
    }

    /// Joins temporal slopes and aligns spatial handles with the outgoing direction,
    /// keeping the incoming handle's influence and length.
    public mutating func makeContinuousBezier(keys ids: Set<UUID>) {
        var updated = keyframes
        for i in updated.indices where ids.contains(updated[i].id) {
            let outgoing = updated[i].interpolationOut == .bezier
                ? updated[i].easeOut : (i + 1 < updated.count ? segmentSlope(at: i).map { TemporalEase(speed: $0) } : [.easy])
            let incoming = updated[i].easeIn
            updated[i].interpolationIn = .bezier
            updated[i].interpolationOut = .bezier
            updated[i].easeOut = outgoing
            updated[i].easeIn = outgoing.enumerated().map { index, ease in
                TemporalEase(influence: incoming.isEmpty ? ease.influence : incoming[min(index, incoming.count - 1)].influence,
                             speed: ease.speed)
            }
            if isSpatial, let direction = updated[i].spatialOut, let handle = updated[i].spatialIn {
                let length = simd_length(direction)
                if length > 0 { updated[i].spatialIn = direction * (-simd_length(handle) / length) }
            }
        }
        keyframes = updated
    }

    /// Redistributes interior roving keys by arc length between fixed keys and sets each participating
    /// segment to constant speed. Endpoints stay fixed. Degenerate groups keep their original times.
    public mutating func resolveRovingKeyframes() {
        guard isSpatial, keyframes.count > 2 else { return }
        var updated = keyframes
        var left = 0
        while left + 1 < keyframes.count {
            var right = left + 1
            while right + 1 < keyframes.count && keyframes[right].isRoving { right += 1 }
            defer { left = right }
            guard right > left + 1 else { continue }
            let lengths = (left..<right).map { segmentDistance(at: $0) }
            let total = lengths.reduce(0, +)
            let duration = keyframes[right].time - keyframes[left].time
            guard total > 0, duration.ticks >= right - left else { continue }
            var cumulative = 0.0
            for i in (left + 1)..<right {
                cumulative += lengths[i - left - 1]
                let target = keyframes[left].time + duration.scaled(by: cumulative / total)
                let earliest = updated[i - 1].time + MediaTime(ticks: 1)
                let latest = keyframes[right].time - MediaTime(ticks: Int64(right - i))
                updated[i].time = min(latest, max(earliest, target))
            }
            for i in left..<right {
                updated[i].interpolationOut = .linear
                updated[i + 1].interpolationIn = .linear
            }
        }
        keyframes = updated
    }

    private func segmentDistance(at i: Int) -> Double {
        if let path = motionPaths?[i] { return path.length }
        guard let a = keyframes[i].value.vec3, let b = keyframes[i + 1].value.vec3 else { return 0 }
        return simd_length(b - a)
    }

    private func segmentSlope(at i: Int) -> [Double] {
        let first = keyframes[i], last = keyframes[i + 1]
        let seconds = KeyframeMath.tickDistance(first.time, last.time) / Double(MediaTime.ticksPerSecond)
        if isSpatial { return [segmentDistance(at: i) / seconds] }
        if kind != .color, let a = first.value.components, let b = last.value.components {
            return zip(a, b).map { ($1 - $0) / seconds }
        }
        return [1 / seconds]
    }
}
