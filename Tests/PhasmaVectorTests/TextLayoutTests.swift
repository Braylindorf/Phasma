import Foundation
import PhasmaCore
import Testing
@testable import PhasmaVector

@Suite struct VectorTextTests {
    @Test func caretsRoundTripAcrossLinesAndGraphemes() {
        let text = "A e\u{301} fi\r\n שלום\n"
        let layout = TextLayout(TextDocument(text: text, style: TextStyle(fontName: "Helvetica", fontSize: 36)))
        #expect(layout.lines.count == 3)
        #expect(layout.glyphs.contains { $0.range == 2..<4 })
        #expect(layout.wordRange(at: 2) == 2..<4)
        #expect(layout.lineRange(at: 4) == 0..<7)
        var offset = 0
        for character in text {
            let rectangle = layout.caretRect(at: offset)
            #expect(layout.index(at: Vec2(rectangle.x, rectangle.y)) == offset, "UTF-16 index \(offset)")
            offset += String(character).utf16.count
        }
        let last = layout.caretRect(at: offset)
        #expect(layout.index(at: Vec2(last.x, last.y)) == offset)
        #expect(layout.selectionRects(for: 2..<4).count == 1)
        #expect(layout.caretRect(at: 3) == layout.caretRect(at: 2))
    }

    @Test func bidirectionalRunsAndLigaturesUseOriginalUTF16() {
        let layout = TextLayout(TextDocument(text: "abc אבג office", style: TextStyle(fontName: "Helvetica", fontSize: 48)))
        let hebrew = layout.glyphs.filter { $0.range.overlaps(4..<7) }
        #expect(hebrew.map { $0.range.lowerBound } == [6, 5, 4])
        #expect(hebrew[0].origin.x < hebrew[2].origin.x)
        #expect(layout.selectionRects(for: 2..<6).count == 2)
        let ligature = TextLayout(TextDocument(text: "fi", style: TextStyle(fontName: "HelveticaNeue", fontSize: 42)))
        #expect(ligature.glyphs.count == 1)
        #expect(ligature.glyphs.first?.range == 0..<2)
        let first = ligature.caretRect(at: 0)
        let middle = ligature.caretRect(at: 1)
        let last = ligature.caretRect(at: 2)
        #expect(first.x < middle.x && middle.x < last.x)
        #expect(ligature.index(at: Vec2(middle.x, middle.y)) == 1)
    }

    @Test func allCapsStylesScalingFallbackAndColorGlyphs() throws {
        let basic = TextStyle(fontName: "Helvetica", fontSize: 40)
        var caps = basic
        caps.allCaps = true
        caps.baselineShift = 6
        caps.horizontalScale = 150
        caps.verticalScale = 125
        let plain = TextLayout(TextDocument(text: "SS", style: basic))
        let expanded = TextLayout(TextDocument(text: "ß", style: caps))
        #expect(expanded.glyphs.count == 2)
        #expect(expanded.glyphs.map(\.range) == [0..<1, 0..<1])
        #expect(expanded.glyphs[0].origin.y == -6)
        #expect(expanded.bounds.width > plain.bounds.width * 1.4)
        #expect(expanded.glyphs[0].outline.bounds.height > plain.glyphs[0].outline.bounds.height * 1.2)
        var missing = basic
        missing.fontName = "Phasma-Nonexistent-Selection-Test"
        let styled = TextLayout(TextDocument(text: "xß😀", style: missing,
                                             runs: [TextStyleRun(location: 1, length: 1, style: caps)]))
        #expect(styled.missingFonts == [missing.fontName])
        let emoji = try #require(styled.glyphs.first { $0.range == 2..<4 })
        #expect(emoji.isColorBitmap)
        #expect(emoji.outline.isEmpty)
        var boldItalic = basic
        boldItalic.fauxBold = true
        boldItalic.fauxItalic = true
        let start = TextLayout(TextDocument(text: "H", style: basic))
        let end = TextLayout(TextDocument(text: "H", style: boldItalic))
        #expect(end.glyphs[0].advance == start.glyphs[0].advance)
        #expect(end.glyphs[0].outline.bounds.width > start.glyphs[0].outline.bounds.width)
    }

    @Test func boxJustificationLeadingAndTracking() {
        let base = TextStyle(fontName: "Helvetica", fontSize: 24)
        let content = "One two three four five\nLast"
        let box = Vec2(135, 400)
        let justified = TextLayout(TextDocument(text: content, style: base, justification: .justifyLastRight, boxSize: box))
        #expect(justified.lines.count >= 3)
        #expect(abs(justified.lines[0].maxX - box.x) < 0.1)
        #expect(abs((justified.lines.last?.maxX ?? 0) - box.x) < 0.1)
        #expect((justified.lines.last?.minX ?? 0) > 0)
        var tracked = base
        tracked.tracking = 200
        tracked.leading = 41
        let untracked = TextLayout(TextDocument(text: "ABA\nB", style: base))
        let spaced = TextLayout(TextDocument(text: "ABA\nB", style: tracked))
        #expect(abs(spaced.glyphs[1].origin.x - untracked.glyphs[1].origin.x - 4.8) < 0.1)
        #expect(spaced.lines[1].baseline == 41)
    }

