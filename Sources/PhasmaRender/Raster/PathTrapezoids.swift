import Foundation
import PhasmaCore
import simd

/// Sweep a flattened path in Y, breaking at vertices and segment intersections. Resolve winding
/// within each strip before measuring area: every emitted trapezoid is inside the fill, and their
/// interiors are disjoint even for self-intersections and coincident contours.
enum PathTrapezoids {
    struct Span {
        var sides: SIMD4<Float> // left(top, bottom), right(top, bottom)
        var height: SIMD2<Float> // top, bottom
    }

    private struct Edge {
        let top: Vec2
        let bottom: Vec2
        let slope: Double
        let winding: Int

        init?(_ a: Vec2, _ b: Vec2) {
            guard a.y != b.y, a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite else { return nil }
            winding = a.y < b.y ? 1 : -1
            top = winding > 0 ? a : b
            bottom = winding > 0 ? b : a
            slope = (bottom.x - top.x) / (bottom.y - top.y)
        }

        func x(_ y: Double) -> Double { top.x + slope * (y - top.y) }
    }

    private struct ActiveEdge {
        let edge: Edge
        var xAtEnds = SIMD2<Double>.zero
        var sortX = 0.0

        mutating func project(top: Double, bottom: Double) {
            xAtEnds = SIMD2(repeating: edge.top.x) + edge.slope * (SIMD2(top, bottom) - edge.top.y)
            sortX = xAtEnds.x
        }
    }

    static func make(_ path: BezierPath, rule: FillRule, grid: RasterGrid, expansion: Double = 0,
                     quantizeForCoverage: Bool = false, timings: RasterTimings? = nil) -> [Span] {
        let start = timings == nil ? 0 : RasterTimings.now()
        let edges = flatten(path, grid: grid, quantizeForCoverage: quantizeForCoverage)
        timings?.add(\.flatten, since: start)
        let sweep = timings == nil ? 0 : RasterTimings.now()
        defer { timings?.add(\.sweep, since: sweep) }
        let minY = -abs(expansion) - 1, maxY = Double(grid.size.height) - minY
        // Only sort starts. An end can split the strip only while its edge is active,
        // so find those ends in the short active list as the sweep advances.
        var starts: [Start] = []
        starts.reserveCapacity(edges.count)
        for (index, edge) in edges.enumerated() {
            let top = max(minY, edge.top.y), bottom = min(maxY, edge.bottom.y)
            if top < bottom { starts.append(Start(y: top, edge: index)) }
        }
        starts.sort { $0.y < $1.y }
        guard var top = starts.first?.y else { return [] }
        var active: [ActiveEdge] = []
        var result: [Span] = []
        result.reserveCapacity(edges.count)
        var breaks: [Double] = []
        var bottomOrder: [Int] = []
        var cursor = 0
        while top < maxY {
            var bottom = maxY
            let surviving = active.withUnsafeMutableBufferPointer { items in
                var next = 0
                for i in items.indices {
                    let end = items[i].edge.bottom.y
                    guard end > top else { continue }
                    bottom = min(bottom, end)
                    if i != next { items[next] = items[i] }
                    next += 1
                }
                return next
            }
            active.removeLast(active.count - surviving)
            while cursor < starts.count, starts[cursor].y == top {
                let edge = edges[starts[cursor].edge]
                active.append(ActiveEdge(edge: edge))
                bottom = min(bottom, edge.bottom.y)
                cursor += 1
            }
            if cursor < starts.count { bottom = min(bottom, starts[cursor].y) }
            defer { top = bottom }
            guard active.count >= 2 else { continue }

            active.withUnsafeMutableBufferPointer { items in
                // Share the exact endpoint evaluations between ordering, crossing detection and
                // emission. Keep every original strip boundary and its half-float addition order.
                for i in items.indices { items[i].project(top: top, bottom: bottom) }
                order(items)
                let firstSpan = result.count
                if emit(items, rule: rule, top: top, bottom: bottom, checkCrossings: true, into: &result) { return }
                result.removeLast(result.count - firstSpan)
                breaks.removeAll(keepingCapacity: true)
                breaks.append(top)
                breaks.append(bottom)
                appendCrossings(items, top: top, bottom: bottom, order: &bottomOrder, into: &breaks)
                breaks.sort()
                for i in 1..<breaks.count {
                    let y0 = breaks[i - 1], y1 = breaks[i]
                    guard Float(y1) > Float(y0) else { continue }
                    let mid = (y0 + y1) / 2
                    for j in items.indices {
                        items[j].project(top: y0, bottom: y1)
                        items[j].sortX = items[j].edge.x(mid)
                    }
                    order(items)
                    _ = emit(items, rule: rule, top: y0, bottom: y1, checkCrossings: false, into: &result)
                }
            }
        }
        return result
    }

