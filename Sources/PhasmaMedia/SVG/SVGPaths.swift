import CoreGraphics
import Foundation
import PhasmaCore

struct SVGPathBuilder {
    private var contours: [PathContour] = []
    private var vertices: [PathVertex] = []
    private(set) var current = Vec2.zero
    private(set) var count = 0

    mutating func move(to point: Vec2) {
        finishContour(closed: false)
        vertices.append(PathVertex(point))
        current = point
        count += 1
    }

    mutating func line(to point: Vec2) {
        continueContour()
        vertices.append(PathVertex(point))
        current = point
        count += 1
    }

    mutating func cubic(to point: Vec2, fromHandle: Vec2, toHandle: Vec2) {
        continueContour()
        vertices[vertices.count - 1].outTangent = fromHandle - current
        vertices.append(PathVertex(point, inTangent: toHandle - point))
        current = point
        count += 1
    }

    mutating func quadratic(to point: Vec2, control: Vec2) {
        cubic(to: point, fromHandle: current + (control - current) * (2.0 / 3),
              toHandle: point + (control - point) * (2.0 / 3))
    }

    mutating func close() {
        if let first = vertices.first {
            current = first.point
            if vertices.count > 2, let last = vertices.last, last.point == first.point {
                vertices[0].inTangent = last.inTangent
                vertices.removeLast()
            }
            finishContour(closed: true)
        }
    }

    mutating func path() -> BezierPath {
        finishContour(closed: false)
        return BezierPath(contours: contours)
    }

    private mutating func continueContour() {
        if vertices.isEmpty { move(to: current) }
    }

    private mutating func finishContour(closed: Bool) {
        if !vertices.isEmpty {
            contours.append(PathContour(vertices: vertices, isClosed: closed))
            vertices = []
        }
    }

    // SVG 2 Appendix B.2, endpoint-to-center conversion and radii correction.
    // https://www.w3.org/TR/SVG2/implnote.html#ArcImplementationNotes
    mutating func arc(to end: Vec2, radii: Vec2, rotation: Double, large: Bool, sweep: Bool,
                      scaleBound: Double) throws {
        guard end != current else { return }
        var rx = abs(radii.x), ry = abs(radii.y)
        guard rx > 0, ry > 0 else { line(to: end); return }
        let angle = rotation.truncatingRemainder(dividingBy: 360) * .pi / 180
        let c = cos(angle), s = sin(angle)
        func rotate(_ p: Vec2) -> Vec2 { Vec2(c * p.x - s * p.y, s * p.x + c * p.y) }
        let half = (current - end) / 2
        let x = (c * half.x + s * half.y) / rx
        let y = (-s * half.x + c * half.y) / ry
        let length = hypot(x, y)
        guard length > 0, length.isFinite else { throw SVGSyntaxError.invalid }
        let corrected = max(1, length)
        rx *= corrected
        ry *= corrected
        let normalized = Vec2(x / corrected, y / corrected)
        let k = (large == sweep ? -1.0 : 1.0) * sqrt(max(0, 1 - length * length))
        let centerUnit = Vec2(y / length * k, -x / length * k)
        let center = rotate(Vec2(rx * centerUnit.x, ry * centerUnit.y)) + current / 2 + end / 2
        let startVector = normalized - centerUnit
        let endVector = -normalized - centerUnit
        let startAngle = atan2(startVector.y, startVector.x)
        let endAngle = atan2(endVector.y, endVector.x)
        var span = endAngle - startAngle
        if sweep && span < 0 { span += 2 * .pi }
        if !sweep && span > 0 { span -= 2 * .pi }
        if large && span == 0 { span = (sweep ? 2 : -2) * .pi }

        let radius = max(rx, ry) * max(1, scaleBound)
        guard radius.isFinite, center.x.isFinite, center.y.isFinite else { throw SVGSyntaxError.invalid }
        let pieces = try Self.arcSegments(span, screenRadius: radius)
        let step = span / Double(pieces)
        let handle = 4.0 / 3 * tan(step / 4)
        func point(_ t: Double) -> Vec2 { center + rotate(Vec2(rx * cos(t), ry * sin(t))) }
        func tangent(_ t: Double) -> Vec2 { rotate(Vec2(-rx * sin(t), ry * cos(t))) }
        for i in 1...pieces {
            let a = startAngle + Double(i - 1) * step
            let b = startAngle + Double(i) * step
            let destination = i == pieces ? end : point(b)
            cubic(to: destination, fromHandle: current + tangent(a) * handle,
                  toHandle: destination - tangent(b) * handle)
        }
    }

