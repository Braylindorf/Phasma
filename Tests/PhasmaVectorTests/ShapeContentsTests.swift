import Foundation
import PhasmaCore
import Testing
@testable import PhasmaVector

@Suite struct ShapeContentsTests {
    @Test func primitivesUseShapeLayerStartPointsAndRoundness() {
        let rect = Rect(x: 0, y: 0, width: 40, height: 20)
        let square = BezierPath.shapeRectangle(rect)
        let rounded = BezierPath.shapeRectangle(rect, radius: 4)
        #expect(square.contours[0].vertices[0].point == Vec2(40, 0))
        #expect(rounded.contours[0].vertices[0].point == Vec2(40, 4))
        #expect(rounded.bounds == rect)
        #expect(!rounded.contains(Vec2(0.5, 0.5)))
        let star = BezierPath.polystar(points: 5, outerRadius: 40, innerRadius: 20, outerRoundness: 40, innerRoundness: 20)
        #expect(star.vertexCount == 10)
        #expect(star.contours[0].vertices[0].point.y == -40)
        #expect(star.contours[0].vertices[0].outTangent.x > 0)
        #expect(BezierPath.polystar(points: 4, outerRadius: 40).vertexCount == 4)
        #expect(BezierPath.polystar(points: 4.5, outerRadius: 40, innerRadius: 20).vertexCount == 10)
    }

    @Test func lowerPaintReachesNestedPathsAndOuterGroupOpacityIsIsolated() throws {
        let gradient = Gradient(stops: [GradientStop(offset: 0, color: .white), GradientStop(offset: 1, color: .black)])
        let nested = shape(.group, ["position": .vec2(Vec2(30, 5)), "scale": .vec2(Vec2(200, 100))], items: [
            shape(.rectangle, ["size": .vec2(Vec2(20, 10))]),
            shape(.gradientStroke, ["startPoint": .vec2(Vec2(0, 0)), "endPoint": .vec2(Vec2(20, 10)), "colors": .gradient(gradient),
                                    "width": .number(4)]),
        ])
        let outer = shape(.group, ["opacity": .number(50)], items: [
            nested, shape(.fill, ["fillRule": .choice(1), "blendMode": .choice(1)]),
        ])
        let list = VectorContents.drawList(shapes: [outer])
        let node = try #require(list.nodes.first)
        guard case .group(let opacity, _, let children) = node else {
            Issue.record("Expected group opacity."); return
        }
        #expect(opacity == 0.5 && children.count == 2)
        let fills = list.flattenedFills
        #expect(fills[0].path.bounds == Rect(x: 10, y: 0, width: 40, height: 10))
        #expect(fills[0].fillRule == .evenOdd)
        #expect(fills[0].blendMode == BlendMode.allCases[1])
        #expect(fills[1].path.bounds == Rect(x: 6, y: -2, width: 48, height: 14))
        guard case .linearGradient(_, let start, let end) = fills[1].paint else {
            Issue.record("Expected gradient stroke."); return
        }
        #expect(start == Vec2(30, 5))
        #expect(end == Vec2(55, 30))
    }

    @Test func repeaterCopiesPriorPaintOrGeometryWithOrderAndOpacity() {
        let rectangle = shape(.rectangle, ["size": .vec2(Vec2(4, 8))])
        let fill = shape(.fill, ["color": .color(.white)])
        for above in [false, true] {
            let repeater = shape(.repeater, ["copies": .number(3), "offset": .number(1), "position": .vec2(Vec2(20, 10)),
                                            "scale": .vec2(Vec2(200, 100)), "startOpacity": .number(100), "endOpacity": .number(50),
                                            "composite": .choice(above ? 1 : 0)])
            for items in [[rectangle, fill, repeater], [rectangle, repeater, fill]] {
                let fills = VectorContents.drawList(shapes: items).flattenedFills
                #expect(fills.map { $0.path.bounds.center.x } == (above ? [20, 40, 60] : [60, 40, 20]))
                #expect(fills.map { $0.path.bounds.width } == (above ? [8, 16, 32] : [32, 16, 8]))
                #expect(fills.map(\.opacity) == (above ? [1, 0.75, 0.5] : [0.5, 0.75, 1]))
            }
        }
    }

