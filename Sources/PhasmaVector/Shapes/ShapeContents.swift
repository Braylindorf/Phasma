import Foundation
import PhasmaCore
import simd

extension VectorContents {
    /// Draws sampled shapes on their layer clock. Include that time in the vector content key
    /// when a Wiggle Paths operation can use it.
    public static func drawList(shapes items: [SampledShapeItem], at layerTime: MediaTime) -> DrawList {
        let stack = ShapeStack(items, time: layerTime)
        return DrawList(nodes: stack.nodes, bounds: drawBounds(stack.nodes))
    }

    /// Measures sampled shapes on their layer clock so animated modifiers match the draw list.
    public static func bounds(shapes items: [SampledShapeItem], at layerTime: MediaTime) -> Rect {
        drawList(shapes: items, at: layerTime).bounds
    }

    /// Geometry bounds with optional stroke outlines, as used by sourceRectAtTime.
    public static func bounds(shapes items: [SampledShapeItem], at layerTime: MediaTime, includeStrokeExtents: Bool) -> Rect {
        drawBounds(ShapeStack(items, time: layerTime, includeStrokeExtents: includeStrokeExtents).nodes)
    }
}

private struct PathBatch: Equatable {
    var paths: [BezierPath]
    var opacity: Double = 1
    // A repeater instance or translucent group keeps its own paint and compositing boundary.
    var isolated = false
}

private struct ShapeStack {
    var batches: [PathBatch] = []
    var topFirstNodes: [DrawNode] = []
    var nodes: [DrawNode] { Array(topFirstNodes.reversed()) }

    init(_ items: [SampledShapeItem], time: MediaTime, includeStrokeExtents: Bool = true) {
        for item in items {
            switch item.type {
            case .group:
                let children = ShapeStack(item.items, time: time, includeStrokeExtents: includeStrokeExtents)
                let matrix = vectorTransform(anchor: item.vec2("anchorPoint"), position: item.vec2("position"),
                                             scale: item.vec2("scale") / 100, skew: item.number("skew"),
                                             axis: item.number("skewAxis"), rotation: item.number("rotation"))
                let opacity = unit(item.number("opacity") / 100)
                if !children.topFirstNodes.isEmpty && opacity > 0 {
                    topFirstNodes.append(.group(opacity: opacity, blendMode: .normal,
                                               children: children.nodes.map { $0.transformed(by: matrix) }))
                }
                for batch in children.batches {
                    add(batch.paths.map { $0.transformed(by: matrix) }, opacity: opacity * batch.opacity,
                        isolated: batch.isolated || opacity != 1)
                }
            case .rectangle, .ellipse, .polystar, .path:
                let path = item.primitive
                if !path.isEmpty { add([path]) }
            case .fill, .stroke, .gradientFill, .gradientStroke:
                // A lower paint can reach paths in earlier groups. It still gets its own
                // draw slot, behind those groups and any earlier paints.
                topFirstNodes.append(contentsOf: batches.compactMap { item.paint($0, includeStrokeExtents: includeStrokeExtents) })
            case .repeater:
                repeatContents(item)
            default:
                let operation = ShapeOperation(item: item, time: time)
                modifyContents(with: operation)
            }
        }
    }

    mutating func add(_ paths: [BezierPath], opacity: Double = 1, isolated: Bool = false) {
        guard !paths.isEmpty && opacity > 0 else { return }
        if !isolated && batches.last?.isolated == false {
            batches[batches.count - 1].paths += paths
        } else {
            batches.append(PathBatch(paths: paths, opacity: opacity, isolated: isolated))
        }
    }