    private static func appendCrossings(_ edges: UnsafeMutableBufferPointer<ActiveEdge>, top: Double, bottom: Double,
                                        order: inout [Int], into breaks: inout [Double]) {
        // The edges arrive ordered at the top. Each insertion-sort shift at the bottom
        // enumerates exactly one inverted pair, without testing every pair in a busy strip.
        order.removeAll(keepingCapacity: true)
        for i in edges.indices {
            let right = edges[i]
            guard !right.xAtEnds.y.isNaN else { continue }
            var slot = order.count
            order.append(i)
            while slot > 0 {
                let other = order[slot - 1]
                let left = edges[other]
                guard left.xAtEnds.y > right.xAtEnds.y else { break }
                let y = top + (right.xAtEnds.x - left.xAtEnds.x) / (left.edge.slope - right.edge.slope)
                if y > top && y < bottom { breaks.append(y) }
                order[slot] = other
                slot -= 1
            }
            order[slot] = i
        }
    }

    private struct Start {
        let y: Double
        let edge: Int
    }

    private static func order(_ edges: UnsafeMutableBufferPointer<ActiveEdge>) {
        for i in 1..<edges.count {
            let edge = edges[i], x = edge.sortX
            let left = edges[i - 1], lx = left.sortX
            guard x < lx || (x == lx && edge.edge.slope < left.edge.slope) else { continue }
            // For an insertion or crossing, shift the affected suffix in place.
            edges[i] = left
            var j = i - 1
            while j > 0 {
                let previous = edges[j - 1], px = previous.sortX
                guard x < px || (x == px && edge.edge.slope < previous.edge.slope) else { break }
                edges[j] = previous
                j -= 1
            }
            edges[j] = edge
        }
    }

    /// Returns false when the current order needs to be split at crossings.
    @inline(__always)
    private static func emit(_ edges: UnsafeMutableBufferPointer<ActiveEdge>, rule: FillRule, top: Double,
                             bottom: Double, checkCrossings: Bool, into result: inout [Span]) -> Bool {
        let height = SIMD2(Float(top), Float(bottom))
        guard height.y > height.x else { return true }
        let mid = (top + bottom) / 2
        let evenOdd = rule == .evenOdd
        var winding = 0
        var left = -1
        var previousBottomX = -Double.infinity
        for i in edges.indices {
            let edge = edges[i]
            if checkCrossings {
                if previousBottomX > edge.xAtEnds.y { return false }
                previousBottomX = edge.xAtEnds.y
            }
            winding += edge.edge.winding
            let inside = evenOdd ? winding & 1 != 0 : winding != 0
            if inside {
                if left < 0 { left = i }
            } else if left >= 0 {
                let start = edges[left]
                if edge.edge.x(mid) > start.edge.x(mid) {
                    result.append(Span(sides: SIMD4(lowHalf: SIMD2<Float>(start.xAtEnds), highHalf: SIMD2<Float>(edge.xAtEnds)),
                                       height: height))
                }
                left = -1
            }
        }
        return true
    }