    static func arcSegments(_ span: Double, screenRadius: Double) throws -> Int {
        var pieces = max(1, Int(ceil(abs(span) / (.pi / 2))))
        // On the unit circle this cubic meets the radius exactly at t=0, 1/2, 1,
        // with zero radial derivative there. Thus squared radial error is
        // |cubicCoefficient|² × t²(1−t)²(t−1/2)², whose maximum is |coefficient|²/432.
        // Dividing by at least two gives a bound on radial distance. Scaling the
        // circle to the ellipse and viewport amplifies this by at most screenRadius.
        while pieces <= 4_096 {
            let half = abs(span) / Double(pieces) / 2
            let tangent = tan(half / 2)
            let coefficient = 4 * sin(half) * tangent * tangent
            if screenRadius * (coefficient * coefficient / 864) <= 0.009 { return pieces }
            pieces *= 2
        }
        throw SVGSyntaxError.limit
    }
}

// https://www.w3.org/TR/SVG2/paths.html#PathData
func svgPath(_ data: String, scaleBound: Double, vertexLimit: Int) throws -> BezierPath {
    guard data.utf8.count <= 512 * 1024 else { throw SVGSyntaxError.limit }
    var reader = SVGNumbers(data)
    var builder = SVGPathBuilder()
    var command: UInt8?
    var previous: UInt8?
    var control = Vec2.zero
    while !reader.atEnd() {
        let explicit = reader.letter()
        if let explicit { command = explicit }
        guard let active = command else { throw SVGSyntaxError.invalid }
        let relative = active >= 97
        let kind = relative ? active - 32 : active
        guard previous != nil || kind == 77 else { throw SVGSyntaxError.invalid }
        let here = builder.current, base = relative ? here : .zero
        var first = explicit != nil
        func number() throws -> Double {
            defer { first = false }
            return try reader.number(separated: !first)
        }
        func point() throws -> Vec2 { try base + Vec2(number(), number()) }
        switch kind {
        case 77: // M
            builder.move(to: try point())
            command = relative ? 108 : 76
        case 76: builder.line(to: try point()) // L
        case 72: builder.line(to: Vec2(try base.x + number(), here.y)) // H
        case 86: builder.line(to: Vec2(here.x, try base.y + number())) // V
        case 67, 83: // C, S
            let reflected = previous == 67 || previous == 83 ? here * 2 - control : here
            let firstHandle = kind == 67 ? try point() : reflected
            control = try point()
            builder.cubic(to: try point(), fromHandle: firstHandle, toHandle: control)
        case 81, 84: // Q, T
            let reflected = previous == 81 || previous == 84 ? here * 2 - control : here
            control = kind == 81 ? try point() : reflected
            builder.quadratic(to: try point(), control: control)
        case 65: // A
            let radii = try Vec2(number(), number())
            let rotation = try number()
            let large = try reader.flag(), sweep = try reader.flag()
            let end = try point()
            try builder.arc(to: end, radii: radii, rotation: rotation, large: large, sweep: sweep, scaleBound: scaleBound)
        case 90: // Z
            builder.close()
            command = nil
        default: throw SVGSyntaxError.invalid
        }
        previous = kind
        guard builder.count <= vertexLimit else { throw SVGSyntaxError.limit }
    }
    return try builder.path().svgChecked()
}

