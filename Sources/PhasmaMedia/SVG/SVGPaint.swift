import CoreGraphics
import Foundation
import PhasmaCore

enum SVGInk {
    case solid(RGBAColor)
    case linear(Gradient, start: Vec2, end: Vec2)
    case radial(Gradient, center: Vec2, radius: Double, transform: CGAffineTransform)
}

struct SVGStroke {
    var width: Double
    var cap: Int
    var join: Int
    var miterLimit: Double
    var pattern: [Double]
    var offset: Double

    func outlined(_ path: CGPath) -> CGPath {
        let cap: CGLineCap = cap == 1 ? .round : cap == 2 ? .square : .butt
        let join: CGLineJoin = join == 1 ? .round : join == 2 ? .bevel : .miter
        return path.copy(strokingWithWidth: width, lineCap: cap, lineJoin: join, miterLimit: miterLimit)
    }

    var period: Double { pattern.reduce(0, +) }

    func dashCost(_ path: BezierPath) -> Int? {
        let period = self.period
        guard period > 0, period.isFinite else { return 0 }
        var estimate = 0.0
        for contour in path.contours {
            var length = 0.0
            for i in 0..<contour.segmentCount {
                let s = contour.segment(i)
                for v in [s.p1 - s.p0, s.p2 - s.p1, s.p3 - s.p2] { length += hypot(v.x, v.y) }
            }
            estimate += (ceil(length / period) + 1) * Double(pattern.count)
        }
        return estimate <= 25_000 ? Int(estimate) * 4 : nil
    }

    func dashed(_ path: BezierPath) -> BezierPath {
        let period = self.period
        let phase = offset.truncatingRemainder(dividingBy: period)
        return BezierPath(svgCGPath: path.svgCGPath.copy(dashingWithPhase: phase >= 0 ? phase : phase + period,
                                                        lengths: pattern.map { CGFloat($0) }))
    }

    static func read(_ style: SVGStyle, viewport: SVGViewport) throws -> Self? {
        let width = try svgLength(style["stroke-width"] ?? "1", relativeTo: viewport.diagonal)
        guard width >= 0, width <= 1e12 else { throw SVGSyntaxError.invalid }
        if width == 0 { return nil }
        let cap = ["butt": 0, "round": 1, "square": 2][style["stroke-linecap"] ?? "butt"]
        let join = ["miter": 0, "round": 1, "bevel": 2][style["stroke-linejoin"] ?? "miter"]
        let miter = Double(style["stroke-miterlimit"] ?? "4")
        guard let cap, let join, let miter, miter.isFinite, miter >= 1 else { throw SVGSyntaxError.invalid }
        var pattern: [Double] = []
        if let raw = style["stroke-dasharray"], raw != "none" {
            let parts = raw.split(whereSeparator: { $0.isWhitespace || $0 == "," })
            guard (1...128).contains(parts.count) else { throw SVGSyntaxError.limit }
            pattern = try parts.map { try svgLength(String($0), relativeTo: viewport.diagonal) }
            guard pattern.allSatisfy({ $0 >= 0 && $0 <= 1e12 }) else { throw SVGSyntaxError.invalid }
            if !pattern.contains(where: { $0 > 0 }) { pattern = [] }
            if !pattern.count.isMultiple(of: 2) { pattern += pattern }
        }
        let offset = try svgLength(style["stroke-dashoffset"] ?? "0", relativeTo: viewport.diagonal)
        return Self(width: width, cap: cap, join: join, miterLimit: miter, pattern: pattern, offset: offset)
    }
}

struct SVGBrush {
    let ink: SVGInk
    let opacity: Double
    var evenOdd = false
    var stroke: SVGStroke?

    var needsStrokeOutline: Bool {
        // Native miter limits stop at 100. Outlining preserves larger author-specified limits.
        (stroke?.miterLimit ?? 0) > 100
    }
}

struct SVGGradientDefinition {
    var kind: String
    var attributes: [String: String]
    var stopElements: [SVGElement] = []
    var stops: [GradientStop] = []

