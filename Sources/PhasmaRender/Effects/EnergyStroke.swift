import Foundation
import PhasmaCore
import simd

/// Smooth value noise on arclength and layer time. The closed path's spatial lattice wraps, and
/// each octave repeats at the same seam. The fade is the C2 interpolant from Perlin, "Improving
/// Noise" (SIGGRAPH 2002); here it interpolates seeded values rather than gradient projections.
struct EnergyNoise: Sendable {
    enum Kind: Int, Sendable { case smooth, fractal, ridge }

    let amount, wavelength, phase: Double
    let seed: UInt64
    let kind: Kind

    private var octaves: Int { kind == .smooth ? 1 : kind == .fractal ? 4 : 3 }

    func sampleStep(scale: Double) -> Double {
        guard amount > 0 else { return .infinity }
        let shortest = wavelength / Double(1 << (octaves - 1))
        return max(0.35 / scale, shortest * min(0.25, sqrt(0.16 / (amount * scale))))
    }

    static func flicker(_ phase: Double, seed: UInt64) -> Double {
        let cell = floor(phase)
        let a = hash(Int64(cell), seed: seed ^ 0x335b_51ed)
        let b = hash(Int64(cell) + 1, seed: seed ^ 0x335b_51ed)
        return a + (b - a) * fade(phase - cell)
    }

    private static func hash(_ cell: Int64, seed: UInt64) -> Double {
        // SplitMix64 finalizer (Steele, Lea and Flood, OOPSLA 2014).
        var n = UInt64(bitPattern: cell) &* 0xd1b5_4a32_d192_ed03 ^ seed
        n = (n ^ (n >> 30)) &* 0xbf58_476d_1ce4_e5b9
        n = (n ^ (n >> 27)) &* 0x94d0_49bb_1331_11eb
        return Double((n ^ (n >> 31)) >> 40) / 0x1p23 - 1
    }

    private static func fade(_ t: Double) -> Double { t * t * t * (t * (t * 6 - 15) + 10) }
}

/// Measures the original flattened paths once. Width and distortion are sampled on different
/// clocks: taper is relative to the exposed span; distortion is fixed to the original arclength.
struct EnergyStroke: Sendable {
    struct Geometry: Sendable {
        var path: BezierPath
        var bounds: Rect
    }

    private struct Point: Sendable {
        var xy: Vec2
        var distance: Double
    }

    private struct Contour: Sendable {
        let index: Int
        let closed: Bool
        let points: [Point]
        let length: Double
    }

    struct Style: Sendable {
        let radius: Double
        let trim: SIMD4<Double> // start, end, start taper, end taper
        let sequential: Bool
    }

    private let contours: [Contour]
    private let scale: Double
    private let style: Style
    private var radius: Double { style.radius }
    private var startTaper: Double { style.trim.z }
    private var endTaper: Double { style.trim.w }

    init(path: BezierPath, scale: Double, style: Style) {
        self.scale = scale
        self.style = style
        contours = path.contours.enumerated().compactMap { index, contour in
            Self.measure(contour, index: index, tolerance: 0.18 / max(1, scale))
        }
    }

    func geometry() -> [Geometry] {
        let sequential = style.sequential
        let start = style.trim.x, end = style.trim.y
        let total = sequential ? contours.reduce(0) { $0 + $1.length } : 0
        struct Section: Sendable {
            var contour: Contour
            var lower, upper: Double
        }
        var station = 0.0
        var sections: [Section] = []
        sections.reserveCapacity(contours.count)
        for contour in contours {
            let lo = max(0, sequential ? start * total - station : start * contour.length)
            let hi = min(contour.length, sequential ? end * total - station : end * contour.length)
            station += contour.length
            if hi > lo { sections.append(Section(contour: contour, lower: lo, upper: hi)) }
        }
        @Sendable func draw(_ section: Section) -> Geometry? {
            let contour = section.contour, lo = section.lower, hi = section.upper
            let ring = contour.closed && lo == 0 && hi >= contour.length - contour.length.ulp * 8
            return outline(visible(contour.points, from: lo, to: ring ? contour.length : hi, taper: !ring),
                           from: lo, to: hi, closed: ring)
        }
        return sections.compactMap(draw)
    }