    mutating func repeatContents(_ item: SampledShapeItem) {
        let count = boundedInteger(item.number("copies"), max: 1000)
        guard count > 0 else { batches = []; topFirstNodes = []; return }
        let originalBatches = batches, originalNodes = nodes
        let anchor = item.vec2("anchorPoint"), position = item.vec2("position")
        let scale = item.vec2("scale") / 100
        let rotation = item.number("rotation"), offset = item.number("offset")
        let start = item.number("startOpacity") / 100, end = item.number("endOpacity") / 100
        let above = item.choice("composite") == 1
        batches = []
        topFirstNodes = []
        for i in 0..<count {
            let step = Double(above ? count - 1 - i : i)
            let amount = step + offset
            let fraction = count > 1 ? step / Double(count - 1) : 0
            let opacity = unit(start + (end - start) * fraction)
            if opacity == 0 { continue }
            let poweredScale = Vec2(repeaterPower(scale.x, amount), repeaterPower(scale.y, amount))
            let matrix = translation(anchor + position * amount) * .rotationZ(degrees: rotation * amount)
                * .scale(Vec3(poweredScale.x, poweredScale.y, 1)) * translation(-anchor)
            if !originalNodes.isEmpty {
                topFirstNodes.append(.group(opacity: opacity, blendMode: .normal,
                                            children: originalNodes.map { $0.transformed(by: matrix) }))
            }
            for batch in originalBatches {
                add(batch.paths.map { $0.transformed(by: matrix) }, opacity: opacity * batch.opacity, isolated: opacity != 1 || batch.isolated)
            }
        }
    }

    mutating func modifyContents(with operation: ShapeOperation) {
        if operation.item.type == .mergePaths {
            // Merge operates on the compound geometry at this level, including
            // paths from translucent groups and repeater copies. Existing paints
            // retain their own compositing boundaries.
            let paths = operation.apply(batches.flatMap(\.paths))
            batches = paths.isEmpty ? [] : [PathBatch(paths: paths)]
        } else if operation.isIndividualTrim {
            let paths = operation.apply(batches.flatMap(\.paths))
            var start = 0
            for i in batches.indices {
                let end = start + batches[i].paths.count
                batches[i].paths = Array(paths[start..<end])
                start = end
            }
        } else {
            for i in batches.indices { batches[i].paths = operation.apply(batches[i].paths) }
        }
        topFirstNodes = topFirstNodes.compactMap { $0.applying(operation) }
    }
}

private struct ShapeOperation {
    let item: SampledShapeItem
    let time: MediaTime

    var isIndividualTrim: Bool { item.type == .trimPaths && item.choice("mode") == 1 }

    func apply(_ paths: [BezierPath]) -> [BezierPath] {
        guard !paths.isEmpty else { return [] }
        switch item.type {
        case .trimPaths:
            return BezierPath.trimmed(paths, start: item.number("start") / 100, end: item.number("end") / 100,
                                      offset: item.number("offset") / 360, individually: isIndividualTrim)
        case .mergePaths:
            let modes: [PathBooleanOperation] = [.merge, .union, .subtract, .intersect, .excludeIntersections]
            let mode = modes[boundedInteger(Double(item.choice("mode")), max: modes.count - 1)]
            // The bottommost path is the base for After Effects' Subtract.
            return [BezierPath.combining(mode == .subtract ? Array(paths.reversed()) : paths, operation: mode)]
        case .roundCorners:
            return paths.map { $0.roundingCorners(radius: item.number("radius")) }
        case .offsetPaths:
            return paths.map { $0.offset(by: item.number("amount"), join: item.lineJoin, miterLimit: item.number("miterLimit")) }
        case .puckerBloat:
            return paths.map { $0.puckered(amount: item.number("amount") / 100) }
        case .zigZag:
            return paths.map { $0.zigzagged(size: item.number("size"), ridges: boundedInteger(item.number("ridges"), max: 100),
                                           smooth: item.choice("points") == 1) }
        case .twist:
            return paths.map { $0.twisted(angle: item.number("angle"), center: item.vec2("center")) }
        case .wigglePaths:
            return paths.enumerated().map { i, path in
                path.wiggled(size: item.number("size"), detail: item.number("detail"), smooth: item.choice("points") == 1,
                             time: time, wigglesPerSecond: item.number("wigglesPerSecond"),
                             correlation: item.number("correlation") / 100, temporalPhase: item.number("temporalPhase"),
                             spatialPhase: item.number("spatialPhase"),
                             seed: UInt64(boundedInteger(item.number("randomSeed"), max: 10_000)) &+ UInt64(i))
            }
        default:
            return paths
        }
    }
}

private extension SampledShapeItem {
    var lineJoin: LineJoin { [.miter, .round, .bevel][boundedInteger(Double(choice("lineJoin")), max: 2)] }

