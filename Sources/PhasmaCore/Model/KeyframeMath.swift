// OWNER: Core workstream
import Foundation
import simd

enum KeyframeMath {
    static func value(of property: AnimatedProperty, at time: MediaTime) -> PropertyValue {
        if let samples = property.samples { return samples.value(at: time) }
        let keys = property.keyframes
        guard let first = keys.first else { return property.base }
        if time <= first.time { return first.value }
        guard let next = property.index(atOrAfter: time) else { return keys[keys.count - 1].value }
        let b = keys[next]
        if b.time == time { return b.value }
        let a = keys[next - 1]
        let kind = a.value.kind
        guard a.interpolationOut != .hold, kind.interpolates, kind == b.value.kind else { return a.value }

        let dt = tickDistance(a.time, b.time)
        let u = tickDistance(a.time, time) / dt
        let linear = a.interpolationOut != .bezier && b.interpolationIn != .bezier
        if linear && property.motionPaths == nil { return PropertyValue.interpolate(a.value, b.value, u) }
        let span = dt / Double(MediaTime.ticksPerSecond)
        switch (a.value, b.value) {
        case let (.number(x), .number(y)):
            return .number(eased(from: x, to: y, a: a, b: b, dimension: 0, span: span, u: u).value)
        case let (.vec2(x), .vec2(y)):
            return .vec2(Vec2(
                eased(from: x.x, to: y.x, a: a, b: b, dimension: 0, span: span, u: u).value,
                eased(from: x.y, to: y.y, a: a, b: b, dimension: 1, span: span, u: u).value))
        case let (.vec3(x), .vec3(y)):
            return .vec3(Vec3(
                eased(from: x.x, to: y.x, a: a, b: b, dimension: 0, span: span, u: u).value,
                eased(from: x.y, to: y.y, a: a, b: b, dimension: 1, span: span, u: u).value,
                eased(from: x.z, to: y.z, a: a, b: b, dimension: 2, span: span, u: u).value))
        default:
            let progress = eased(from: 0, to: 1, a: a, b: b, dimension: 0, span: span, u: u).value
            return PropertyValue.interpolate(a.value, b.value, progress)
        }
    }

    static func velocity(of property: AnimatedProperty, at time: MediaTime) -> [Double] {
        let keys = property.keyframes
        let dimensions = property.kind.dimensions
        guard keys.count > 1, time >= keys[0].time, let index = property.index(atOrAfter: time) else {
            return [Double](repeating: 0, count: dimensions)
        }
        let next = keys[index].time == time ? index + 1 : index
        guard next < keys.count else { return [Double](repeating: 0, count: dimensions) }
        let a = keys[next - 1], b = keys[next]
        guard a.interpolationOut != .hold, a.value.kind == b.value.kind else {
            return [Double](repeating: 0, count: dimensions)
        }
        let span = tickDistance(a.time, b.time) / Double(MediaTime.ticksPerSecond)
        let u = tickDistance(a.time, time) / Double(MediaTime.ticksPerSecond) / span
        if property.isSpatial, (property.kind == .vec2 || property.kind == .vec3),
           let start = a.value.vec3, let end = b.value.vec3 {
            let path = property.motionPaths?[next - 1]
            let length = path?.length ?? simd_length(end - start)
            guard length > 0 else { return [Double](repeating: 0, count: dimensions) }
            let sample = eased(from: 0, to: length, a: a, b: b, dimension: 0, span: span, u: u)
            let vector = (path?.tangent(atDistance: sample.value) ?? ((end - start) / length)) * sample.slope
            return dimensions == 2 ? [vector.x, vector.y] : [vector.x, vector.y, vector.z]
        }
        guard let from = a.value.components, let to = b.value.components else {
            return [Double](repeating: 0, count: dimensions)
        }
        if property.kind == .color {
            let slope = eased(from: 0, to: 1, a: a, b: b, dimension: 0, span: span, u: u).slope
            return zip(from, to).map { ($1 - $0) * slope }
        }
        return from.indices.map { eased(from: from[$0], to: to[$0], a: a, b: b, dimension: $0, span: span, u: u).slope }
    }

