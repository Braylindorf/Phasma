import Foundation
import simd

/// Compact sampling data shared by document snapshots. Keeping the timeline separate from the keys
/// lets a scrub binary-search ticks without examining UUIDs, handles or heavyweight property values.
final class NumericAnimation: Sendable {
    private let times: [Int64]
    private let indexScale: Double
    private let scalars: [Double]
    private let vectors: [Vec3]
    private let kind: ValueKind
    private let scalarCurves: [CurveAxis?]?
    private let curves: [Curve?]?
    let paths: [SpatialSegment?]?

    init?(keys: [Keyframe], spatial: Bool, reusing previous: NumericAnimation?) {
        guard keys.count > 1, let kind = keys.first?.value.kind,
              kind == .number || kind == .vec2 || kind == .vec3 else { return nil }
        self.kind = kind
        let times = keys.map(\.time.ticks)
        self.times = times
        let firstTick = times[0], lastTick = times[times.count - 1]
        let scale = Double(times.count - 1) / Double(lastTick - firstTick)
        // Near-uniform timelines are common in tracked or imported animation. Arrays with widely
        // varying intervals use binary search directly.
        indexScale = times.enumerated().allSatisfy { index, tick in
            abs(Double(tick - firstTick) * scale - Double(index)) <= 2
        } ? scale : 0
        if kind == .number {
            scalars = keys.map { $0.value.number ?? 0 }
            vectors = []
        } else {
            scalars = []
            vectors = keys.map { $0.value.vec3 ?? .zero }
        }
        if spatial && kind != .number && keys.contains(where: { $0.spatialIn != nil || $0.spatialOut != nil }) {
            let existing = previous?.paths ?? []
            paths = (1..<keys.count).map { right in
                let left = right - 1
                let old = existing.indices.contains(left) ? existing[left] : nil
                return SpatialSegment.between(keys[left], keys[right], reusing: old)
            }
        } else { paths = nil }
        let hasCurves = keys.contains { $0.interpolationOut != .linear || $0.interpolationIn == .bezier }
        let scalars = self.scalars, vectors = self.vectors, paths = self.paths
        func axis(_ dimension: Int, _ delta: Double, _ a: Keyframe, _ b: Keyframe) -> CurveAxis {
            let span = Double(b.time.ticks - a.time.ticks) / Double(MediaTime.ticksPerSecond)
            return CurveAxis(delta: delta, span: span, incoming: b.interpolationIn == .bezier ? b.easeIn : [],
                             outgoing: a.interpolationOut == .bezier ? a.easeOut : [], dimension: dimension)
        }
        if hasCurves && kind == .number {
            scalarCurves = (1..<keys.count).map { right in
                let a = keys[right - 1], b = keys[right]
                if a.interpolationOut == .hold { return .hold }
                if a.interpolationOut != .bezier && b.interpolationIn != .bezier { return nil }
                return axis(0, scalars[right] - scalars[right - 1], a, b)
            }
            curves = nil
        } else if hasCurves {
            scalarCurves = nil
            curves = (1..<keys.count).map { right in
                let left = right - 1, a = keys[left], b = keys[right]
                if a.interpolationOut == .hold { return .hold }
                if a.interpolationOut != .bezier && b.interpolationIn != .bezier { return nil }
                let delta = vectors[right] - vectors[left]
                if spatial { return .distance(axis(0, paths?[left]?.length ?? simd_length(delta), a, b)) }
                let x = axis(0, delta.x, a, b), y = axis(1, delta.y, a, b)
                if kind == .vec2 { return .vec2(x, y) }
                return .vec3(x, y, axis(2, delta.z, a, b))
            }
        } else {
            scalarCurves = nil
            curves = nil
        }
    }

    func value(at time: MediaTime) -> PropertyValue {
        let tick = time.ticks
        let segment = lowerIndex(at: tick)
        if kind == .number {
            let start = scalars[segment]
            if tick <= times[segment] || segment == times.count - 1 { return .number(start) }
            let u = Double(tick - times[segment]) / Double(times[segment + 1] - times[segment])
            let delta = scalarCurves?[segment]?.offset(u) ?? ((scalars[segment + 1] - start) * u)
            return .number(start + delta)
        }
        let sample = vector(at: tick, from: segment)
        return kind == .vec2 ? .vec2(Vec2(sample.x, sample.y)) : .vec3(sample)
    }

    @inline(__always)
    private func lowerIndex(at time: Int64) -> Int {
        times.withUnsafeBufferPointer { times in
            var left = 0, right = times.count - 1
            if time <= times[0] { return 0 }
            if time >= times[right] { return right }
            if indexScale > 0 {
                let guess = min(right - 1, Int(Double(time - times[0]) * indexScale))
                if time < times[guess] { right = guess }
                else if time < times[guess + 1] { return guess }
                else { left = guess + 1 }
            }
            while right - left > 1 {
                let middle = (left + right) / 2
                if times[middle] > time { right = middle } else { left = middle }
            }
            return left
        }
    }

    private func vector(at time: Int64, from left: Int) -> Vec3 {
        let start = vectors[left]
        if time <= times[left] || left == times.count - 1 { return start }
        let right = left + 1
        let delta = vectors[right] - start
        let u = Double(time - times[left]) / Double(times[right] - times[left])
        let path = paths?[left]
        switch curves?[left] {
        case .hold: return start
        case let .vec2(x, y): return start + Vec3(x.offset(u), y.offset(u), 0)
        case let .vec3(x, y, z): return start + Vec3(x.offset(u), y.offset(u), z.offset(u))
        case let .distance(curve):
            let length = path?.length ?? simd_length(delta)
            guard length > 0 else { return start }
            let distance = curve.offset(u)
            return path?.point(atDistance: distance) ?? (start + delta * (distance / length))
        case nil:
            if let path { return path.point(atProgress: u) }
            return start + delta * u
        }
    }

    private enum Curve: Sendable {
        case hold, vec2(CurveAxis, CurveAxis), vec3(CurveAxis, CurveAxis, CurveAxis), distance(CurveAxis)
    }

    private struct CurveAxis: Sendable {
        let x: KeyframeMath.UnitTimeCurve
        let a: Double
        let b: Double
        let c: Double

        static let hold = CurveAxis(delta: 0, span: 1, incoming: [], outgoing: [], dimension: 0)

        init(delta: Double, span: Double, incoming: [TemporalEase], outgoing: [TemporalEase], dimension: Int) {
            let average = delta / span
            let out = outgoing.isEmpty ? TemporalEase(speed: average) : outgoing[min(dimension, outgoing.count - 1)]
            let into = incoming.isEmpty ? TemporalEase(speed: average) : incoming[min(dimension, incoming.count - 1)]
            x = KeyframeMath.UnitTimeCurve(out.influence, 1 - into.influence)
            let y1 = out.speed * out.influence * span
            let y2 = delta - into.speed * into.influence * span
            c = 3 * y1
            b = 3 * y2 - 2 * c
            a = delta - c - b
        }

        @inline(__always)
        func offset(_ u: Double) -> Double {
            if a == 0 && b == 0 && c == 0 { return 0 }
            let s = x.parameter(at: u)
            return ((a * s + b) * s + c) * s
        }
    }
}