    @Test func trimBeforeAndAfterStrokeFollowDifferentGeometry() {
        let line = BezierPath(vertices: [PathVertex(x: 0, y: 0), PathVertex(x: 40, y: 0)], isClosed: false)
        let path = shape(.path, ["path": .path(line)])
        let trim = shape(.trimPaths, ["end": .number(50)])
        let stroke = shape(.stroke, ["width": .number(8)])
        let first = VectorContents.drawList(shapes: [path, trim, stroke])
        let second = VectorContents.drawList(shapes: [path, stroke, trim])
        #expect(first.bounds == Rect(x: 0, y: -4, width: 20, height: 8))
        #expect(second.bounds.width == 40)
    }

    @Test func solidAlphaAndGradientStopAlphaAreAppliedOnce() throws {
        let rectangle = shape(.rectangle)
        let solid = RGBAColor(red: 0.7, green: 0.1, blue: 0.3, alpha: 0.4)
        let ramp = Gradient(stops: [GradientStop(offset: 0, color: solid), GradientStop(offset: 1, color: .white)])
        let stack = [rectangle, shape(.fill, ["opacity": .number(50), "color": .color(solid)]),
                     shape(.gradientFill, ["opacity": .number(50), "colors": .gradient(ramp), "type": .choice(1)])]
        let fills = VectorContents.drawList(shapes: stack).flattenedFills
        #expect(fills[1].opacity == 0.2)
        #expect(fills[1].paint == .solid(RGBAColor(red: solid.red, green: solid.green, blue: solid.blue)))
        #expect(fills[0].opacity == 0.5)
        #expect(fills[0].paint == .radialGradient(ramp, center: .zero, radius: 100))
    }

    @Test func mergeCrossesNestedCompositingBoundaries() throws {
        let top = shape(.group, ["opacity": .number(60)], items: [
            shape(.rectangle, ["size": .vec2(Vec2(20, 20))]),
            shape(.stroke, ["width": .number(2)]),
        ])
        let bottom = shape(.rectangle, ["size": .vec2(Vec2(20, 20)), "position": .vec2(Vec2(10, 0))])
        let stack = [top, bottom, shape(.mergePaths, ["mode": .choice(3)]), shape(.fill)]
        let fills = VectorContents.drawList(shapes: stack).flattenedFills
        #expect(fills.count == 2)
        let compound = try #require(fills.first)
        #expect(compound.path.bounds == Rect(x: 0, y: -10, width: 10, height: 20))
        #expect(compound.opacity == 1)
        #expect(fills.last?.opacity == 0.6)
    }

    @Test func wiggleUsesLayerClockAndMergeSubtractsFromBottomPath() throws {
        let top = shape(.rectangle, ["size": .vec2(Vec2(10, 10))])
        let bottom = shape(.rectangle, ["size": .vec2(Vec2(20, 20))])
        let items = [
            top, bottom, shape(.mergePaths, ["mode": .choice(2)]), shape(.fill),
        ]
        let outline = try #require(VectorContents.drawList(shapes: items).flattenedFills.first?.path)
        #expect(!outline.contains(.zero))
        #expect(outline.contains(Vec2(8, 8)))
        let wiggled = [bottom, shape(.wigglePaths), shape(.fill)]
        #expect(VectorContents.drawList(shapes: wiggled) == VectorContents.drawList(shapes: wiggled, at: .zero))
        let time = MediaTime(seconds: 0.25)
        #expect(VectorContents.drawList(shapes: wiggled) != VectorContents.drawList(shapes: wiggled, at: time))
        #expect(VectorContents.bounds(shapes: wiggled, at: time) == VectorContents.drawList(shapes: wiggled, at: time).bounds)
    }
}

func shape(_ type: ShapeItemType, _ overrides: [String: PropertyValue] = [:],
           items: [SampledShapeItem] = []) -> SampledShapeItem {
    let values = Dictionary(uniqueKeysWithValues: type.specs.map { ($0.id, overrides[$0.id] ?? $0.defaultValue) })
    return SampledShapeItem(id: UUID(), type: type, values: values, items: items)
}