    func paint(_ batch: PathBatch, includeStrokeExtents: Bool) -> DrawNode? {
        var opacity = unit(batch.opacity * number("opacity") / 100)
        guard opacity > 0 else { return nil }
        var path = BezierPath(contours: batch.paths.flatMap(\.contours))
        let isStroke = type == .stroke || type == .gradientStroke
        if isStroke && number("width") <= 0 { return nil }
        if isStroke && includeStrokeExtents {
            let cap: LineCap = [.butt, .round, .square][boundedInteger(Double(choice("lineCap")), max: 2)]
            let dash = number("dash"), gap = number("gap")
            let pattern = dash > 0 || gap > 0 ? [dash, gap > 0 ? gap : dash] : []
            path = path.stroked(width: number("width"), cap: cap, join: lineJoin, miterLimit: number("miterLimit"),
                                dashes: pattern, dashOffset: number("dashOffset"))
        }
        guard !path.isEmpty else { return nil }
        let paint: Paint
        if type == .gradientFill || type == .gradientStroke {
            guard let gradient = values["colors"]?.gradient ?? type.spec("colors")?.defaultValue.gradient,
                  gradient.stops.contains(where: { $0.color.alpha > 0 }) else { return nil }
            let start = vec2("startPoint"), end = vec2("endPoint")
            paint = choice("type") == 0 ? .linearGradient(gradient, start: start, end: end)
                : .radialGradient(gradient, center: start, radius: simd_distance(start, end))
        } else {
            let color = color("color")
            guard color.alpha > 0 else { return nil }
            opacity *= unit(color.alpha)
            paint = .solid(color.opaque)
        }
        let blend = choice("blendMode")
        let mode = BlendMode.allCases.indices.contains(blend) ? BlendMode.allCases[blend] : .normal
        return .fill(DrawFill(path: path, fillRule: !isStroke && choice("fillRule") == 1 ? .evenOdd : .nonZero,
                              paint: paint, opacity: opacity, blendMode: mode))
    }
}

private extension DrawNode {
    func applying(_ operation: ShapeOperation) -> DrawNode? {
        switch self {
        case .fill(var fill):
            // Keep contour boundaries for simultaneous and sequential trims of the painted
            // geometry. A single compound path is used for all other post-paint operations.
            let paths = operation.item.type == .trimPaths ? fill.path.contours.map { BezierPath(contours: [$0]) } : [fill.path]
            fill.path = BezierPath(contours: operation.apply(paths).flatMap(\.contours))
            return fill.path.isEmpty ? nil : .fill(fill)
        case .group(let opacity, let mode, let children):
            let surviving = children.compactMap { $0.applying(operation) }
            return surviving.isEmpty ? nil : .group(opacity: opacity, blendMode: mode, children: surviving)
        case .blurred(let radius, let children):
            let surviving = children.compactMap { $0.applying(operation) }
            return surviving.isEmpty ? nil : .blurred(radius: radius, children: surviving)
        case .clipped(let rect, let children):
            let surviving = children.compactMap { $0.applying(operation) }
            return surviving.isEmpty ? nil : .clipped(rect: rect, children: surviving)
        case .image:
            return self // A bitmap has no path for a path operation to change.
        }
    }

    func transformed(by matrix: Matrix4) -> DrawNode {
        if matrix == .identity { return self }
        switch self {
        case .fill(var fill):
            fill.path = fill.path.transformed(by: matrix)
            fill.paint = fill.paint.transformed(by: matrix)
            return .fill(fill)
        case .group(let opacity, let mode, let children):
            return .group(opacity: opacity, blendMode: mode, children: children.map { $0.transformed(by: matrix) })
        case .blurred(let radius, let children):
            return .blurred(radius: radius, children: children.map { $0.transformed(by: matrix) })
        case .clipped(let rect, let children):
            // Only text makes clips, already in layer space; shape contents never reach here with one.
            return .clipped(rect: matrix.boundingBox(of: rect), children: children.map { $0.transformed(by: matrix) })
        case .image(var image):
            image.transform = matrix * image.transform
            return .image(image)
        }
    }
}

