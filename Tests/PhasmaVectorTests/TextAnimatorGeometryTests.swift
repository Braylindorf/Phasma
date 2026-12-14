import Foundation
import PhasmaCore
import Testing
@testable import PhasmaVector

@Suite struct TextAnimatorGeometryTests {
    @Test func wordAndLinePivotsUseVisualAdvancesAndLogicalFirstEm() throws {
        let large = TextStyle(fontSize: 56)
        let small = TextStyle(fontSize: 30)
        // The first logical Hebrew character is rightmost visually and uses the larger em.
        let doc = TextDocument(text: "שלום   \nMix", style: small, runs: [
            TextStyleRun(location: 0, length: 1, style: large),
            TextStyleRun(location: 8, length: 1, style: large),
        ])
        let layout = TextLayout(doc)
        let ink = layout.glyphs.filter { !$0.outline.isEmpty }
        #expect(ink.filter { $0.line == 0 }.map(\.range.lowerBound) == [3, 2, 1, 0])
        let rest = VectorContents.drawList(text: SampledText(document: doc))
        for grouping in [TextAnimatorGrouping.word, TextAnimatorGrouping.line, TextAnimatorGrouping.character] {
            var animator = SampledTextAnimator(selectors: [], values: ["rotation": .number(90), "positionEm": .vec2(Vec2(0, 0.5))])
            animator.groupingID = grouping
            let moved = VectorContents.drawList(text: SampledText(document: doc, animators: [animator]))
            #expect(moved.flattenedFills.count == ink.count)
            for (i, glyph) in ink.enumerated() {
                let line = layout.lines[glyph.line]
                let word = ink.filter { $0.line == glyph.line }
                let left = try #require(word.map { min($0.origin.x, $0.origin.x + $0.advance) }.min())
                let right = try #require(word.map { max($0.origin.x, $0.origin.x + $0.advance) }.max())
                let pivot = switch grouping {
                case TextAnimatorGrouping.word: Vec2((left + right) / 2, line.baseline)
                case TextAnimatorGrouping.line: Vec2((line.minX + line.maxX) / 2, line.baseline)
                default: glyph.origin
                }
                let em = grouping == TextAnimatorGrouping.character ? glyph.style.fontSize : large.fontSize
                let p = try #require(rest.flattenedFills[i].path.contours.first?.vertices.first?.point)
                let q = try #require(moved.flattenedFills[i].path.contours.first?.vertices.first?.point)
                #expect(abs(q.x - (pivot.x - (p.y - pivot.y))) < 1e-8)
                #expect(abs(q.y - (pivot.y + p.x - pivot.x + 0.5 * em)) < 1e-8)
            }
        }
    }

    @Test func oneWrappedWordRotatesAroundEachPiecesOwnBaseline() throws {
        let doc = TextDocument(text: "OVERFLOWING", style: TextStyle(fontName: "Menlo-Regular", fontSize: 35),
                               boxSize: Vec2(135, 290))
        let layout = TextLayout(doc)
        #expect(layout.words == [0..<11])
        #expect(layout.lines.count == 2)
        var animator = SampledTextAnimator(selectors: [], values: ["rotation": .number(180)])
        animator.groupingID = TextAnimatorGrouping.word
        let moved = VectorContents.drawList(text: SampledText(document: doc, animators: [animator])).flattenedFills
        let glyphs = layout.glyphs.filter { !$0.outline.isEmpty }
        #expect(moved.count == glyphs.count)
        for i in glyphs.indices {
            let glyph = glyphs[i]
            let line = layout.lines[glyph.line]
            let p = try #require(glyph.outline.contours.first?.vertices.first?.point)
            let q = try #require(moved[i].path.contours.first?.vertices.first?.point)
            #expect(abs(p.x + q.x - line.minX - line.maxX) < 1e-8)
            #expect(abs(p.y + q.y - 2 * line.baseline) < 1e-8)
        }
    }

