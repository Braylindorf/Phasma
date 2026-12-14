// OWNER: lead (contract). These pin what the Vector contracts mean. Don't edit; if one is wrong, say so
// in your report.
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaVector

private func close(_ a: Double, _ b: Double, _ tolerance: Double = 1e-3) -> Bool { abs(a - b) <= tolerance }

@Suite struct PathContract {
    @Test func boundsAreOfTheCurveNotItsHandles() {
        let ellipse = BezierPath.ellipse(in: Rect(x: 10, y: 20, width: 100, height: 50))
        let bounds = ellipse.bounds
        #expect(close(bounds.x, 10) && close(bounds.y, 20) && close(bounds.width, 100) && close(bounds.height, 50))
        #expect(BezierPath.empty.bounds == .zero)
    }

    @Test func containmentFollowsTheFillRule() {
        var ring = BezierPath.rectangle(Rect(x: 0, y: 0, width: 100, height: 100))
        ring.contours += BezierPath.rectangle(Rect(x: 25, y: 25, width: 50, height: 50)).contours
        #expect(ring.contains(Vec2(10, 10)))
        #expect(ring.contains(Vec2(50, 50), fillRule: .nonZero))   // both contours wind the same way
        #expect(!ring.contains(Vec2(50, 50), fillRule: .evenOdd))
        #expect(!ring.contains(Vec2(150, 50)))
    }

    @Test func lengthOfKnownShapes() {
        #expect(close(BezierPath.rectangle(Rect(x: 0, y: 0, width: 30, height: 10)).length, 80, 0.01))
        // A circle of radius 50 drawn with four cubics is within 0.03% of 2πr.
        #expect(close(BezierPath.ellipse(in: Rect(x: 0, y: 0, width: 100, height: 100)).length, 2 * .pi * 50, 0.2))
        #expect(close(BezierPath(vertices: [PathVertex(x: 0, y: 0), PathVertex(x: 3, y: 4)], isClosed: false).length, 5, 1e-6))
    }

    @Test func flatteningStaysWithinTolerance() {
        let circle = BezierPath.ellipse(in: Rect(x: -50, y: -50, width: 100, height: 100))
        let points = circle.flattened(tolerance: 0.1)[0]
        #expect(points.count >= 16)
        for point in points { #expect(abs((point.x * point.x + point.y * point.y).squareRoot() - 50) < 0.15) }
        let square = BezierPath.rectangle(Rect(x: 0, y: 0, width: 10, height: 10)).flattened()[0]
        #expect(square == [Vec2(0, 0), Vec2(10, 0), Vec2(10, 10), Vec2(0, 10)])
    }

    @Test func aStrokeIsAnOutlineHalfItsWidthEitherSide() {
        let line = BezierPath(vertices: [PathVertex(x: 0, y: 0), PathVertex(x: 100, y: 0)], isClosed: false)
        let outline = line.stroked(width: 10, cap: .butt)
        let bounds = outline.bounds
        #expect(close(bounds.x, 0) && close(bounds.width, 100) && close(bounds.y, -5) && close(bounds.height, 10))
        #expect(outline.contains(Vec2(50, 4)) && !outline.contains(Vec2(50, 6)))
        #expect(close(line.stroked(width: 10, cap: .square).bounds.width, 110))
        #expect(line.stroked(width: 0).isEmpty)
        let dashed = line.stroked(width: 2, dashes: [10, 10])
        #expect(dashed.contains(Vec2(5, 0)) && !dashed.contains(Vec2(15, 0)))
    }

    @Test func transformsAndCoreGraphicsRoundTrip() {
        let path = BezierPath.ellipse(in: Rect(x: 0, y: 0, width: 10, height: 10))
        let moved = path.transformed(by: .translation(Vec3(5, 7, 0)) * .scale(Vec3(2, 2, 1)))
        #expect(close(moved.bounds.x, 5) && close(moved.bounds.y, 7) && close(moved.bounds.width, 20))
        let back = BezierPath(cgPath: path.cgPath)
        #expect(back.contours.count == 1 && back.contours[0].vertices.count == 4 && back.contours[0].isClosed)
        #expect(close(back.bounds.width, 10) && close(back.bounds.height, 10))
    }
}

@Suite struct ShapeContract {
    private func sampled(_ item: ShapeItem) -> SampledShapeItem {
        var values: [String: PropertyValue] = [:]
        for spec in item.type.specs { values[spec.id] = (item.properties[spec.id] ?? spec.makeProperty()).base }
        return SampledShapeItem(id: item.id, type: item.type, values: values, items: item.items.filter(\.isEnabled).map(sampled))
    }