    static func tickDistance(_ start: MediaTime, _ end: MediaTime) -> Double {
        let (distance, overflow) = end.ticks.subtractingReportingOverflow(start.ticks)
        return overflow ? Double(end.ticks) - Double(start.ticks) : Double(distance)
    }

    /// The documented cubic and its derivative dy/dx in property units per second.
    static func eased(from v0: Double, to v1: Double, a: Keyframe, b: Keyframe, dimension: Int, span: Double,
                      u: Double) -> (value: Double, slope: Double) {
        let delta = v1 - v0
        let average = delta / span
        let out = a.interpolationOut == .bezier ? a.easeOut.last.map { _ in a.easeOut[min(dimension, a.easeOut.count - 1)] } : nil
        let into = b.interpolationIn == .bezier ? b.easeIn.last.map { _ in b.easeIn[min(dimension, b.easeIn.count - 1)] } : nil
        if out == nil && into == nil { return (v0 + delta * u, average) }
        let x1 = min(max(out?.influence ?? 1.0 / 6, 0), 1)
        let xi = min(max(into?.influence ?? 1.0 / 6, 0), 1)
        let y1 = (out?.speed ?? average) * x1 * span
        let y2 = delta - (into?.speed ?? average) * xi * span
        let x2 = 1 - xi
        let s = solve(x1, x2, u), m = 1 - s
        let value = v0 + s * (3 * m * (m * y1 + s * y2) + s * s * delta)
        let dy = m * m * y1 + 2 * m * s * (y2 - y1) + s * s * (delta - y2)
        let dx = m * m * x1 + 2 * m * s * (x2 - x1) + s * s * xi
        if dx > 0 { return (value, dy / dx / span) }
        // Degenerate endpoint handles use the first nonzero order of the cubic.
        if s == 0 { return (value, (x2 > 0 ? y2 / x2 : delta) / span) }
        if s == 1 { return (value, (x1 < 1 ? (delta - y1) / (1 - x1) : delta) / span) }
        return (value, dy == 0 ? average : (dy > 0 ? .infinity : -.infinity))
    }

    /// Inverts a monotone cubic time coordinate with Newton steps inside a bisection bracket.
    static func solve(_ x1: Double, _ x2: Double, _ x: Double) -> Double {
        UnitTimeCurve(x1, x2).parameter(at: x)
    }

    struct UnitTimeCurve: Sendable {
        let a: Double
        let b: Double
        let c: Double

        init(_ x1: Double, _ x2: Double) {
            c = 3 * x1
            b = 3 * x2 - 2 * c
            a = 1 - c - b
        }

        @inline(__always)
        func parameter(at x: Double) -> Double {
            if x <= 0 { return 0 }
            if x >= 1 { return 1 }
            if abs(a) + abs(b) < 1e-14 { return x }
            let derivativeA = 3 * a, derivativeB = 2 * b
            var s = x
            // The common case converges in a few Newton steps with the full unit interval as
            // safeguard. Interior flat handles and roots near the endpoints use the tighter bracket.
            for _ in 0..<6 {
                let error = ((a * s + b) * s + c) * s - x
                if error == 0 { return s }
                let correction = error / ((derivativeA * s + derivativeB) * s + c)
                if abs(correction) < 1e-13 { return s }
                let next = s - correction
                guard next > 0 && next < 1 else { break }
                s = next
            }
            var low = 0.0, high = 1.0
            for _ in 0..<50 {
                let error = ((a * s + b) * s + c) * s - x
                if error == 0 { return s }
                if error < 0 { low = s } else { high = s }
                let slope = (derivativeA * s + derivativeB) * s + c
                let correction = error / slope
                if abs(correction) < 1e-13 { return s }
                let next = s - correction
                s = next > low && next < high ? next : (low + high) * 0.5
            }
            return s
        }
    }
}
