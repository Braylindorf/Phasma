import Foundation
import PhasmaCore
import Testing
@testable import PhasmaVector

private func contourShape(_ type: ShapeItemType, _ values: [String: PropertyValue] = [:], items: [SampledShapeItem] = []) -> SampledShapeItem {
    var full: [String: PropertyValue] = [:]
    for spec in type.specs { full[spec.id] = values[spec.id] ?? spec.defaultValue }
    return SampledShapeItem(id: UUID(), type: type, values: full, items: items)
}

private func fillContours(_ list: DrawList) -> [PathContour] {
    list.flattenedFills.flatMap { fill in
        fill.path.contours.filter { $0.segmentCount > 0 }
    }
}

private func expectBoundsClose(_ a: Rect, _ b: Rect, tolerance: Double = 1e-6, sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(abs(a.x - b.x) < tolerance, "x: \(a.x) vs \(b.x)", sourceLocation: sourceLocation)
    #expect(abs(a.y - b.y) < tolerance, "y: \(a.y) vs \(b.y)", sourceLocation: sourceLocation)
    #expect(abs(a.width - b.width) < tolerance, "width: \(a.width) vs \(b.width)", sourceLocation: sourceLocation)
    #expect(abs(a.height - b.height) < tolerance, "height: \(a.height) vs \(b.height)", sourceLocation: sourceLocation)
}

@Suite struct TextContourTests {
    @Test func plainWordMatchesDrawListFillContoursAndOIncludesCounter() {
        let style = TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 96)

        // "O" has an outer contour and an inner counter = 2 contours.
        let oText = SampledText(document: TextDocument(text: "O", style: style))
        let oContours = VectorContents.contours(text: oText)
        let oFills = fillContours(VectorContents.drawList(text: oText))
        #expect(oContours.contours.count == 2)
        #expect(oContours.contours == oFills)
        expectBoundsClose(oContours.bounds, VectorContents.bounds(text: oText))