    /// The resolved fill boundary. At strip joins, symmetric difference cancels internal edges.
    static func boundary(_ spans: [Span]) -> [SIMD4<Float>] {
        var result: [SIMD4<Float>] = []
        var horizontal: [Float: [Float]] = [:]
        for span in spans {
            let s = span.sides, h = span.height
            result.append(SIMD4(s.x, h.x, s.y, h.y))
            result.append(SIMD4(s.z, h.x, s.w, h.y))
            horizontal[h.x, default: []].append(contentsOf: [s.x, s.z])
            horizontal[h.y, default: []].append(contentsOf: [s.y, s.w])
        }
        for (y, endpoints) in horizontal {
            let xs = endpoints.sorted()
            for i in stride(from: 0, to: xs.count, by: 2) where xs[i] < xs[i + 1] {
                result.append(SIMD4(xs[i], y, xs[i + 1], y))
            }
        }
        return result
    }

    static func coverageVertex(_ vertex: PathVertex, in grid: RasterGrid) -> PathVertex {
        func quantize(_ point: Vec2) -> Vec2 {
            let precision = 65_536.0
            return (point * precision).rounded(.toNearestOrAwayFromZero) / precision
        }
        return PathVertex(quantize(grid.pointInRaster(vertex.point)),
                          inTangent: quantize(vertex.inTangent * grid.scale),
                          outTangent: quantize(vertex.outTangent * grid.scale))
    }

    private static func flatten(_ path: BezierPath, grid: RasterGrid, quantizeForCoverage: Bool) -> [Edge] {
        var edges: [Edge] = []
        func line(_ a: Vec2, _ b: Vec2) {
            if let edge = Edge(a, b) { edges.append(edge) }
        }
        func curve(_ a: Vec2, _ b: Vec2, _ c: Vec2, _ d: Vec2, depth: Int) {
            // Distance to the finite chord also catches collinear cubics that double back.
            let chord = d - a, length = simd_length_squared(chord)
            func distance(_ p: Vec2) -> Double {
                let t = length > 0 ? min(1, max(0, simd_dot(p - a, chord) / length)) : 0
                return simd_length_squared(p - a - t * chord)
            }
            // Keep curvature error below the area tolerance for an 8-bit coverage pixel.
            let tolerance = 1.0 / 64
            if depth >= 18 || max(distance(b), distance(c)) <= tolerance * tolerance {
                line(a, d)
                return
            }
            // de Casteljau subdivision in raster pixels.
            let ab = (a + b) / 2, bc = (b + c) / 2, cd = (c + d) / 2
            let p = (ab + bc) / 2, q = (bc + cd) / 2, m = (p + q) / 2
            curve(a, ab, p, m, depth: depth + 1)
            curve(m, q, cd, d, depth: depth + 1)
        }
        func finite(_ p: Vec2) -> Bool { p.x.isFinite && p.y.isFinite }
        func segment(_ a: Vec2, _ b: Vec2, _ c: Vec2, _ d: Vec2) {
            if a == b && c == d { line(a, d) }
            else if finite(a), finite(b), finite(c), finite(d) { curve(a, b, c, d, depth: 0) }
        }
        for contour in path.contours {
            guard let first = contour.vertices.first, let last = contour.vertices.last else { continue }
            if quantizeForCoverage {
                let start = coverageVertex(first, in: grid)
                var previous = start
                for vertex in contour.vertices.dropFirst() {
                    let next = coverageVertex(vertex, in: grid)
                    segment(previous.point, previous.point + previous.outTangent, next.point + next.inTangent, next.point)
                    previous = next
                }
                if contour.isClosed && contour.vertices.count > 1 {
                    segment(previous.point, previous.point + previous.outTangent, start.point + start.inTangent, start.point)
                } else if !contour.isClosed {
                    line(previous.point, start.point)
                }
                continue
            }
            for i in 0..<contour.segmentCount {
                let s = contour.segment(i)
                segment(grid.pointInRaster(s.p0), grid.pointInRaster(s.p1), grid.pointInRaster(s.p2), grid.pointInRaster(s.p3))
            }
            if !contour.isClosed { line(grid.pointInRaster(last.point), grid.pointInRaster(first.point)) }
        }
        return edges
    }
}