    @Test func groupStaysRigidWhenItsSelectorWeightsDiffer() throws {
        let doc = TextDocument(text: "AB")
        let rest = VectorContents.drawList(text: SampledText(document: doc)).flattenedFills
        let ramp = SampledTextAnimator.Selector(unit: .characters, shape: .rampUp, randomizeOrder: false, values: [:])
        var animator = SampledTextAnimator(selectors: [ramp], values: ["position": .vec2(Vec2(0, 40))])
        animator.groupingID = TextAnimatorGrouping.word
        let moved = VectorContents.drawList(text: SampledText(document: doc, animators: [animator])).flattenedFills
        #expect(moved.count == 2 && rest.count == 2)
        for (from, to) in zip(rest, moved) { #expect(abs(to.path.bounds.y - from.path.bounds.y - 20) < 1e-8) }
    }

    @Test func wordGroupingGivesAttachedAndStandalonePunctuationTheRightPivot() throws {
        let data = TextLayout.cached(TextDocument(text: "dawn, — pre-dawn"))
        let groups = TextGroups(data, byWord: true)
        #expect(groups.groups.map(\.units) == [0..<5, 6..<7, 8..<16])
        for (glyph, group) in zip(data.layout.glyphs, groups.membership) {
            let expected = data.units.words[glyph.range.lowerBound]
            #expect(group == expected)
        }
    }

    @Test func emAnchorAddsToPixelAnchorAndUsesTheGroupRepresentativesSize() throws {
        for size in [60.0, 120.0] {
            let style = TextStyle(fontName: "Menlo-Regular", fontSize: size)
            let doc = TextDocument(text: "H", style: style)
            let glyph = try #require(TextLayout(doc).glyphs.first)
            let em = Vec2(glyph.advance / (2 * size), -0.35)
            let pixels = Vec2(2, -3)
            let animator = SampledTextAnimator(selectors: [], values: [
                "rotation": .number(180), "anchorPointEm": .vec2(em), "anchorPoint": .vec2(pixels),
            ])
            let drawn = try #require(VectorContents.drawList(text: SampledText(document: doc, animators: [animator])).flattenedFills.first)
            let pivot = glyph.origin + em * size + pixels
            let source = glyph.outline.contours.flatMap(\.vertices)
            let destination = drawn.path.contours.flatMap(\.vertices)
            #expect(source.count == destination.count)
            for (a, b) in zip(source, destination) {
                #expect(abs(a.point.x + b.point.x - 2 * pivot.x) < 1e-8)
                #expect(abs(a.point.y + b.point.y - 2 * pivot.y) < 1e-8)
            }
        }

        let doc = TextDocument(text: " Ωi", style: TextStyle(fontSize: 40), runs: [
            TextStyleRun(location: 1, length: 1, style: TextStyle(fontSize: 80)),
        ])
        let data = TextLayout.cached(doc)
        for grouping in [TextAnimatorGrouping.word, TextAnimatorGrouping.line] {
            var animator = SampledTextAnimator(selectors: [], values: ["rotation": .number(180), "anchorPointEm": .vec2(Vec2(0.1, -0.35))])
            animator.groupingID = grouping
            let group = try #require(TextGroups(data, byWord: grouping == TextAnimatorGrouping.word).groups.first)
            let pivot = group.pivot + Vec2(8, -28)
            let fills = VectorContents.drawList(text: SampledText(document: doc, animators: [animator])).flattenedFills
            for (glyph, fill) in zip(data.layout.glyphs.filter { !$0.outline.isEmpty }, fills) {
                let a = try #require(glyph.outline.contours.first?.vertices.first?.point)
                let b = try #require(fill.path.contours.first?.vertices.first?.point)
                #expect(abs(a.x + b.x - 2 * pivot.x) < 1e-8)
                #expect(abs(a.y + b.y - 2 * pivot.y) < 1e-8)
            }
        }
    }

    @Test func trackingKeepsEachLinesFlushEdgeAndLineSpacingKeepsItsVerticalOffset() throws {
        let style = TextStyle(fontName: "Menlo-Regular", fontSize: 50)
        let cases: [(TextJustification, String, Vec2?, [Double])] = [
            (.left, "AAA\nAAA", nil, [0, 0]),
            (.center, "AAA\nAAA", nil, [0.5, 0.5]),
            (.right, "AAA\nAAA", nil, [1, 1]),
            (.justifyAll, "AAA AAA", Vec2(110, 220), [0, 0]),
            (.justifyLastLeft, "AAA AAA", Vec2(110, 220), [0, 0]),
            (.justifyLastCenter, "AAA AAA", Vec2(110, 220), [0, 0.5]),
            (.justifyLastRight, "AAA AAA", Vec2(110, 220), [0, 1]),
        ]
        for (justification, text, box, flushes) in cases {
            let doc = TextDocument(text: text, style: style, justification: justification, boxSize: box)
            let rest = VectorContents.drawList(text: SampledText(document: doc)).flattenedFills
            #expect(rest.count == 6)
            for tracking in [-200.0, 0.0, 200.0] {
                let animator = SampledTextAnimator(selectors: [], values: ["tracking": .number(tracking), "lineSpacing": .vec2(Vec2(13, 17))])
                let fills = VectorContents.drawList(text: SampledText(document: doc, animators: [animator])).flattenedFills
                #expect(fills.count == rest.count)
                for (i, pair) in zip(rest, fills).enumerated() {
                    let line = i / 3, column = i % 3
                    let flush = flushes[line]
                    let dx = (Double(column) - 2 * flush) * (tracking / 1000 * style.fontSize) + (flush == 0 ? Double(line) * 13 : 0)
                    #expect(abs(pair.1.path.bounds.x - pair.0.path.bounds.x - dx) < 1e-8, "\(justification) line \(line)")
                    #expect(abs(pair.1.path.bounds.y - pair.0.path.bounds.y - Double(line) * 17) < 1e-8)
                }
            }
        }
    }

    @Test func originalLineUsesRestMetricsAndStyledInkThenClipsTheBlur() throws {
        let style = TextStyle(fontName: "HelveticaNeue-Italic", fontSize: 64, strokeColor: .white, strokeWidth: 12, fauxItalic: true)
        let doc = TextDocument(text: "Ágy\nBelow", style: style)
        let layout = TextLayout(doc)
        let line = try #require(layout.lines.first)
        var expected = Rect(x: line.minX, y: line.baseline - line.ascent, width: line.maxX - line.minX, height: line.ascent + line.descent)
        let ink = restingInk(layout)
        expected = expected.union(ink[0]).insetBy(-2)
        let bottom = min(expected.maxY, max(ink[0].maxY, (ink[0].maxY + ink[1].minY) / 2))
        expected.height = bottom - expected.minY
        #expect(expected.minX < line.minX - 2)
        let firstLine = SampledTextAnimator.Selector(unit: .lines, shape: .square, randomizeOrder: false, values: ["end": .number(50)])
        var clip = SampledTextAnimator(selectors: [firstLine], values: ["position": .vec2(Vec2(0, 70)), "blur": .vec2(Vec2(8, 18))])
        clip.clipID = TextAnimatorClip.originalLine
        var secondClip = SampledTextAnimator(selectors: [firstLine], values: [:])
        secondClip.clipID = clip.clipID
        let actual = VectorContents.drawList(text: SampledText(document: doc, animators: [clip, secondClip]))
        let first = try #require(actual.nodes.first)
        guard case .clipped(let rect, let children) = first else {
            Issue.record("First line should be clipped."); return
        }
        #expect(rect == expected)
        #expect(children.count == 3)
        #expect(children.allSatisfy { if case .blurred(Vec2(8, 18), _) = $0 { return true }; return false })
        #expect(actual.nodes.count == 1 + 2 * "Below".count)
        clip.clipID = TextAnimatorClip.none
        let raw = VectorContents.drawList(text: SampledText(document: doc, animators: [clip]))
        var firstLineInk = Rect.zero
        for fill in DrawList(nodes: Array(raw.nodes.prefix(3))).flattenedFills { firstLineInk = firstLineInk.union(fill.path.bounds) }
        let blurX = 36.0, blurY = 72.0
        let expanded = Rect(x: firstLineInk.x - blurX, y: firstLineInk.y - blurY,
                            width: firstLineInk.width + 2 * blurX, height: firstLineInk.height + 2 * blurY)
        let secondLine = DrawList(nodes: Array(raw.nodes.dropFirst(3))).flattenedFills.reduce(Rect.zero) { $0.union($1.path.bounds) }
        let expectedBounds = expanded.intersection(expected).union(secondLine)
        #expect(abs(actual.bounds.y - expectedBounds.y) < 1e-8)
        #expect(abs(actual.bounds.height - expectedBounds.height) < 1e-8)
        #expect(abs(raw.bounds.minY - expanded.union(secondLine).minY) < 1e-8)
        #expect(abs(raw.bounds.maxY - expanded.union(secondLine).maxY) < 1e-8)

        let path = BezierPath(vertices: [PathVertex(x: 0, y: 110), PathVertex(x: 800, y: 110)], isClosed: false)
        let onPath = SampledText(document: doc, animators: [clip, secondClip], pathOptions: SampledTextPath(path: path))
        var withoutClipping = onPath
        withoutClipping.animators = [clip]
        #expect(VectorContents.drawList(text: onPath) == VectorContents.drawList(text: withoutClipping))
    }

    @Test func lineClipBisectsInkGapAtDefaultLeadingAndPreservesOverlappingInkAtTightLeading() throws {
        for leading in [nil, 72.0] as [Double?] {
            let style = TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 80, leading: leading)
            let layout = TextLayout(TextDocument(text: "gy\nÁg", style: style))
            let ink = restingInk(layout)
            let clips = TextDrawing.clipRects(layout, clippedLines: [true, true])
            let midpoint = (ink[0].maxY + ink[1].minY) / 2
            if leading == nil {
                #expect(ink[0].maxY < ink[1].minY)
                #expect(abs(clips[0].maxY - midpoint) < 1e-8)
                #expect(abs(clips[1].minY - midpoint) < 1e-8)
            } else {
                #expect(ink[0].maxY > ink[1].minY)
                #expect(abs(clips[0].maxY - ink[0].maxY) < 1e-8)
                #expect(abs(clips[1].minY - ink[1].minY) < 1e-8)
            }
            for (clip, ink) in zip(clips, ink) {
                #expect(clip.minX <= ink.minX + 1e-8 && clip.maxX >= ink.maxX - 1e-8)
                #expect(clip.minY <= ink.minY + 1e-8 && clip.maxY >= ink.maxY - 1e-8)
            }
        }

        let style = TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 80)
        let single = TextLayout(TextDocument(text: "Ágy", style: style))
        let line = try #require(single.lines.first)
        let metrics = Rect(x: line.minX, y: line.baseline - line.ascent, width: line.maxX - line.minX, height: line.ascent + line.descent)
        #expect(TextDrawing.clipRects(single, clippedLines: [true]) == [metrics.union(restingInk(single)[0]).insetBy(-2.5)])
    }

    @Test func glyphCounterTrimsIndependentlyAndFullStrokeStaysClosed() throws {
        let doc = TextDocument(text: "O", style: TextStyle(fontSize: 100, strokeColor: .black, strokeWidth: 1))
        let glyph = try #require(TextLayout(doc).glyphs.first)
        let original = glyph.outline.contours.filter { $0.segmentCount > 0 }
        #expect(original.count == 2)
        let half = TextContourGeometry.trimmedContours(glyph.outline, start: 0.25, end: 0.75)
        #expect(half.contours.count == 2)
        for (actual, original) in zip(half.contours, original) {
            #expect(!actual.isClosed)
            let ratio = MeasuredContour(actual).length / MeasuredContour(original).length
            #expect(abs(ratio - 0.5) < 1e-5)
        }
        let full = TextContourGeometry.trimmedContours(glyph.outline, start: 0, end: 1)
        #expect(full.contours == original && full.contours.allSatisfy(\.isClosed))
        let accent = RGBAColor(red: 1, green: 0.5, blue: 0.25)
        var sample = SampledText(document: doc)
        sample.outline = ["start": .number(75), "end": .number(25), "widthEm": .number(0.03125),
                          "color": .color(accent), "fillOpacity": .number(40)]
        let fills = VectorContents.drawList(text: sample).flattenedFills
        #expect(fills.map(\.paint) == [.solid(.black), .solid(.white), .solid(accent)])
        #expect(fills.map(\.opacity) == [1, 0.4, 1])
        #expect(fills.last?.path == half.stroked(width: 3.125, cap: .round, join: .round))
        sample.outline?["start"] = .number(25)
        #expect(VectorContents.drawList(text: sample).flattenedFills.count == 2)

        sample.outline?["start"] = .number(0)
        sample.outline?["end"] = .number(100)
        let fullAccent = try #require(VectorContents.drawList(text: sample).flattenedFills.last)
        #expect(fullAccent.path == full.stroked(width: 3.125, cap: .round, join: .round))
        #expect(fullAccent.path.contours.count == 4)
    }

    @Test func partialOpacityIsolatesOverlappingPaintsAndAppliesDirectlyToHollowGlyphs() throws {
        let doc = TextDocument(text: "H", style: TextStyle(fontName: "Menlo-Regular", fontSize: 90))
        let opacity = SampledTextAnimator(selectors: [], values: ["opacity": .number(50)])
        let accent = RGBAColor(red: 0.2, green: 0.7, blue: 1)
        var sample = SampledText(document: doc, animators: [opacity])
        sample.outline = ["widthEm": .number(0.066), "color": .color(accent)]
        let node = try #require(VectorContents.drawList(text: sample).nodes.first)
        guard case .group(let alpha, .normal, let parts) = node,
              parts.count == 2, case .fill(let fill) = parts[0], case .fill(let stroke) = parts[1] else {
            Issue.record("The fill and its contour need isolated opacity."); return
        }
        #expect(alpha == 0.5 && fill.opacity == 1 && stroke.opacity == 1)
        #expect(fill.paint == .solid(.white) && stroke.paint == .solid(accent))
        // Find an actual shared interior point. Opaque accent and fill together give 0.5 alpha
        // after isolation, whereas two half-alpha draws give 0.5 + (1 - 0.5) × 0.5 = 0.75.
        let bounds = fill.path.bounds
        let overlaps = stride(from: bounds.minX + 1, to: bounds.maxX, by: 2).contains { x in
            fill.path.contains(Vec2(x, bounds.center.y)) && stroke.path.contains(Vec2(x, bounds.center.y))
        }
        #expect(overlaps)
        sample.outline?["fillOpacity"] = .number(0)
        #expect(VectorContents.drawList(text: sample).nodes == [.fill(DrawFill(path: stroke.path, paint: stroke.paint, opacity: 0.5))])

        sample.outline = nil
        sample.document.style.strokeColor = .black
        sample.document.style.strokeWidth = 6
        let styled = try #require(VectorContents.drawList(text: sample).nodes.first)
        guard case .group(0.5, .normal, let styledParts) = styled else {
            Issue.record("The styled stroke overlaps the fill too."); return
        }
        #expect(styledParts.count == 2)
        sample.document.style.fillColor = nil
        #expect(VectorContents.drawList(text: sample).nodes == [.fill(DrawFill(
            path: try #require(TextLayout(sample.document).glyphs.first).outline.stroked(width: 6, join: .round),
            paint: .solid(.black), opacity: 0.5
        ))])
    }

    @Test func fillOpacityAppliesToColorGlyphsWithoutAnAccent() throws {
        var sample = SampledText(document: TextDocument(text: "🚀"))
        sample.outline = ["widthEm": .number(0.2), "fillOpacity": .number(27)]
        let image = try #require(VectorContents.drawList(text: sample).nodes.first)
        guard case .image(let bitmap) = image else { Issue.record("Expected a colour glyph."); return }
        #expect(bitmap.opacity == 0.27)
        #expect(VectorContents.drawList(text: sample).nodes.count == 1)
        sample.outline?["fillOpacity"] = .number(0)
        #expect(VectorContents.drawList(text: sample).isEmpty)
    }
}

private func restingInk(_ layout: TextLayout) -> [Rect] {
    var ink = [Rect](repeating: .zero, count: layout.lines.count)
    for glyph in layout.glyphs {
        let bounds = glyph.inkBounds.union(glyph.outline.stroked(width: glyph.style.strokeWidth, cap: .round, join: .round).bounds)
        ink[glyph.line] = ink[glyph.line].union(bounds)
    }
    return ink
}
