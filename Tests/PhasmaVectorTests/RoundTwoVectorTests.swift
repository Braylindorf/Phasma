import CoreGraphics
import Foundation
import PhasmaCore
import PhasmaVector
import Testing

@Suite struct RoundTwoVectorTests {
    @Test func emojiHaveColorPixelsDensityBoundsAndUTF16Carets() throws {
        let document = TextDocument(text: "Launch 🚀 day", style: TextStyle(fontSize: 48))
        let layout = TextLayout(document)
        let colorGlyph = layout.glyphs.first { $0.isColorBitmap }
        let glyph = try #require(colorGlyph)
        #expect(glyph.range == 7..<9)
        let before = layout.caretRect(at: 7), after = layout.caretRect(at: 9)
        #expect(layout.index(at: Vec2(before.x, before.y)) == 7)
        #expect(layout.index(at: Vec2(after.x, after.y)) == 9)
        #expect(layout.caretRect(at: 8) == before)

        func bitmap(_ node: DrawNode) -> DrawImage? {
            if case .image(let image) = node { return image }
            return nil
        }
        let normal = VectorContents.drawList(text: SampledText(document: document))
        let high = VectorContents.drawList(text: SampledText(document: document), rasterDensity: 2)
        let lowImage = try #require(normal.nodes.compactMap(bitmap).first)
        let image = try #require(high.nodes.compactMap(bitmap).first)
        let warm = VectorContents.drawList(text: SampledText(document: document), rasterDensity: 2)
        #expect(warm.nodes.compactMap(bitmap).first?.image === image.image)
        #expect(image.image.width >= lowImage.image.width * 2 - 1)
        #expect(image.rect == lowImage.rect && normal.bounds == high.bounds)
        #expect(high.bounds.contains(image.rect.center))
        let data = try #require(image.image.dataProvider?.data)
        let bytes = try #require(CFDataGetBytePtr(data))
        let colors = (0..<image.image.height).reduce(0) { count, row in
            count + (0..<image.image.width).count { column in
                let i = row * image.image.bytesPerRow + column * 4
                return bytes[i + 3] > 0 && (bytes[i] != bytes[i + 1] || bytes[i + 1] != bytes[i + 2])
            }
        }
        #expect(colors > 30)
    }

    @Test func blurAndPlacementApplyToVectorAndBitmapGlyphs() throws {
        let text = TextDocument(text: "A🚀", style: TextStyle(fontSize: 40))
        let base = VectorContents.drawList(text: SampledText(document: text))
        let animation = SampledTextAnimator(selectors: [], values: [
            "position": .vec2(Vec2(20, 4)), "rotation": .number(12), "scale": .vec2(Vec2(125, 90)),
            "opacity": .number(50), "blur": .vec2(Vec2(2, 6)),
        ])
        let animated = VectorContents.drawList(text: SampledText(document: text, animators: [animation]))
        #expect(animated.nodes.count == 2)
        var bitmap: DrawImage?
        for node in animated.nodes {
            guard case .blurred(let radius, let children) = node else {
                Issue.record("Expected one blurred group per character."); continue
            }
            #expect(radius == Vec2(2, 6) && children.count == 1)
            if case .image(let image)? = children.first { bitmap = image }
        }
        let image = try #require(bitmap)
        #expect(image.opacity == 0.5)
        let transform = image.transform.affine2D
        #expect(abs(transform.b - sin(12 * .pi / 180) * 1.25) < 1e-9)
        #expect(abs(hypot(transform.a, transform.b) - 1.25) < 1e-9)
        #expect(animated.bounds.height > base.bounds.height + 20)
    }

