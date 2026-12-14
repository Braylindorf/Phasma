import Foundation
import PhasmaCore

extension BezierPath {
    /// Shape-layer rectangle, clockwise from the top-right. The Core rectangle starts at top-left.
    public static func shapeRectangle(_ rect: Rect, radius: Double = 0) -> BezierPath {
        guard rect.width > 0, rect.height > 0 else { return .empty }
        let r = min(max(radius, 0), min(rect.width, rect.height) * 0.5)
        let x = rect.minX, y = rect.minY, x1 = rect.maxX, y1 = rect.maxY
        if !(r > 0) {
            return BezierPath(vertices: [PathVertex(x: x1, y: y), PathVertex(x: x1, y: y1),
                                         PathVertex(x: x, y: y1), PathVertex(x: x, y: y)])
        }
        let k = r * 0.5522847498307936
        return BezierPath(vertices: [
            PathVertex(Vec2(x1, y + r), inTangent: Vec2(0, -k)),
            PathVertex(Vec2(x1, y1 - r), outTangent: Vec2(0, k)),
            PathVertex(Vec2(x1 - r, y1), inTangent: Vec2(k, 0)),
            PathVertex(Vec2(x + r, y1), outTangent: Vec2(-k, 0)),
            PathVertex(Vec2(x, y1 - r), inTangent: Vec2(0, k)),
            PathVertex(Vec2(x, y + r), outTangent: Vec2(0, -k)),
            PathVertex(Vec2(x + r, y), inTangent: Vec2(-k, 0)),
            PathVertex(Vec2(x1 - r, y), outTangent: Vec2(k, 0)),
        ])
    }

    /// Clockwise star or polygon with radial vertices, starting at the top at zero rotation.
    /// A nil inner radius makes a polygon. Both roundness values are in percent.
    public static func polystar(points: Double, center: Vec2 = .zero, rotation: Double = 0,
                                outerRadius: Double, innerRadius: Double? = nil,
                                outerRoundness: Double = 0, innerRoundness: Double = 0) -> BezierPath {
        guard points.isFinite, outerRadius > 0, outerRadius.isFinite else { return .empty }
        let count = min(max(points, 3), 100)
        let step = 2 * Double.pi / count
        let start = (rotation - 90) * .pi / 180
        if let innerRadius {
            let full = Int(count.rounded(.down))
            let partial = count - Double(full)
            func vertex(angle: Double, radius: Double, roundness: Double,
                        incoming: Double = 1, outgoing: Double = 1) -> PathVertex {
                let radial = Vec2(cos(angle), sin(angle))
                let tangent = normal(radial) * (radius * roundness * 0.004785)
                return PathVertex(center + radial * radius, inTangent: -tangent * incoming, outTangent: tangent * outgoing)
            }
            var vertices = (0..<(2 * full)).map { i in
                let outer = i % 2 == 0
                return vertex(angle: start + Double(i) * step / 2, radius: outer ? outerRadius : innerRadius,
                              roundness: outer ? outerRoundness : innerRoundness,
                              outgoing: partial > 0 && i == 2 * full - 1 ? partial : 1)
            }
            if partial > 0 {
                // A new tip grows out of the final valley. As its width tends to zero the two
                // new vertices coalesce, keeping animated Points continuous at whole numbers.
                let valley = start + (Double(full) - 0.5) * step
                vertices.append(vertex(angle: valley + partial * step / 2, radius: innerRadius + (outerRadius - innerRadius) * partial,
                                       roundness: innerRoundness + (outerRoundness - innerRoundness) * partial, incoming: partial, outgoing: partial))
                vertices.append(vertex(angle: valley + partial * step, radius: innerRadius, roundness: innerRoundness,
                                       incoming: partial))
            }
            return BezierPath(vertices: vertices)
        }
        let sides = Int(count.rounded(.down))
        return BezierPath(vertices: (0..<sides).map { i in
            let angle = start + Double(i) * (2 * .pi / Double(sides))
            let radial = Vec2(cos(angle), sin(angle))
            let tangent = normal(radial) * (outerRadius * outerRoundness * 0.0025)
            return PathVertex(center + radial * outerRadius, inTangent: -tangent, outTangent: tangent)
        })
    }
}

extension SampledShapeItem {
    var primitive: BezierPath {
        switch type {
        case .path:
            return values["path"]?.path ?? .empty
        case .rectangle, .ellipse:
            let size = vec2("size"), center = vec2("position")
            guard size.x > 0 && size.y > 0 && size.x.isFinite && size.y.isFinite else { return .empty }
            let rect = Rect(x: center.x - size.x / 2, y: center.y - size.y / 2, width: size.x, height: size.y)
            return type == .ellipse ? .ellipse(in: rect) : .shapeRectangle(rect, radius: number("roundness"))
        case .polystar:
            return .polystar(points: number("points"), center: vec2("position"), rotation: number("rotation"),
                             outerRadius: number("outerRadius"), innerRadius: choice("type") == 0 ? number("innerRadius") : nil,
                             outerRoundness: number("outerRoundness"), innerRoundness: number("innerRoundness"))
        default:
            return .empty
        }
    }
}
