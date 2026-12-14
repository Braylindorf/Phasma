import Foundation
import PhasmaCore

/// Extracts transformed glyph outlines from `SampledText` using the exact placement pipeline
/// `TextDrawing.draw` uses, without building fills, strokes, or blur nodes.
enum TextContours {
    static func contours(_ text: SampledText) -> BezierPath {
        let data = TextLayout.cached(text.document)
        let glyphs = data.layout.glyphs
        guard !glyphs.isEmpty else { return .empty }
        let (placements, _) = TextDrawing.computePlacements(text, data: data, trackClips: false)

        // Check whether glyphs are already in reading order (line ascending, source range start ascending).
        // LTR text is already ordered and avoids allocating an index array.
        var inReadingOrder = true
        for i in 1..<glyphs.count {
            let prev = glyphs[i - 1], curr = glyphs[i]
            if (prev.line, prev.range.lowerBound) > (curr.line, curr.range.lowerBound) {
                inReadingOrder = false
                break
            }
        }

        var result: [PathContour] = []
        result.reserveCapacity(glyphs.count)

        func appendGlyph(at i: Int) {
            let glyph = glyphs[i]
            let placement = placements[i]
            guard placement.opacity > 0, !glyph.isColorBitmap, !glyph.outline.isEmpty else { return }
            let transformed = placement.transform(glyph.outline)
            for contour in transformed.contours where contour.segmentCount > 0 {
                result.append(contour)
            }
        }

        if inReadingOrder {
            for i in glyphs.indices { appendGlyph(at: i) }
        } else {
            let order = glyphs.indices.sorted { a, b in
                let ga = glyphs[a], gb = glyphs[b]
                if ga.line != gb.line { return ga.line < gb.line }
                if ga.range.lowerBound != gb.range.lowerBound { return ga.range.lowerBound < gb.range.lowerBound }
                return a < b
            }
            for i in order { appendGlyph(at: i) }
        }

        return result.isEmpty ? .empty : BezierPath(contours: result)
    }
}