    private static func measure(_ contour: PathContour, index: Int, tolerance: Double) -> Contour? {
        guard contour.segmentCount > 0, let first = contour.vertices.first?.point, finite(first) else { return nil }
        var points = [Point(xy: first, distance: 0)]
        var distance = 0.0
        var previous = first
        func append(_ point: Vec2) {
            let length = simd_length(point - previous)
            guard length > 0, length.isFinite else { return }
            distance += length
            points.append(Point(xy: point, distance: distance))
            previous = point
        }
        // Convex hull bound, including collinear control handles beyond the chord. De Casteljau
        // subdivision at one half follows Farin, Curves and Surfaces for CAGD (5th ed., 2002).
        func flatten(_ a: Vec2, _ b: Vec2, _ c: Vec2, _ d: Vec2, depth: Int) {
            let chord = d - a
            let square = simd_length_squared(chord)
            func error(_ p: Vec2) -> Double {
                let delta = p - a
                let t = square > 0 ? (simd_dot(delta, chord) / square).clamped(to: 0...1) : 0
                return simd_length_squared(delta - chord * t)
            }
            if depth >= 16 || max(error(b), error(c)) <= tolerance * tolerance {
                append(d)
                return
            }
            let ab = (a + b) * 0.5, bc = (b + c) * 0.5, cd = (c + d) * 0.5
            let ac = (ab + bc) * 0.5, bd = (bc + cd) * 0.5, mid = (ac + bd) * 0.5
            flatten(a, ab, ac, mid, depth: depth + 1)
            flatten(mid, bd, cd, d, depth: depth + 1)
        }
        for i in 0..<contour.segmentCount {
            let (a, b, c, d) = contour.segment(i)
            guard finite(a), finite(b), finite(c), finite(d) else { return nil }
            if a == b && c == d {
                append(d)
            } else {
                flatten(a, b, c, d, depth: 0)
            }
        }
        guard points.count > 1, distance.isFinite else { return nil }
        return Contour(index: index, closed: contour.isClosed, points: points, length: distance)
    }

    private static func finite(_ p: Vec2) -> Bool { p.x.isFinite && p.y.isFinite }

    private struct Control {
        let point: Point
        let normal: Vec2
    }

    struct Segment {
        var a, b: SIMD4<Float> // pixel-space position and layer-space unit normal
        var lengths: SIMD4<Float> // endpoint arclengths and contour length
        var contour: SIMD4<Float> // sequential fraction, share, index, closed
    }

    /// This geometry depends on the path, scale and sampling step only. The vertex shader
    /// can trim and deform it at any layer time without resampling the original contour.
    func segments(step: Double, origin: Vec2) -> [Segment] {
        let total = contours.reduce(0) { $0 + $1.length }
        var station = 0.0
        var segments: [Segment] = []
        for contour in contours {
            let meta = SIMD4(Float(station / total), Float(contour.length / total),
                             Float(contour.index), contour.closed ? 1 : 0)
            station += contour.length
            let controls = sampled(contour, step: step)
            func packed(_ control: Control) -> SIMD4<Float> {
                let p = control.point.xy * scale - origin
                return SIMD4(Float(p.x), Float(p.y), Float(control.normal.x), Float(control.normal.y))
            }
            for i in 1..<controls.count {
                let a = controls[i - 1], b = controls[i]
                segments.append(Segment(a: packed(a), b: packed(b),
                                        lengths: SIMD4(Float(a.point.distance), Float(b.point.distance),
                                                       Float(contour.length), 0), contour: meta))
            }
        }
        return segments
    }

    private func sampled(_ contour: Contour, step: Double) -> [Control] {
        let originals = contour.points
        let last = originals.count - 1
        var normals: [Vec2] = []
        normals.reserveCapacity(last)
        for i in 0..<last {
            normals.append(Self.normal((originals[i + 1].xy - originals[i].xy) /
                                       (originals[i + 1].distance - originals[i].distance)))
        }
        func normal(at index: Int) -> Vec2 {
            if !contour.closed {
                if index == 0 { return normals[0] }
                if index == last { return normals[last - 1] }
            }
            let before = normals[index == 0 || index == last ? last - 1 : index - 1]
            let after = normals[index == last ? 0 : index]
            return Self.unit(before + after, fallback: before)
        }
        var aNormal = normal(at: 0)
        var result = [Control(point: originals[0], normal: aNormal)]
        for i in 0..<last {
            let a = originals[i], b = originals[i + 1], bNormal = normal(at: i + 1)
            let span = b.distance - a.distance
            // Stations precede trim. Moving a boundary only cuts the last visible chord.
            let count = Int(ceil(span / step).clamped(to: 1...32768))
            for j in 1..<count {
                let t = Double(j) / Double(count)
                let n = Self.unit(aNormal + (bNormal - aNormal) * t, fallback: normals[i])
                let p = Point(xy: a.xy + (b.xy - a.xy) * t, distance: a.distance + span * t)
                result.append(Control(point: p, normal: n))
            }
            result.append(Control(point: b, normal: bNormal))
            aNormal = bNormal
        }
        return result
    }

    private func visible(_ points: [Point], from lo: Double, to hi: Double, taper: Bool) -> [Point] {
        if lo == 0, hi == points.last?.distance, !taper || (startTaper == 0 && endTaper == 0) { return points }
        let length = hi - lo
        var stations: [Double] = [lo, hi]
        if taper {
            // |smoothstep''| <= 6. Linear-width interpolation error is <= 6r/(8n²).
            let count = max(2, Int(ceil(sqrt(radius * scale / 0.18))))
            if startTaper > 0 {
                for i in 1...count { stations.append(lo + length * startTaper * Double(i) / Double(count)) }
            }
            if endTaper > 0 {
                for i in 1...count { stations.append(hi - length * endTaper * Double(i) / Double(count)) }
            }
        }
        stations.sort()
        var result: [Point] = []
        var cursor = 0
        for i in 1..<points.count {
            let a = points[i - 1], b = points[i]
            while cursor < stations.count, stations[cursor] <= b.distance {
                let s = stations[cursor]
                cursor += 1
                guard s > (result.last?.distance ?? -.infinity) else { continue }
                let t = (s - a.distance) / (b.distance - a.distance)
                result.append(Point(xy: t == 1 ? b.xy : a.xy + (b.xy - a.xy) * t, distance: s))
            }
            if b.distance > lo && b.distance < hi && result.last?.distance != b.distance {
                result.append(b)
            }
            if cursor == stations.count { break }
        }
        return result
    }