extension BezierPath {
    func svgChecked() throws -> Self {
        guard contours.allSatisfy({ $0.vertices.allSatisfy {
            [$0.point, $0.inTangent, $0.outTangent, $0.point + $0.inTangent, $0.point + $0.outTangent]
                .allSatisfy { $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 1e12 && abs($0.y) <= 1e12 }
        } }) else { throw SVGSyntaxError.invalid }
        return self
    }

    func svgTransformed(_ matrix: CGAffineTransform) -> Self {
        if matrix.isIdentity { return self }
        return Self(contours: contours.map { contour in
            PathContour(vertices: contour.vertices.map {
                PathVertex(matrix.svgPoint($0.point), inTangent: matrix.svgVector($0.inTangent),
                           outTangent: matrix.svgVector($0.outTangent))
            }, isClosed: contour.isClosed)
        })
    }

    var svgCGPath: CGPath {
        let path = CGMutablePath()
        for contour in contours {
            guard let first = contour.vertices.first else { continue }
            path.move(to: first.point.svgPoint)
            for i in 0..<contour.segmentCount {
                let section = contour.segment(i)
                if section.p0 == section.p1, section.p2 == section.p3 {
                    if i < contour.vertices.count - 1 || !contour.isClosed { path.addLine(to: section.p3.svgPoint) }
                } else {
                    path.addCurve(to: section.p3.svgPoint, control1: section.p1.svgPoint, control2: section.p2.svgPoint)
                }
            }
            if contour.isClosed { path.closeSubpath() }
        }
        return path
    }

    init(svgCGPath: CGPath) {
        var builder = SVGPathBuilder()
        svgCGPath.applyWithBlock { pointer in
            let element = pointer.pointee
            let p = element.points
            switch element.type {
            case .moveToPoint: builder.move(to: Vec2(p[0]))
            case .addLineToPoint: builder.line(to: Vec2(p[0]))
            case .addQuadCurveToPoint: builder.quadratic(to: Vec2(p[1]), control: Vec2(p[0]))
            case .addCurveToPoint: builder.cubic(to: Vec2(p[2]), fromHandle: Vec2(p[0]), toHandle: Vec2(p[1]))
            case .closeSubpath: builder.close()
            @unknown default: break
            }
        }
        self = builder.path()
    }
}

struct SVGGeometry {
    let path: BezierPath
    var primitive: ShapeItem?
    let bounds: CGRect

    init(_ path: BezierPath, primitive: ShapeItem? = nil, bounds: CGRect? = nil) throws {
        self.path = try path.svgChecked()
        self.primitive = primitive
        self.bounds = bounds ?? path.svgCGPath.boundingBoxOfPath
    }

    func item(mappedBy matrix: CGAffineTransform) throws -> ShapeItem {
        if matrix.isIdentity, let primitive { return primitive }
        return ShapeItem(type: .path, properties: ["path": AnimatedProperty(.path(try path.svgTransformed(matrix).svgChecked()))])
    }