    @Test func aFilledRectangleGroupDrawsOneFillWhereItShould() {
        var rectangle = ShapeItem(type: .rectangle)
        rectangle.properties["size"] = .vec2(40, 20)
        rectangle.properties["position"] = .vec2(10, 0)
        var group = ShapeLayerData.simple(rectangle, fill: RGBAColor(red: 1, green: 0, blue: 0)).contents[0]
        group.properties["position"] = .vec2(100, 50)
        group.properties["opacity"] = .number(50)
        let list = VectorContents.drawList(shapes: [sampled(group)])
        let fills = list.flattenedFills
        #expect(fills.count == 1)
        #expect(fills[0].paint == .solid(RGBAColor(red: 1, green: 0, blue: 0)))
        #expect(close(fills[0].opacity, 0.5))
        // The rectangle is centred on its position (10, 0), inside a group moved to (100, 50).
        let bounds = fills[0].path.bounds
        #expect(close(bounds.x, 90) && close(bounds.y, 40) && close(bounds.width, 40) && close(bounds.height, 20))
        #expect(close(list.bounds.x, 90) && close(list.bounds.width, 40))
        #expect(VectorContents.bounds(shapes: [sampled(group)]) == list.bounds)
    }

    @Test func aPaintReachesThePathsAboveItAndTheBottomItemDrawsFirst() {
        var top = ShapeItem(type: .ellipse)
        top.properties["size"] = .vec2(10, 10)
        var bottom = ShapeItem(type: .rectangle)
        bottom.properties["size"] = .vec2(30, 30)
        var red = ShapeItem(type: .fill)
        red.properties["color"] = .color(RGBAColor(red: 1, green: 0, blue: 0))
        var blue = ShapeItem(type: .fill)
        blue.properties["color"] = .color(RGBAColor(red: 0, green: 0, blue: 1))
        // Listed top first: ellipse, red fill, rectangle, blue fill. Red paints the ellipse only;
        // blue paints both; blue is drawn first (it is further down).
        let group = ShapeItem(type: .group, items: [top, red, bottom, blue])
        let fills = VectorContents.drawList(shapes: [sampled(group)]).flattenedFills
        #expect(fills.count == 2)
        #expect(fills[0].paint == .solid(RGBAColor(red: 0, green: 0, blue: 1)) && fills[0].path.contours.count == 2)
        #expect(fills[1].paint == .solid(RGBAColor(red: 1, green: 0, blue: 0)) && fills[1].path.contours.count == 1)
    }

    @Test func aStrokeArrivesAsAnOutline() {
        var ellipse = ShapeItem(type: .ellipse)
        ellipse.properties["size"] = .vec2(100, 100)
        let group = ShapeLayerData.simple(ellipse, fill: nil, stroke: .white, strokeWidth: 10).contents[0]
        let list = VectorContents.drawList(shapes: [sampled(group)])
        #expect(list.flattenedFills.count == 1)
        #expect(close(list.bounds.width, 110, 0.5) && close(list.bounds.x, -55, 0.5))
        #expect(!list.flattenedFills[0].path.contains(Vec2(0, 0), fillRule: .evenOdd)) // hollow
    }
}

@Suite struct TextContract {
    @Test func pointTextIsLaidOutFromItsOrigin() {
        let layout = TextLayout(TextDocument(text: "AB", style: TextStyle(fontName: "Helvetica", fontSize: 100)))
        #expect(layout.glyphs.count == 2 && layout.lines.count == 1)
        #expect(layout.glyphs[0].range == 0..<1 && layout.glyphs[1].range == 1..<2)
        #expect(layout.lines[0].baseline == 0)                    // the first baseline is y = 0
        #expect(close(layout.glyphs[0].origin.x, 0))
        #expect(layout.glyphs[1].origin.x > 50)
        // Glyphs sit above the baseline: y is negative (y is down).
        let box = layout.glyphs[0].outline.bounds
        #expect(box.minY < -60 && box.maxY <= 1)
        #expect(layout.bounds.width > 100)
    }

    @Test func justificationAndLines() {
        let centred = TextLayout(TextDocument(text: "AB\nABAB", style: TextStyle(fontName: "Helvetica", fontSize: 50), justification: .center))
        #expect(centred.lines.count == 2)
        #expect(close(centred.lines[0].minX + centred.lines[0].maxX, 0, 0.01))
        #expect(centred.lines[1].baseline > centred.lines[0].baseline)
        #expect(centred.lines[1].range == 3..<7)
        #expect(centred.glyphs.last?.range == 6..<7)
        let boxed = TextLayout(TextDocument(text: "one two three four five", style: TextStyle(fontName: "Helvetica", fontSize: 40), boxSize: Vec2(200, 400)))
        #expect(boxed.lines.count > 1)
        #expect(boxed.lines.allSatisfy { $0.maxX <= 200.5 && $0.minX >= -0.5 })
        #expect(boxed.lines[0].baseline > 0) // box text starts at the box's top
    }

    @Test func textDrawsFillsInItsColour() {
        let document = TextDocument(text: "Hi", style: TextStyle(fontName: "Helvetica", fontSize: 80, fillColor: RGBAColor(red: 0, green: 1, blue: 0)))
        let list = VectorContents.drawList(text: SampledText(document: document))
        #expect(list.flattenedFills.count == 2)
        #expect(list.flattenedFills.allSatisfy { $0.paint == .solid(RGBAColor(red: 0, green: 1, blue: 0)) })
        #expect(!list.bounds.isEmpty)
        #expect(VectorContents.drawList(text: SampledText(document: TextDocument(text: ""))).isEmpty)
    }
}
