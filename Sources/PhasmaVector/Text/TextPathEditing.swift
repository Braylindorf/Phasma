import PhasmaCore
import simd

/// A UTF-16 insertion stop on a text path, measured in layer pixels.
public struct TextPathCaret: Sendable {
    public let index: Int
    public let top: Vec2
    public let bottom: Vec2
}

/// The typographic caret stops for a sampled text path.
public struct TextPathEditingGeometry: Sendable {
    public let carets: [TextPathCaret]

    /// The visible stop at or immediately before a UTF-16 boundary.
    public func caret(at index: Int) -> TextPathCaret? {
        carets.last { $0.index <= index } ?? carets.first
    }

    /// Finds the closest visible caret segment in layer pixels.
    public func index(at point: Vec2) -> Int? {
        func distance(_ caret: TextPathCaret) -> Double {
            let axis = caret.bottom - caret.top
            let lengthSquared = simd_length_squared(axis)
            let fraction = lengthSquared > 0 ? simd_dot(point - caret.top, axis) / lengthSquared : 0
            let nearest = caret.top + min(1, max(0, fraction)) * axis
            return simd_length_squared(point - nearest)
        }
        return carets.min { distance($0) < distance($1) }?.index
    }
}

extension TextLayout {
    /// Lays out editing stops with the same document, mask, margins, alignment and
    /// direction as drawing. Stops beyond an open path are omitted. Per-character
    /// animators alter the picture without changing the text's insertion stops.
    public static func pathEditingGeometry(for text: SampledText) -> TextPathEditingGeometry? {
        guard let options = text.pathOptions else { return nil }
        let layout = cached(text.document).layout
        guard let placement = TextPathPlacement(options, layout: layout, justification: text.document.justification) else { return nil }
        let centers = options.forceAlignment ? layout.pathClusterCenters() : [:]
        var stops: [TextPathCaret] = []
        for (index, line) in layout.lines.enumerated() {
            let anchors = centers[index]?.values.map(\.x).sorted() ?? []
            var interval = 0
            for caret in layout.carets[index].sorted(by: { $0.x < $1.x }) {
                let x = caret.x
                while interval + 1 < anchors.count - 1 && x > anchors[interval + 1] { interval += 1 }
                let fraction = alignmentFraction(x, anchors: anchors, interval: interval)
                // Outside the first/last forced cluster center, keep the caret's
                // offset from that glyph instead of piling both of its edges together.
                let pivotX = min(max(x, anchors.first ?? x), anchors.last ?? x)
                let pivot = Vec2(pivotX, line.baseline)
                guard let matrix = placement.transform(pivot: pivot, distanceFromStart: pivotX - line.minX, line: line,
                                                       forcedFraction: fraction) else { continue }
                stops.append(TextPathCaret(index: caret.index,
                                           top: matrix.apply(Vec2(x, line.baseline - line.ascent)),
                                           bottom: matrix.apply(Vec2(x, line.baseline + line.descent))))
            }
        }
        // At a soft wrap the later visual line provides the stop for the shared index.
        var byIndex: [Int: TextPathCaret] = [:]
        for stop in stops { byIndex[stop.index] = stop }
        return TextPathEditingGeometry(carets: byIndex.values.sorted { $0.index < $1.index })
    }

    func pathClusterCenters() -> [Int: [Range<Int>: Vec2]] {
        var centers: [Int: [Range<Int>: Vec2]] = [:]
        for glyph in glyphs where centers[glyph.line]?[glyph.range] == nil {
            centers[glyph.line, default: [:]][glyph.range] = Vec2(glyph.origin.x + glyph.advance / 2, lines[glyph.line].baseline)
        }
        return centers
    }

    private static func alignmentFraction(_ x: Double, anchors: [Double], interval: Int) -> Double? {
        guard !anchors.isEmpty else { return nil }
        guard anchors.count > 1 else { return 0 }
        let left = anchors[interval], right = anchors[interval + 1]
        let fraction = right > left ? (x - left) / (right - left) : 0
        return min(1, max(0, (Double(interval) + fraction) / Double(anchors.count - 1)))
    }
}