    // https://www.w3.org/TR/SVG2/shapes.html
    static func read(_ element: SVGElement, style: SVGStyle, viewport: SVGViewport,
                     scaleBound: Double, vertexLimit: Int) throws -> Self? {
        func length(_ key: String, _ basis: Double) throws -> Double {
            let text = style[key] ?? element.attributes[key] ?? "0"
            let result = text == "auto" ? 0 : try svgLength(text, relativeTo: basis)
            guard abs(result) <= 1e12 else { throw SVGSyntaxError.invalid }
            return result
        }
        func x(_ key: String) throws -> Double { try length(key, viewport.width) }
        func y(_ key: String) throws -> Double { try length(key, viewport.height) }
        func made(_ type: ShapeItemType, _ bounds: CGRect, radius: Double = 0) -> ShapeItem {
            var values: [String: AnimatedProperty] = ["size": .vec2(bounds.width, bounds.height),
                                                      "position": .vec2(bounds.midX, bounds.midY, spatial: true)]
            if type == .rectangle { values["roundness"] = .number(radius) }
            return ShapeItem(type: type, properties: values)
        }
        switch element.name {
        case "path":
            let data = style["d"] ?? element.attributes["d"] ?? ""
            if data.isEmpty || data == "none" { return nil }
            return try Self(svgPath(data, scaleBound: scaleBound, vertexLimit: vertexLimit))
        case "rect":
            let w = try x("width"), h = try y("height")
            guard w >= 0, h >= 0 else { throw SVGSyntaxError.invalid }
            guard w > 0, h > 0 else { return nil }
            let box = try CGRect(x: x("x"), y: y("y"), width: w, height: h)
            let rxSet = (style["rx"] ?? element.attributes["rx"]).map { $0 != "auto" } ?? false
            let rySet = (style["ry"] ?? element.attributes["ry"]).map { $0 != "auto" } ?? false
            let rawX = try (rxSet ? x("rx") : y("ry")), rawY = try (rySet ? y("ry") : x("rx"))
            guard rawX >= 0, rawY >= 0 else { throw SVGSyntaxError.invalid }
            let rx = min(w / 2, rawX), ry = min(h / 2, rawY)
            if rx == 0 || ry == 0 {
                return try Self(.rectangle(Rect(x: box.minX, y: box.minY, width: w, height: h)),
                                primitive: made(.rectangle, box), bounds: box)
            }
            var path = SVGPathBuilder()
            let left = box.minX, right = box.maxX, top = box.minY, bottom = box.maxY
            let r = Vec2(rx, ry)
            path.move(to: Vec2(left + rx, top))
            for (start, end) in [(Vec2(right - rx, top), Vec2(right, top + ry)),
                                 (Vec2(right, bottom - ry), Vec2(right - rx, bottom)),
                                 (Vec2(left + rx, bottom), Vec2(left, bottom - ry)),
                                 (Vec2(left, top + ry), Vec2(left + rx, top))] {
                if path.current != start { path.line(to: start) }
                try path.arc(to: end, radii: r, rotation: 0, large: false, sweep: true, scaleBound: scaleBound)
            }
            path.close()
            let native = try SVGPathBuilder.arcSegments(.pi / 2, screenRadius: rx * max(1, scaleBound)) == 1 && rx == ry
            return try Self(path.path(), primitive: native ? made(.rectangle, box, radius: rx) : nil, bounds: box)
        case "circle", "ellipse":
            let circle = element.name == "circle"
            let rx = try circle ? length("r", viewport.diagonal) : x("rx")
            let ry = try circle ? rx : y("ry")
            guard rx >= 0, ry >= 0 else { throw SVGSyntaxError.invalid }
            guard rx > 0, ry > 0 else { return nil }
            let center = try Vec2(x("cx"), y("cy"))
            let rect = Rect(x: center.x - rx, y: center.y - ry, width: rx * 2, height: ry * 2)
            let box = CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
            // The SVG equivalent path begins at three o'clock. A dashed stroke needs this seam,
            // even when an undashed ellipse can stay a parametric model item.
            var path = BezierPath.ellipse(in: rect)
            let top = path.contours[0].vertices.removeFirst()
            path.contours[0].vertices.append(top)
            return try Self(path, primitive: made(.ellipse, box), bounds: box)
        case "line":
            let start = try Vec2(x("x1"), y("y1")), end = try Vec2(x("x2"), y("y2"))
            return try Self(BezierPath(vertices: [PathVertex(start), PathVertex(end)], isClosed: false))
        case "polyline", "polygon":
            var scanner = SVGNumbers(element.attributes["points"] ?? "")
            let points = try scanner.list(limit: vertexLimit * 2)
            guard points.count.isMultiple(of: 2) else { throw SVGSyntaxError.invalid }
            let vertices = stride(from: 0, to: points.count, by: 2).map { PathVertex(x: points[$0], y: points[$0 + 1]) }
            return try Self(BezierPath(vertices: vertices, isClosed: element.name == "polygon"))
        default: return nil
        }
    }
}
