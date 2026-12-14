import Dispatch
import PhasmaCore
import Synchronization

/// Cached geometry is independent of paint, range animation and placement.
enum TextContourGeometry {
    private static let measures = TextCache<PathMeasure>(maximum: 4 * 1024 * 1024)
    private static let strokes = TextCache<Stroke>(maximum: 8 * 1024 * 1024)

    struct Stroke: Sendable {
        let path: BezierPath
        let bounds: Rect

        init(_ path: BezierPath) {
            self.path = path
            bounds = path.bounds
        }
    }

    static func fullStroke(_ outline: BezierPath, width: Double) -> BezierPath {
        fullStroke(outline, key: ContentKey(of: outline), width: width).path
    }

    static func fullStroke(_ outline: BezierPath, key: ContentKey, width: Double) -> Stroke {
        var hash = ContentHasher()
        hash.combine(key)
        hash.combine(width)
        let key = hash.finalize()
        if let stroke = strokes.value(for: key) { return stroke }
        let path = outline.stroked(width: width, cap: .round, join: .round)
        let stroke = Stroke(path)
        strokes.store(stroke, for: key, bytes: 128 + path.vertexCount * MemoryLayout<PathVertex>.stride
                      + path.contours.count * MemoryLayout<PathContour>.stride)
        return stroke
    }

    static func trimmedContours(_ outline: BezierPath, key: ContentKey? = nil, start: Double, end: Double) -> BezierPath {
        guard end > start else { return .empty }
        if start == 0 && end == 1 {
            // CGPath can emit a move-only subpath between two closed glyph contours.
            return BezierPath(contours: outline.contours.filter { $0.segmentCount > 0 })
        }
        let key = key ?? ContentKey(of: outline)
        let measure: PathMeasure
        if let cached = measures.value(for: key) {
            measure = cached
        } else {
            measure = PathMeasure(outline)
            let bytes = 128 + outline.vertexCount * (MemoryLayout<PathVertex>.stride + MemoryLayout<Double>.stride)
                + measure.contours.count * (MemoryLayout<MeasuredContour>.stride + 2 * MemoryLayout<Double>.stride)
            measures.store(measure, for: key, bytes: bytes)
        }
        return BezierPath(contours: measure.contours.compactMap { contour in
            guard contour.length > 0 else { return nil }
            return contour.slice(from: start * contour.length, to: end * contour.length)
        })
    }
}

struct TextOutline: Sendable {
    let start: Double
    let end: Double
    let widthEm: Double
    let color: RGBAColor
    let fillOpacity: Double

    init(_ values: [String: PropertyValue]?) {
        let a = unit((values?["start"]?.number ?? 0) / 100)
        let b = unit((values?["end"]?.number ?? 100) / 100)
        start = min(a, b)
        end = max(a, b)
        widthEm = unit(values?["widthEm"]?.number ?? 0)
        color = values?["color"]?.color ?? .white
        fillOpacity = unit((values?["fillOpacity"]?.number ?? 100) / 100)
    }

    var drawsAccent: Bool { widthEm > 0 && color.alpha > 0 && end > start }

    // Keep the original shaped coordinates through trimming and stroking. Moving the outline
    // to the origin first changes floating-point joins and can change the rasterized edges.
    func strokes(for data: CachedTextLayout, opacities: [Double]) -> [TextContourGeometry.Stroke?] {
        let glyphs = data.layout.glyphs
        @Sendable func stroke(_ i: Int) -> TextContourGeometry.Stroke? {
            let glyph = glyphs[i]
            guard !glyph.outline.isEmpty, opacities[i] > 0 else { return nil }
            let width = widthEm * glyph.style.fontSize
            let key = data.outlineKeys[i]
            if start == 0 && end == 1 {
                return TextContourGeometry.fullStroke(glyph.outline, key: key, width: width)
            }
            let trimmed = TextContourGeometry.trimmedContours(glyph.outline, key: key, start: start, end: end)
            return TextContourGeometry.Stroke(trimmed.stroked(width: width, cap: .round, join: .round))
        }

        let workers = min(4, glyphs.count / 24)
        guard workers > 1 else { return glyphs.indices.map(stroke) }
        // Workers own disjoint glyph ranges. Join the chunks in their original painter order.
        let chunks = Mutex(Array(repeating: [TextContourGeometry.Stroke?](), count: workers))
        DispatchQueue.concurrentPerform(iterations: workers) { worker in
            let range = worker * glyphs.count / workers ..< (worker + 1) * glyphs.count / workers
            let local = range.map(stroke)
            chunks.withLock { $0[worker] = local }
        }
        return chunks.withLock { $0.flatMap { $0 } }
    }
}
