import Foundation
import PhasmaCore
import simd

/// A uniform round stroke is the Minkowski sum of the polyline and a disk (the round stroke
/// shape in SVG 2, §13.5). Keep long runs as two boundaries rather than sweeping every
/// overlapping segment strip. At a cusp or a tight turn, split the run into round-capped
/// pieces. Their nonzero fill is still the same union.
enum EnergyStrokeOutline {
    static func make(_ samples: [Vec2], radius: Double, scale: Double, closed: Bool) -> [PathContour] {
        var points: [Vec2] = []
        points.reserveCapacity(samples.count)
        for p in samples {
            if let last = points.last, simd_length_squared(p - last) <= 1e-18 { continue }
            points.append(p)
        }
        guard points.count > 1 else { return [] }
        let count = points.count - 1
        let arcStep = 2 * acos(max(-1, 1 - 0.16 / (radius * scale)))
        var normals: [Vec2] = [], lengths: [Double] = []
        normals.reserveCapacity(count)
        lengths.reserveCapacity(count)
        for i in 0..<count {
            let delta = points[i + 1] - points[i]
            let length = simd_length(delta)
            normals.append(Vec2(-delta.y, delta.x) / length)
            lengths.append(length)
        }

        func appendArc(_ points: inout [PathVertex], at p: Vec2, from: Vec2, angle: Double) {
            let count = max(abs(angle) >= .pi ? 2 : 1, Int(ceil(abs(angle) / arcStep)))
            guard count > 1 else { return }
            let first = atan2(from.y, from.x)
            for i in 1..<count {
                let a = first + angle * Double(i) / Double(count)
                points.append(PathVertex(p + Vec2(cos(a), sin(a)) * radius))
            }
        }

        func turn(_ before: Int, _ after: Int) -> (cross: Double, dot: Double, split: Bool) {
            let a = normals[before], b = normals[after]
            let cross = a.x * b.y - a.y * b.x
            let dot = simd_dot(a, b)
            // Each inner miter must fit inside its strip. Limit it to half the length
            // so the two miters on the same segment cannot overlap one another.
            let available = 0.499 * min(lengths[before], lengths[after])
            let split = dot < -0.999_999 || radius * abs(cross) > available * (1 + dot)
            return (cross, dot, split)
        }

        var left: [PathVertex] = [], right: [PathVertex] = []
        left.reserveCapacity(count + 2)
        right.reserveCapacity(count + 2)
        func start(at p: Vec2, normal: Vec2) {
            left.append(PathVertex(p + normal * radius))
            right.append(PathVertex(p - normal * radius))
        }

        func corner(at p: Vec2, before: Int, after: Int, cross: Double, dot: Double) {
            let a = normals[before], b = normals[after]
            let miter = (a + b) * (radius / (1 + dot))
            let arcNeeded = radius * scale * (1 - sqrt(max(0, (1 + dot) * 0.5))) > 0.16
            if cross >= 0 {
                left.append(PathVertex(p + miter))
                right.append(PathVertex(p - a * radius))
                if arcNeeded { appendArc(&right, at: p, from: -a, angle: atan2(cross, dot)) }
                if a != b { right.append(PathVertex(p - b * radius)) }
            } else {
                right.append(PathVertex(p - miter))
                left.append(PathVertex(p + a * radius))
                if arcNeeded { appendArc(&left, at: p, from: a, angle: atan2(cross, dot)) }
                left.append(PathVertex(p + b * radius))
            }
        }

        func end(at p: Vec2, normal: Vec2, start p0: Vec2, normal n0: Vec2) -> PathContour {
            left.append(PathVertex(p + normal * radius))
            right.append(PathVertex(p - normal * radius))
            appendArc(&right, at: p, from: -normal, angle: .pi)
            right.append(contentsOf: left.reversed())
            appendArc(&right, at: p0, from: n0, angle: .pi)
            return PathContour(vertices: right)
        }

        // Open the ring at an unsafe join, if there is one, so every split gets identical caps.
        let cut = closed ? (0..<count).first { i in turn(i == 0 ? count - 1 : i - 1, i).split } : nil
        if closed, cut == nil {
            for i in 0..<count {
                let before = i == 0 ? count - 1 : i - 1
                let (cross, dot, _) = turn(before, i)
                corner(at: points[i], before: before, after: i, cross: cross, dot: dot)
            }
            return [PathContour(vertices: right), PathContour(vertices: left.reversed())]
        }

        var pieces: [PathContour] = []
        var begin = cut ?? 0
        start(at: points[begin], normal: normals[begin])
        var before = begin
        for i in 1..<count {
            let after = (i + (cut ?? 0)) % count
            let (cross, dot, split) = turn(before, after)
            if split {
                pieces.append(end(at: points[after], normal: normals[before], start: points[begin], normal: normals[begin]))
                left.removeAll(keepingCapacity: true)
                right = []
                begin = after
                start(at: points[begin], normal: normals[begin])
            } else {
                corner(at: points[after], before: before, after: after, cross: cross, dot: dot)
            }
            before = after
        }
        pieces.append(end(at: points[cut ?? count], normal: normals[before], start: points[begin], normal: normals[begin]))
        return pieces
    }
}