    private func outline(_ points: [Point], from lo: Double, to hi: Double, closed: Bool) -> Geometry? {
        guard points.count > 1 else { return nil }
        if closed || (startTaper == 0 && endTaper == 0) {
            let contours = EnergyStrokeOutline.make(points.map(\.xy), radius: radius, scale: scale, closed: closed)
            return Self.geometry(contours)
        }

        let length = hi - lo
        func width(at distance: Double) -> Double {
            func taper(_ fraction: Double, over span: Double) -> Double {
                guard span > 0 else { return 1 }
                let t = (fraction / span).clamped(to: 0...1)
                return t * t * (3 - 2 * t)
            }
            let x = (distance - lo) / length
            return radius * taper(x, over: startTaper) * taper(1 - x, over: endTaper)
        }
        var polygons: [PathContour] = []
        func polygon(_ vertices: [PathVertex]) { polygons.append(PathContour(vertices: vertices)) }
        // SVG 2 stroke shape: fill the union of the segment strips, outer circular joins and
        // outer semicircular caps. Same winding throughout makes tight cusps and self crossings
        // a true union. Sample each circular sector by its sagitta, in output pixels.
        func sector(_ center: Vec2, _ r: Double, from a: Vec2, to b: Vec2, angle: Double) {
            guard r > 0, angle > 1e-7 else { return }
            let step = 2 * acos(max(-1, 1 - 0.16 / (scale * r)))
            let count = max(2, Int(ceil(angle / step)))
            let origin = atan2(a.y, a.x)
            var vertices = [PathVertex(center), PathVertex(center + a * r)]
            for i in 1..<count {
                let t = origin + angle * Double(i) / Double(count)
                vertices.append(PathVertex(center + Vec2(cos(t), sin(t)) * r))
            }
            vertices.append(PathVertex(center + b * r))
            polygon(vertices)
        }
        func join(_ point: Vec2, _ r: Double, _ a: Vec2, _ b: Vec2) {
            let cross = a.x * b.y - a.y * b.x
            let dot = simd_dot(a, b)
            guard r > 0, abs(cross) > 1e-7 || dot < 0 else { return }
            let from = cross >= 0 ? -a : b, to = cross >= 0 ? -b : a
            // For a shallow turn the chord already meets the round join's error bound.
            let sagitta = r * (1 - sqrt(max(0, (1 + dot) * 0.5)))
            if dot >= 0 && sagitta * scale <= 0.16 {
                polygon([PathVertex(point), PathVertex(point + from * r), PathVertex(point + to * r)])
            } else {
                sector(point, r, from: from, to: to, angle: atan2(abs(cross), dot))
            }
        }
        var firstNormal: Vec2?, previous: Vec2?
        var a = points[0], ra = width(at: a.distance)
        for b in points.dropFirst() {
            let delta = b.xy - a.xy
            let length = simd_length(delta)
            guard length > 1e-9 else { continue }
            let n = Self.normal(delta / length), rb = width(at: b.distance)
            if firstNormal == nil { firstNormal = n }
            if let previous { join(a.xy, ra, previous, n) }
            if ra > 0 || rb > 0 {
                polygon([PathVertex(a.xy - n * ra), PathVertex(b.xy - n * rb),
                         PathVertex(b.xy + n * rb), PathVertex(a.xy + n * ra)])
            }
            previous = n
            a = b
            ra = rb
        }
        guard let firstNormal, let previous else { return nil }
        sector(points[0].xy, width(at: lo), from: firstNormal, to: -firstNormal, angle: .pi)
        sector(a.xy, ra, from: -previous, to: previous, angle: .pi)
        return Self.geometry(polygons)
    }

    private static func geometry(_ contours: [PathContour]) -> Geometry? {
        guard !contours.isEmpty else { return nil }
        var lo = Vec2(repeating: .infinity), hi = -lo
        for contour in contours {
            for vertex in contour.vertices {
                lo = simd_min(lo, vertex.point)
                hi = simd_max(hi, vertex.point)
            }
        }
        return Geometry(path: BezierPath(contours: contours),
                        bounds: Rect(x: lo.x, y: lo.y, width: hi.x - lo.x, height: hi.y - lo.y))
    }

    private static func normal(_ tangent: Vec2) -> Vec2 { Vec2(-tangent.y, tangent.x) }
    private static func unit(_ p: Vec2, fallback: Vec2) -> Vec2 {
        let length = simd_length(p)
        return length > 1e-9 ? p / length : fallback
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double { min(max(self, range.lowerBound), range.upperBound) }
}