    @Test func textOnAPathTurnsOrStaysUprightWithMarginsAndReverse() throws {
        let text = TextDocument(text: "H", style: TextStyle(fontSize: 30))
        let path = BezierPath(vertices: [PathVertex(x: 20, y: 0), PathVertex(x: 20, y: 200)], isClosed: false)
        let base = VectorContents.drawList(text: SampledText(document: text))
        let glyph = try #require(TextLayout(text).glyphs.first)
        let center = glyph.origin.x + glyph.advance / 2
        let upright = VectorContents.drawList(text: SampledText(document: text,
            pathOptions: SampledTextPath(path: path, firstMargin: 40, perpendicular: false)))
        #expect(abs(upright.bounds.x - (20 - center + base.bounds.x)) < 1e-8)
        #expect(abs(upright.bounds.y - (40 + center + base.bounds.y)) < 1e-8)
        let turned = VectorContents.drawList(text: SampledText(document: text,
            pathOptions: SampledTextPath(path: path, firstMargin: 40)))
        #expect(abs(turned.bounds.width - upright.bounds.height) < 1e-8)
        let reversed = VectorContents.drawList(text: SampledText(document: text,
            pathOptions: SampledTextPath(path: path, firstMargin: 40, perpendicular: false, reversed: true)))
        #expect(abs(reversed.bounds.y - (160 - center + base.bounds.y)) < 1e-8)
        var right = text
        right.justification = .right
        let rightMargin = VectorContents.drawList(text: SampledText(document: right,
            pathOptions: SampledTextPath(path: path, firstMargin: 90, lastMargin: 20, perpendicular: false)))
        #expect(abs(rightMargin.bounds.y - (180 - center + base.bounds.y)) < 1e-8)
        #expect(ContentKey(of: SampledText(document: text)) != ContentKey(of: SampledText(document: text,
            pathOptions: SampledTextPath(path: path))))
    }

    @Test func forceAlignmentUsesDistanceAlongUnequalSegments() throws {
        let text = TextDocument(text: "H H", style: TextStyle(fontSize: 30))
        let path = BezierPath(vertices: [PathVertex(x: 0, y: 0), PathVertex(x: 100, y: 0),
                                        PathVertex(x: 100, y: 200)], isClosed: false)
        let placed = VectorContents.drawList(text: SampledText(document: text,
            pathOptions: SampledTextPath(path: path, firstMargin: 30, lastMargin: 50,
                                         perpendicular: false, forceAlignment: true))).flattenedFills
        #expect(placed.count == 2)
        let first = try #require(placed.first).path.bounds
        let last = try #require(placed.last).path.bounds
        #expect(abs(last.x - first.x - 70) < 1e-8)
        #expect(abs(last.y - first.y - 150) < 1e-8)
    }

    @Test func radialGradientAxesFollowSkewAndCanBecomeCircularAgain() throws {
        let items = [shape(.ellipse), shape(.gradientFill, ["type": .choice(1), "endPoint": .vec2(Vec2(20, 0))])]
        let nested = shape(.group, ["scale": .vec2(Vec2(200, 100)), "skew": .number(45)], items: items)
        let fill = try #require(VectorContents.drawList(shapes: [nested]).flattenedFills.first)
        guard case .ellipticalGradient(_, let center, let x, let y) = fill.paint else {
            Issue.record("Expected an affine ellipse."); return
        }
        #expect(center == .zero)
        #expect(x == Vec2(40, 0))
        #expect(abs(abs(y.x) - 20) < 1e-8 && y.y == 20)
        let scaled = shape(.group, ["scale": .vec2(Vec2(200, 100))], items: items)
        let inverse = shape(.group, ["scale": .vec2(Vec2(50, 100))], items: [scaled])
        let circular = try #require(VectorContents.drawList(shapes: [inverse]).flattenedFills.first)
        guard case .radialGradient(_, _, let radius) = circular.paint else {
            Issue.record("Expected a circle after inverse scales."); return
        }
        #expect(radius == 20)
    }

    @Test func fractionalStarIsContinuousAcrossWholePointCounts() throws {
        let angles = [4.0, 5.0]
        for points in angles {
            let whole = BezierPath.polystar(points: points, outerRadius: 40, innerRadius: 20)
            for delta in [-0.00001, 0.00001] {
                let nearby = BezierPath.polystar(points: points + delta, outerRadius: 40, innerRadius: 20)
                let expected = try #require(whole.contours.first).vertices
                let actual = try #require(nearby.contours.first).vertices
                for vertex in expected {
                    #expect(actual.contains { hypot($0.point.x - vertex.point.x, $0.point.y - vertex.point.y) < 0.001 })
                }
            }
        }
    }

    @Test func repeaterBeforePaintProducesACompoundFillAndPuckerMovesTipsOutward() throws {
        let rectangle = shape(.rectangle, ["size": .vec2(Vec2(40, 30))])
        let repeatTwo = shape(.repeater, ["copies": .number(2), "position": .vec2(Vec2(20, 0))])
        let fill = shape(.fill, ["fillRule": .choice(1)])
        let repeated = VectorContents.drawList(shapes: [rectangle, repeatTwo, fill]).flattenedFills
        let compound = try #require(repeated.first)
        #expect(repeated.count == 1 && compound.path.contours.count == 2)
        #expect(!compound.path.contains(Vec2(10, 0), fillRule: .evenOdd))
        let pucker = shape(.puckerBloat, ["amount": .number(-30)])
        let original = VectorContents.drawList(shapes: [rectangle, fill]).bounds
        let result = VectorContents.drawList(shapes: [rectangle, pucker, fill]).bounds
        #expect(result.width > original.width)
        #expect(result.height > original.height)
    }

    @Test func positiveAndNegativeSelectorEaseBendTheSelectedEndInOppositeDirections() {
        func value(_ id: String, _ ease: Double, index: Int) -> Double {
            SampledTextAnimator.Selector(unit: .characters, shape: .rampUp, randomizeOrder: false,
                                         values: [id: .number(ease)]).weight(at: index, count: 10)
        }
        #expect(value("easeHigh", 100, index: 8) > 0.85)
        #expect(value("easeHigh", -100, index: 8) < 0.85)
        #expect(value("easeLow", 100, index: 1) < 0.15)
        #expect(value("easeLow", -100, index: 1) > 0.15)
    }
}