private extension Paint {
    func transformed(by matrix: Matrix4) -> Paint {
        switch self {
        case .solid:
            return self
        case .linearGradient(let gradient, let start, let end):
            let delta = end - start
            let origin = matrix.apply(start)
            // The gradient is a covector. Map the isocolor lines using the inverse
            // transpose so a shear or anisotropic scale preserves the colors.
            if matrix.isInvertible {
                let inverse = matrix.inverse.affine2D
                let axis = Vec2(inverse.a * delta.x + inverse.b * delta.y, inverse.c * delta.x + inverse.d * delta.y)
                let divisor = simd_length_squared(axis)
                if divisor > 0 {
                    return .linearGradient(gradient, start: origin, end: origin + axis * (simd_length_squared(delta) / divisor))
                }
            }
            return .linearGradient(gradient, start: origin, end: matrix.apply(end))
        case .radialGradient(let gradient, let center, let radius):
            return transformedEllipse(gradient, center, Vec2(radius, 0), Vec2(0, radius), by: matrix)
        case .ellipticalGradient(let gradient, let center, let xAxis, let yAxis):
            return transformedEllipse(gradient, center, xAxis, yAxis, by: matrix)
        }
    }

    private func transformedEllipse(_ gradient: Gradient, _ center: Vec2, _ xAxis: Vec2, _ yAxis: Vec2,
                                    by matrix: Matrix4) -> Paint {
        let m = matrix.affine2D
        func vector(_ v: Vec2) -> Vec2 { Vec2(m.a * v.x + m.c * v.y, m.b * v.x + m.d * v.y) }
        let x = vector(xAxis), y = vector(yAxis)
        let xx = x.x * x.x + x.y * x.y, yy = y.x * y.x + y.y * y.y
        let tolerance = max(xx, yy) * 1e-12
        let origin = matrix.apply(center)
        if abs(xx - yy) <= tolerance, abs(x.x * y.x + x.y * y.y) <= tolerance {
            return .radialGradient(gradient, center: origin, radius: xx.squareRoot())
        }
        return .ellipticalGradient(gradient, center: origin, xAxis: x, yAxis: y)
    }
}

func drawBounds(_ nodes: [DrawNode]) -> Rect {
    nodes.reduce(.zero) { total, node in
        switch node {
        case .fill(let fill): return total.union(fill.path.bounds)
        case .group(let opacity, _, let children): return opacity > 0 ? total.union(drawBounds(children)) : total
        case .image(let image): return total.union(image.transform.boundingBox(of: image.rect))
        case .blurred(let radius, let children):
            let inner = drawBounds(children)
            return inner.isEmpty ? total : total.union(inner.insetBy(-3 * max(radius.x, radius.y)))
        case .clipped(let rect, let children):
            return total.union(drawBounds(children).intersection(rect))
        }
    }
}

func unit(_ n: Double) -> Double { n.isFinite ? min(max(n, 0), 1) : 0 }
func boundedInteger(_ n: Double, max upper: Int) -> Int { n.isFinite ? Int(min(max(n, 0), Double(upper))) : 0 }

func translation(_ value: Vec2) -> Matrix4 { .translation(Vec3(value.x, value.y, 0)) }

func vectorTransform(anchor: Vec2, position: Vec2, scale: Vec2, skew: Double, axis: Double, rotation: Double) -> Matrix4 {
    let stretch = Matrix4.scale(Vec3(scale.x, scale.y, 1))
    let skew = skew.isFinite ? min(max(skew, -89), 89) : 0
    var shear = Matrix4.identity
    if skew != 0 {
        shear.columns.1.x = -tan(skew * .pi / 180)
        shear = .rotationZ(degrees: axis) * shear * .rotationZ(degrees: -axis)
    }
    return translation(position) * .rotationZ(degrees: rotation) * shear * stretch * translation(-anchor)
}

private func repeaterPower(_ scale: Double, _ exponent: Double) -> Double {
    if exponent == 0 { return 1 }
    if scale == 0 { return 0 }
    let magnitude = pow(abs(scale), exponent)
    let reflected = scale < 0 && abs(exponent.rounded().truncatingRemainder(dividingBy: 2)) == 1
    return magnitude.isFinite ? (reflected ? -magnitude : magnitude) : 0
}

