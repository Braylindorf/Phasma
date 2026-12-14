import PhasmaCore
import PhasmaVector
import simd
import Testing

@Suite struct PathTextEditingTests {
    private let square = BezierPath(vertices: [PathVertex(x: 10, y: 10), PathVertex(x: 110, y: 10),
                                              PathVertex(x: 110, y: 110), PathVertex(x: 10, y: 110)], isClosed: true)
    private let document = TextDocument(text: "HHH", style: TextStyle(fontSize: 22))

    @Test func closedPathWrapsAcrossTheSeamInEitherDirection() throws {
        for reversed in [false, true] {
            func text(margin: Double) -> SampledText {
                SampledText(document: document, pathOptions: SampledTextPath(path: square, firstMargin: margin,
                                                                             perpendicular: true, reversed: reversed))
            }
            let nearSeam = text(margin: 380)
            let oneLapLater = text(margin: 780)
            let a = VectorContents.drawList(text: nearSeam).flattenedFills.map(\.path.bounds)
            let b = VectorContents.drawList(text: oneLapLater).flattenedFills.map(\.path.bounds)
            try #require(a.count == 3 && b.count == 3)
            for (before, after) in zip(a, b) {
                #expect(abs(before.x - after.x) < 1e-8 && abs(before.y - after.y) < 1e-8)
            }
            #expect(a[0].minY > a[1].minY || reversed)
            #expect(a[0].minX < a[2].minX || reversed)
            let editing = try #require(TextLayout.pathEditingGeometry(for: nearSeam))
            #expect(editing.carets.count == 4)
            for caret in editing.carets {
                #expect(editing.index(at: (caret.top + caret.bottom) / 2) == caret.index)
            }
        }
    }

    @Test func openPathOmitsOverflowAndPreservesVisibleCaretOrientation() throws {
        let line = BezierPath(vertices: [PathVertex(x: 50, y: 30), PathVertex(x: 50, y: 130)], isClosed: false)
        let glyph = try #require(TextLayout(document).glyphs.first)
        let options = SampledTextPath(path: line, firstMargin: 100 - 1.75 * glyph.advance)
        let text = SampledText(document: document, pathOptions: options)
        let picture = VectorContents.drawList(text: text)
        #expect(picture.flattenedFills.count == 2)
        let editing = try #require(TextLayout.pathEditingGeometry(for: text))
        #expect(editing.carets.map(\.index) == [0, 1])
        let caret = try #require(editing.caret(at: 1))
        #expect(abs(caret.top.y - caret.bottom.y) < 1e-8)
        #expect(editing.index(at: (caret.top + caret.bottom) / 2) == 1)

        let entirelyOff = SampledText(document: document, pathOptions: SampledTextPath(path: line, firstMargin: -100))
        #expect(VectorContents.drawList(text: entirelyOff).nodes.isEmpty)
        #expect(TextLayout.pathEditingGeometry(for: entirelyOff)?.carets.isEmpty == true)
    }

    @Test func forceAlignmentKeepsDistinctCaretStopsForOneGlyph() throws {
        let line = BezierPath(vertices: [PathVertex(x: 10, y: 50), PathVertex(x: 200, y: 50)], isClosed: false)
        let document = TextDocument(text: "H", style: TextStyle(fontSize: 22))
        let text = SampledText(document: document, pathOptions: SampledTextPath(path: line, firstMargin: 50, forceAlignment: true))
        let geometry = try #require(TextLayout.pathEditingGeometry(for: text))
        let first = try #require(geometry.caret(at: 0))
        let last = try #require(geometry.caret(at: 1))
        #expect(first.top.x < 60 && last.top.x > 60)
        #expect(geometry.index(at: first.top) == 0 && geometry.index(at: last.top) == 1)
    }
}