    @Test func eachSelectorShapeMatchesCharacterPositions() {
        let cases: [(TextSelectorShape, [Double])] = [
            (.square, [1, 1, 1, 1]),
            (.rampUp, [0.125, 0.375, 0.625, 0.875]),
            (.rampDown, [0.875, 0.625, 0.375, 0.125]),
            (.triangle, [0.25, 0.75, 0.75, 0.25]),
            (.round, [0.6614378278, 0.9682458366, 0.9682458366, 0.6614378278]),
            (.smooth, [0.1464466094, 0.8535533906, 0.8535533906, 0.1464466094]),
        ]
        let document = TextDocument(text: "ABCD", style: TextStyle(fontName: "Helvetica", fontSize: 28))
        let base = VectorContents.drawList(text: SampledText(document: document)).flattenedFills
        for (shape, weights) in cases {
            let selector = SampledTextAnimator.Selector(unit: .characters, shape: shape, randomizeOrder: false, values: [:])
            let animation = SampledTextAnimator(selectors: [selector], values: ["position": .vec2(Vec2(32, 0))])
            let fills = VectorContents.drawList(text: SampledText(document: document, animators: [animation])).flattenedFills
            #expect(fills.count == 4)
            for i in fills.indices {
                let displacement = fills[i].path.bounds.x - base[i].path.bounds.x
                #expect(abs(displacement - weights[i] * 32) < 1e-6)
            }
        }
        let soft = SampledTextAnimator.Selector(unit: .characters, shape: .square, randomizeOrder: false,
                                                values: ["start": .number(12.5), "end": .number(62.5), "offset": .number(0)])
        #expect(soft.weight(at: 0, count: 4) == 0.5 && soft.weight(at: 2, count: 4) == 0.5)
        let eased = SampledTextAnimator.Selector(unit: .characters, shape: .rampUp, randomizeOrder: false,
                                                  values: ["easeLow": .number(80), "amount": .number(-50)])
        #expect(eased.weight(at: 0, count: 4) > -0.0625)
    }

    @Test func unitsRandomizationAndStackedProperties() {
        let document = TextDocument(text: "A B\nC D", style: TextStyle(fontName: "Helvetica", fontSize: 28))
        let original = VectorContents.drawList(text: SampledText(document: document)).flattenedFills
        let firstWord = SampledTextAnimator.Selector(unit: .words, shape: .square, randomizeOrder: false, values: ["end": .number(25)])
        let firstLine = SampledTextAnimator.Selector(unit: .lines, shape: .square, randomizeOrder: false, values: ["end": .number(50)])
        let letters = SampledTextAnimator.Selector(unit: .charactersExcludingSpaces, shape: .square, randomizeOrder: false,
                                                    values: ["end": .number(50)])
        let move = SampledTextAnimator(selectors: [firstWord, firstWord], values: ["position": .vec2(Vec2(12, 0))])
        let paint = SampledTextAnimator(selectors: [letters], values: ["fillColor": .color(.black), "opacity": .number(50)])
        let space = SampledTextAnimator(selectors: [firstLine], values: ["tracking": .number(100), "lineSpacing": .vec2(Vec2(0, 10))])
        let fills = VectorContents.drawList(text: SampledText(document: document, animators: [move, paint, space])).flattenedFills
        #expect(fills.count == 4)
        #expect(abs(fills[0].path.bounds.x - original[0].path.bounds.x - 24) < 1e-8)
        #expect(fills[0].paint == .solid(.black) && fills[1].opacity == 0.5)
        #expect(abs(fills[1].path.bounds.x - original[1].path.bounds.x - 5.6) < 1e-8)
        #expect(abs(fills[2].path.bounds.y - original[2].path.bounds.y - 10) < 1e-8)
        let rotation = SampledTextAnimator(selectors: [firstWord], values: ["rotation": .number(90), "strokeColor": .color(.black),
                                                                            "strokeWidth": .number(3)])
        let rotated = VectorContents.drawList(text: SampledText(document: document, animators: [rotation])).flattenedFills
        #expect(rotated.count == 5)
        #expect(abs(rotated[1].path.bounds.width - original[0].path.bounds.height) < 1e-8)
        #expect(rotated[0].path.bounds.width > rotated[1].path.bounds.width)
        func randomized(_ seed: Double) -> DrawList {
            let selector = SampledTextAnimator.Selector(unit: .charactersExcludingSpaces, shape: .rampUp, randomizeOrder: true,
                                                        values: ["randomSeed": .number(seed)])
            return VectorContents.drawList(text: SampledText(document: document, animators: [
                SampledTextAnimator(selectors: [selector], values: ["scale": .vec2(Vec2(150, 150))]),
            ]))
        }
        #expect(randomized(14) == randomized(14))
        #expect(randomized(14) != randomized(15))
    }
}