        // Multi-letter word matches draw list fills contour-for-contour and in bounds.
        let word = SampledText(document: TextDocument(text: "Phasma", style: style))
        let contours = VectorContents.contours(text: word)
        let expected = fillContours(VectorContents.drawList(text: word))
        #expect(!contours.isEmpty)
        #expect(contours.contours.count == expected.count)
        #expect(contours.contours == expected)
        expectBoundsClose(contours.bounds, VectorContents.bounds(text: word))
    }

    @Test func contoursFollowAnimatorsIncludingRotationEmTravelGroupPivotsAndSpacing() {
        let doc = TextDocument(text: "Two words\nNext line", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))

        var wordAnimator = SampledTextAnimator(selectors: [], values: [
            "rotation": .number(35),
            "positionEm": .vec2(Vec2(0.25, -0.5)),
            "scale": .vec2(Vec2(120, 85)),
            "skew": .number(12),
            "skewAxis": .number(20),
            "tracking": .number(80),
            "lineSpacing": .vec2(Vec2(0, 18)),
        ])
        wordAnimator.groupingID = TextAnimatorGrouping.word

        let ramp = SampledTextAnimator.Selector(unit: .characters, shape: .rampUp, randomizeOrder: false, values: [:])
        let charAnimator = SampledTextAnimator(selectors: [ramp], values: [
            "rotation": .number(-20),
            "position": .vec2(Vec2(15, 25)),
        ])

        let sampled = SampledText(document: doc, animators: [wordAnimator, charAnimator])
        let contours = VectorContents.contours(text: sampled)
        let drawList = VectorContents.drawList(text: sampled)
        let expected = fillContours(drawList)

        #expect(!contours.isEmpty)
        #expect(contours.contours.count == expected.count)
        #expect(contours.contours == expected)
        expectBoundsClose(contours.bounds, drawList.bounds)

        // Confirm the animated contours actually moved away from the rest pose.
        let restContours = VectorContents.contours(text: SampledText(document: doc))
        #expect(contours != restContours)
    }

    @Test func contoursFollowTextOnAPathAndDropOffPathGlyphs() {
        let doc = TextDocument(text: "ARC TEXT", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 64))
        let curve = BezierPath(vertices: [
            PathVertex(Vec2(0, 200), outTangent: Vec2(120, -160)),
            PathVertex(Vec2(400, 200), inTangent: Vec2(-120, -160)),
        ], isClosed: false)
        let pathOptions = SampledTextPath(path: curve, firstMargin: 20, lastMargin: 0, perpendicular: true, reversed: false, forceAlignment: false)
        let onPath = SampledText(document: doc, animators: [], pathOptions: pathOptions)

        let contours = VectorContents.contours(text: onPath)
        let drawList = VectorContents.drawList(text: onPath)
        #expect(!contours.isEmpty)
        #expect(contours.contours == fillContours(drawList))
        expectBoundsClose(contours.bounds, drawList.bounds)

        // Short open path clips trailing glyphs (opacity forced to 0); contours must omit them too.
        let shortLine = BezierPath(vertices: [PathVertex(Vec2(0, 0)), PathVertex(Vec2(90, 0))], isClosed: false)
        let shortPath = SampledText(document: doc, animators: [], pathOptions: SampledTextPath(path: shortLine))
        let clippedContours = VectorContents.contours(text: shortPath)
        let clippedFills = fillContours(VectorContents.drawList(text: shortPath))
        #expect(clippedContours.contours == clippedFills)
        #expect(clippedContours.contours.count < contours.contours.count)
    }

    @Test func hiddenGlyphsAndColorGlyphsAreOmitted() {
        let doc = TextDocument(text: "ABCD", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))

        // All glyphs hidden -> empty path.
        let hideAll = SampledTextAnimator(selectors: [], values: ["opacity": .number(0)])
        #expect(VectorContents.contours(text: SampledText(document: doc, animators: [hideAll])).isEmpty)

        // First half hidden via range selector -> only remaining glyphs appear, matching draw list.
        let halfRange = SampledTextAnimator.Selector(unit: .characters, shape: .square, randomizeOrder: false, values: [
            "start": .number(0), "end": .number(50), "offset": .number(0), "amount": .number(100),
        ])
        let hideHalf = SampledTextAnimator(selectors: [halfRange], values: ["opacity": .number(0)])
        let partial = SampledText(document: doc, animators: [hideHalf])
        let partialContours = VectorContents.contours(text: partial)
        let partialFills = fillContours(VectorContents.drawList(text: partial))
        #expect(!partialContours.isEmpty)
        #expect(partialContours.contours == partialFills)
        #expect(partialContours.contours.count < VectorContents.contours(text: SampledText(document: doc)).contours.count)

        // Color emoji glyph is omitted while surrounding monochrome glyphs keep their contours.
        let emojiDoc = TextDocument(text: "A😀B", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))
        let abOnlyDoc = TextDocument(text: "AB", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))
        let emojiContours = VectorContents.contours(text: SampledText(document: emojiDoc))
        let abContours = VectorContents.contours(text: SampledText(document: abOnlyDoc))
        #expect(emojiContours.contours.count == abContours.contours.count)
    }

    @Test func rtlTextEmitsContoursInReadingOrder() throws {
        let doc = TextDocument(text: "שלום", style: TextStyle(fontName: "ArialHebrew", fontSize: 72))
        let layout = TextLayout(doc)
        let ink = layout.glyphs.filter { !$0.outline.isEmpty && !$0.isColorBitmap }
        guard ink.count >= 2 else { return }

        let contours = VectorContents.contours(text: SampledText(document: doc))
        let expectedReadingOrder = ink.sorted { ($0.line, $0.range.lowerBound) < ($1.line, $1.range.lowerBound) }
            .flatMap { glyph in glyph.outline.contours.filter { $0.segmentCount > 0 } }
        #expect(contours.contours == expectedReadingOrder)
    }

    @Test func strokedOpenShapePathYieldsCentreLineNotExpandedStrokeOutline() {
        let line = BezierPath(vertices: [PathVertex(x: 10, y: 20), PathVertex(x: 110, y: 20)], isClosed: false)
        let items = [
            contourShape(.path, ["path": .path(line)]),
            contourShape(.stroke, ["width": .number(16), "color": .color(.white)]),
        ]
        let contours = VectorContents.contours(shapes: items, at: .zero)
        #expect(contours.contours.count == 1)
        #expect(!contours.contours[0].isClosed)
        #expect(contours.contours[0].vertices.map(\.point) == [Vec2(10, 20), Vec2(110, 20)])
        expectBoundsClose(contours.bounds, Rect(x: 10, y: 20, width: 100, height: 0))

        // Contrast with drawList, which expands the stroke into a closed 16px-tall outline.
        let drawnBounds = VectorContents.drawList(shapes: items, at: .zero).bounds
        #expect(drawnBounds.height == 16)
    }

    @Test func trimmedRepeatedGroupedAndModifiedShapesProduceExpectedContours() {
        // Trimmed open path yields only the trimmed segment.
        let line = BezierPath(vertices: [PathVertex(x: 0, y: 0), PathVertex(x: 100, y: 0)], isClosed: false)
        let trimmed = VectorContents.contours(shapes: [
            contourShape(.path, ["path": .path(line)]),
            contourShape(.trimPaths, ["start": .number(25), "end": .number(75)]),
            contourShape(.stroke, ["width": .number(10)]),
        ], at: .zero)
        #expect(trimmed.contours.count == 1)
        #expect(!trimmed.contours[0].isClosed)
        expectBoundsClose(trimmed.bounds, Rect(x: 25, y: 0, width: 50, height: 0), tolerance: 1e-4)

        // Repeater yields all visible copies with their transforms.
        let repeated = VectorContents.contours(shapes: [
            contourShape(.rectangle, ["size": .vec2(Vec2(10, 20))]),
            contourShape(.repeater, [
                "copies": .number(4),
                "position": .vec2(Vec2(30, 0)),
                "startOpacity": .number(100),
                "endOpacity": .number(100),
            ]),
            contourShape(.fill),
        ], at: .zero)
        #expect(repeated.contours.count == 4)
        let centersX = repeated.contours.map { BezierPath(contours: [$0]).bounds.center.x }
        #expect(centersX == [0, 30, 60, 90])

        // Nested group transform + 0-opacity group omission.
        let grouped = VectorContents.contours(shapes: [
            contourShape(.group, ["position": .vec2(Vec2(50, 25)), "scale": .vec2(Vec2(200, 100))], items: [
                contourShape(.rectangle, ["size": .vec2(Vec2(20, 10))]),
                contourShape(.fill),
            ]),
            contourShape(.group, ["opacity": .number(0)], items: [
                contourShape(.rectangle, ["size": .vec2(Vec2(100, 100))]),
                contourShape(.fill),
            ]),
        ], at: .zero)
        #expect(grouped.contours.count == 1)
        expectBoundsClose(grouped.bounds, Rect(x: 30, y: 20, width: 40, height: 10))

        // Wiggle Paths respects layerTime.
        let wiggledItems = [
            contourShape(.rectangle, ["size": .vec2(Vec2(40, 40))]),
            contourShape(.wigglePaths, ["size": .number(12), "wigglesPerSecond": .number(2)]),
            contourShape(.stroke),
        ]
        let wiggle0 = VectorContents.contours(shapes: wiggledItems, at: .zero)
        let wiggleLater = VectorContents.contours(shapes: wiggledItems, at: MediaTime(seconds: 0.25))
        #expect(!wiggle0.isEmpty)
        #expect(wiggle0 != wiggleLater)

        // Merge Paths (subtract) modifies contours before paint.
        let merged = VectorContents.contours(shapes: [
            contourShape(.rectangle, ["size": .vec2(Vec2(10, 10))]),
            contourShape(.rectangle, ["size": .vec2(Vec2(20, 20))]),
            contourShape(.mergePaths, ["mode": .choice(2)]),
            contourShape(.fill),
        ], at: .zero)
        #expect(!merged.contains(.zero))
        #expect(merged.contains(Vec2(8, 8)))
    }
}