extension RGBAColor {
    var opaque: RGBAColor { RGBAColor(red: red, green: green, blue: blue) }
}

/// A shape layer's paths after path operations and group transforms, before paint and stroke expansion.
func shapeContours(_ items: [SampledShapeItem], at layerTime: MediaTime) -> BezierPath {
    let stack = ShapeContourStack(items, time: layerTime)
    var contours: [PathContour] = []
    for batch in stack.batches {
        for path in batch.paths {
            for contour in path.contours where contour.segmentCount > 0 {
                contours.append(contour)
            }
        }
    }
    return contours.isEmpty ? .empty : BezierPath(contours: contours)
}

private struct ShapeContourStack {
    var batches: [PathBatch] = []

    init(_ items: [SampledShapeItem], time: MediaTime) {
        for item in items {
            switch item.type {
            case .group:
                let opacity = unit(item.number("opacity") / 100)
                guard opacity > 0 else { continue }
                let children = ShapeContourStack(item.items, time: time)
                let matrix = vectorTransform(anchor: item.vec2("anchorPoint"), position: item.vec2("position"),
                                             scale: item.vec2("scale") / 100, skew: item.number("skew"),
                                             axis: item.number("skewAxis"), rotation: item.number("rotation"))
                for batch in children.batches {
                    add(batch.paths.map { $0.transformed(by: matrix) }, opacity: opacity * batch.opacity,
                        isolated: batch.isolated || opacity != 1)
                }
            case .rectangle, .ellipse, .polystar, .path:
                let path = item.primitive
                if !path.isEmpty { add([path]) }
            case .fill, .stroke, .gradientFill, .gradientStroke:
                break
            case .repeater:
                repeatContents(item)
            default:
                let operation = ShapeOperation(item: item, time: time)
                modifyContents(with: operation)
            }
        }
    }

    mutating func add(_ paths: [BezierPath], opacity: Double = 1, isolated: Bool = false) {
        guard !paths.isEmpty && opacity > 0 else { return }
        if !isolated && batches.last?.isolated == false {
            batches[batches.count - 1].paths += paths
        } else {
            batches.append(PathBatch(paths: paths, opacity: opacity, isolated: isolated))
        }
    }

    mutating func repeatContents(_ item: SampledShapeItem) {
        let count = boundedInteger(item.number("copies"), max: 1000)
        guard count > 0 else { batches = []; return }
        let originalBatches = batches
        let anchor = item.vec2("anchorPoint"), position = item.vec2("position")
        let scale = item.vec2("scale") / 100
        let rotation = item.number("rotation"), offset = item.number("offset")
        let start = item.number("startOpacity") / 100, end = item.number("endOpacity") / 100
        let above = item.choice("composite") == 1
        batches = []
        for i in 0..<count {
            let step = Double(above ? count - 1 - i : i)
            let amount = step + offset
            let fraction = count > 1 ? step / Double(count - 1) : 0
            let opacity = unit(start + (end - start) * fraction)
            if opacity == 0 { continue }
            let poweredScale = Vec2(repeaterPower(scale.x, amount), repeaterPower(scale.y, amount))
            let matrix = translation(anchor + position * amount) * .rotationZ(degrees: rotation * amount)
                * .scale(Vec3(poweredScale.x, poweredScale.y, 1)) * translation(-anchor)
            for batch in originalBatches {
                add(batch.paths.map { $0.transformed(by: matrix) }, opacity: opacity * batch.opacity, isolated: opacity != 1 || batch.isolated)
            }
        }
    }

    mutating func modifyContents(with operation: ShapeOperation) {
        if operation.item.type == .mergePaths {
            let paths = operation.apply(batches.flatMap(\.paths))
            batches = paths.isEmpty ? [] : [PathBatch(paths: paths)]
        } else if operation.isIndividualTrim {
            let paths = operation.apply(batches.flatMap(\.paths))
            var start = 0
            for i in batches.indices {
                let end = start + batches[i].paths.count
                batches[i].paths = Array(paths[start..<end])
                start = end
            }
        } else {
            for i in batches.indices { batches[i].paths = operation.apply(batches[i].paths) }
        }
    }
}