    // https://www.w3.org/TR/SVG2/pservers.html#Gradients
    func ink(bounds: CGRect, viewport: SVGViewport, warn: (String) -> Void) throws -> SVGInk? {
        guard let last = stops.last else { return nil }
        if stops.count == 1 { return .solid(last.color) }
        let userSpace = attributes["gradientUnits"] == "userSpaceOnUse"
        if let units = attributes["gradientUnits"], units != "userSpaceOnUse", units != "objectBoundingBox" {
            throw SVGSyntaxError.invalid
        }
        if !userSpace, bounds.isNull || bounds.width <= 0 || bounds.height <= 0 { return nil }
        if let spread = attributes["spreadMethod"], spread != "pad" {
            warn("gradient spread “\(spread.prefix(40))” was replaced with pad")
        }
        let units = userSpace ? CGAffineTransform.identity
            : CGAffineTransform(a: bounds.width, b: 0, c: 0, d: bounds.height, tx: bounds.minX, ty: bounds.minY)
        let transform = try units.composed(with: .svgTransform(attributes["gradientTransform"]))
        let space = userSpace ? viewport : SVGViewport(width: 1, height: 1)
        func coordinate(_ key: String, _ fallback: String, _ basis: Double) throws -> Double {
            let result = try svgLength(attributes[key] ?? fallback, relativeTo: basis)
            guard abs(result) <= 1e12 else { throw SVGSyntaxError.invalid }
            return result
        }
        let gradient = Gradient(stops: stops)
        if kind == "linearGradient" {
            let start = try Vec2(coordinate("x1", "0%", space.width), coordinate("y1", "0%", space.height))
            let end = try Vec2(coordinate("x2", "100%", space.width), coordinate("y2", "0%", space.height))
            if start == end { return .solid(last.color) }
            guard let points = svgLinearGradient(start, end, mappedBy: transform) else { throw SVGSyntaxError.invalid }
            return .linear(gradient, start: points.start, end: points.end)
        }
        let center = try Vec2(coordinate("cx", "50%", space.width), coordinate("cy", "50%", space.height))
        let radius = try coordinate("r", "50%", space.diagonal)
        guard radius >= 0 else { throw SVGSyntaxError.invalid }
        if radius == 0 { return .solid(last.color) }
        let fx = try coordinate("fx", attributes["cx"] ?? "50%", space.width)
        let fy = try coordinate("fy", attributes["cy"] ?? "50%", space.height)
        let fr = try coordinate("fr", "0%", space.diagonal)
        if Vec2(fx, fy) != center || fr != 0 { warn("an off-center focal point or focal radius was left out") }
        guard transform.svgFinite, transform.svgDeterminant.isFinite, transform.svgDeterminant != 0 else {
            throw SVGSyntaxError.invalid
        }
        if let scale = transform.svgUniformScale {
            return .radial(gradient, center: transform.svgPoint(center), radius: radius * scale, transform: .identity)
        }
        return .radial(gradient, center: center, radius: radius, transform: transform)
    }
}

extension CGAffineTransform {
    var svgUniformScale: Double? {
        let x = hypot(a, b), y = hypot(c, d)
        guard x > 0, x.isFinite, abs(x - y) <= x * 1e-12,
              abs(a / x * (c / y) + b / x * (d / y)) <= 1e-12 else { return nil }
        return x
    }
}

// A linear gradient's vector is normal to its constant-color lines. Under an affine map the
// normal transforms by the inverse transpose, including under an objectBoundingBox stretch.
func svgLinearGradient(_ start: Vec2, _ end: Vec2, mappedBy transform: CGAffineTransform)
    -> (start: Vec2, end: Vec2)? {
    if transform.isIdentity { return (start, end) }
    guard transform.svgDeterminant.isFinite, transform.svgDeterminant != 0 else { return nil }
    let inverse = transform.inverted()
    let delta = end - start
    let axis = Vec2(inverse.a * delta.x + inverse.b * delta.y, inverse.c * delta.x + inverse.d * delta.y)
    let magnitude = hypot(axis.x, axis.y), length = hypot(delta.x, delta.y)
    guard magnitude > 0, magnitude.isFinite else { return nil }
    let origin = transform.svgPoint(start)
    let destination = origin + (axis / magnitude) * (length / magnitude * length)
    guard [origin.x, origin.y, destination.x, destination.y].allSatisfy({ $0.isFinite && abs($0) <= 1e12 })
    else { return nil }
    return (origin, destination)
}

func svgReference(_ value: String) -> (target: String, fallback: String)? {
    guard value.lowercased().hasPrefix("url("), let end = value.firstIndex(of: ")") else { return nil }
    var target = value[value.index(value.startIndex, offsetBy: 4)..<end].svgTrimmed
    if target.count >= 2, let first = target.first, (first == "\"" || first == "'"), target.last == first {
        target = String(target.dropFirst().dropLast()).svgTrimmed
    }
    return (target, value[value.index(after: end)...].svgTrimmed)
}
