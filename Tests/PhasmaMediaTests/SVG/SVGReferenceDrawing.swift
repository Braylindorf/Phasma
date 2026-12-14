import CoreGraphics
import Foundation
import ImageIO
import PhasmaCore
import PhasmaMedia
import Testing
import UniformTypeIdentifiers

private let svgColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

func svgBitmap(_ size: PixelSize) throws -> CGContext {
    try #require(CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
                           space: svgColorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                             | CGBitmapInfo.byteOrder32Big.rawValue))
}

func svgColor(_ color: RGBAColor) -> CGColor {
    CGColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
}

func svgRamp(_ colors: [RGBAColor], offsets: [CGFloat]) throws -> CGGradient {
    try #require(CGGradient(colorsSpace: svgColorSpace, colors: colors.map(svgColor) as CFArray, locations: offsets))
}

func modelGroupTransform(_ group: ShapeItem) -> CGAffineTransform {
    let position = group.property("position")?.base.vec2 ?? .zero
    let scale = group.property("scale")?.base.vec2 ?? Vec2(100, 100)
    let degrees = group.property("rotation")?.base.number ?? 0
    let skew = group.property("skew")?.base.number ?? 0
    let axis = group.property("skewAxis")?.base.number ?? 0
    let anchor = group.property("anchorPoint")?.base.vec2 ?? .zero
    // CGAffineTransform concatenates transforms in the order points encounter them.
    return CGAffineTransform(translationX: -anchor.x, y: -anchor.y)
        .concatenating(CGAffineTransform(scaleX: scale.x / 100, y: scale.y / 100))
        .concatenating(CGAffineTransform(rotationAngle: -axis * .pi / 180))
        .concatenating(CGAffineTransform(a: 1, b: 0, c: -tan(skew * .pi / 180), d: 1, tx: 0, ty: 0))
        .concatenating(CGAffineTransform(rotationAngle: axis * .pi / 180))
        .concatenating(CGAffineTransform(rotationAngle: degrees * .pi / 180))
        .concatenating(CGAffineTransform(translationX: position.x, y: position.y))
}

struct SVGReferenceDrawing {
    let result: SVGImport

    func rendered() throws -> CGContext {
        let main = try #require(result.compositions.first)
        let context = try svgBitmap(main.size)
        try draw(main, into: context)
        return context
    }

    private func draw(_ comp: Composition, into context: CGContext) throws {
        for layer in comp.layers.reversed() where layer.switches.isVisible {
            if let matte = layer.matte, let provider = comp.layers.first(where: { $0.id == matte.layerID }) {
                let target = try svgBitmap(comp.size), alpha = try svgBitmap(comp.size)
                try draw(layer, into: target)
                try draw(provider, into: alpha)
                let box = CGRect(x: 0, y: 0, width: comp.size.width, height: comp.size.height)
                target.setBlendMode(.destinationIn)
                target.draw(try #require(alpha.makeImage()), in: box)
                context.draw(try #require(target.makeImage()), in: box)
            } else { try draw(layer, into: context) }
        }
    }

    private func draw(_ layer: Layer, into context: CGContext) throws {
        let opacity = (layer.transform.opacity.base.number ?? 100) / 100
        try isolated(context, opacity: opacity) {
            for mask in layer.masks {
                let path = try #require(mask.path.base.path)
                context.addPath(Self.path(path))
                context.clip()
            }
            switch layer.source {
            case .shape(let data): try shapes(data.contents, in: context)
            case .precomp(let compositionID):
                try draw(try #require(result.compositions.first { $0.id == compositionID }), into: context)
            default: Issue.record("An SVG fixture produced an unexpected source.")
            }
        }
    }

    private func shapes(_ items: [ShapeItem], in context: CGContext) throws {
        // The importer scopes each paint to one shape, or puts groups alone in their parent's stack.
        let joined = CGMutablePath()
        for item in items where item.type.isPath { joined.addPath(try primitive(item)) }
        for item in items.reversed() {
            if item.type == .group {
                let opacity = (item.property("opacity")?.base.number ?? 100) / 100
                try isolated(context, opacity: opacity) {
                    context.concatenate(modelGroupTransform(item))
                    try shapes(item.items, in: context)
                }
            } else if item.type.isPaint {
                try paint(item, path: joined, in: context)
            }
        }
    }

    private func paint(_ item: ShapeItem, path: CGPath, in context: CGContext) throws {
        context.saveGState()
        defer { context.restoreGState() }
        func n(_ id: String) -> Double { item.property(id)?.base.number ?? 0 }
        func selected(_ id: String) -> Int { item.property(id)?.base.choice ?? 0 }
        func point(_ id: String) -> CGPoint {
            let point = item.property(id)?.base.vec2 ?? .zero
            return CGPoint(x: point.x, y: point.y)
        }
        let stroke = item.type == .stroke || item.type == .gradientStroke
        let fillRule: CGPathFillRule = selected("fillRule") == 1 ? .evenOdd : .winding
        context.setAlpha(n("opacity") / 100)
        context.addPath(path)
        if stroke {
            context.setLineWidth(n("width"))
            context.setLineCap([CGLineCap.butt, .round, .square][selected("lineCap")])
            context.setLineJoin([CGLineJoin.miter, .round, .bevel][selected("lineJoin")])
            context.setMiterLimit(n("miterLimit"))
            let dash = n("dash"), gap = n("gap")
            if dash > 0 || gap > 0 {
                let phase = n("dashOffset").truncatingRemainder(dividingBy: dash + gap)
                context.setLineDash(phase: phase >= 0 ? phase : phase + dash + gap, lengths: [dash, gap])
            }
        }
        if item.type == .gradientFill || item.type == .gradientStroke {
            if stroke { context.replacePathWithStrokedPath() }
            context.clip(using: fillRule)
            let stops = try #require(item.property("colors")?.base.gradient?.stops)
            let ramp = try svgRamp(stops.map(\.color), offsets: stops.map { CGFloat($0.offset) })
            let start = point("startPoint"), end = point("endPoint")
            let extend: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            if selected("type") == 0 {
                context.drawLinearGradient(ramp, start: start, end: end, options: extend)
            } else {
                context.drawRadialGradient(ramp, startCenter: start, startRadius: 0, endCenter: start,
                                           endRadius: hypot(end.x - start.x, end.y - start.y), options: extend)
            }
        } else {
            let color = svgColor(try #require(item.property("color")?.base.color))
            if stroke {
                context.setStrokeColor(color)
                context.strokePath()
            } else {
                context.setFillColor(color)
                context.fillPath(using: fillRule)
            }
        }
    }

    private func primitive(_ item: ShapeItem) throws -> CGPath {
        if item.type == .path { return Self.path(try #require(item.property("path")?.base.path)) }
        let size = try #require(item.property("size")?.base.vec2)
        let center = try #require(item.property("position")?.base.vec2)
        let box = CGRect(x: center.x - size.x / 2, y: center.y - size.y / 2, width: size.x, height: size.y)
        if item.type == .ellipse { return CGPath(ellipseIn: box, transform: nil) }
        let radius = item.property("roundness")?.base.number ?? 0
        return radius == 0 ? CGPath(rect: box, transform: nil)
            : CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    private static func path(_ source: BezierPath) -> CGPath {
        let path = CGMutablePath()
        for contour in source.contours {
            guard let first = contour.vertices.first else { continue }
            path.move(to: CGPoint(x: first.point.x, y: first.point.y))
            for i in 0..<contour.segmentCount {
                let curve = contour.segment(i)
                let destination = CGPoint(x: curve.p3.x, y: curve.p3.y)
                if curve.p0 == curve.p1 && curve.p2 == curve.p3 {
                    if i + 1 < contour.vertices.count || !contour.isClosed { path.addLine(to: destination) }
                } else {
                    path.addCurve(to: destination, control1: CGPoint(x: curve.p1.x, y: curve.p1.y),
                                  control2: CGPoint(x: curve.p2.x, y: curve.p2.y))
                }
            }
            if contour.isClosed { path.closeSubpath() }
        }
        return path
    }

    private func isolated(_ context: CGContext, opacity: Double, _ body: () throws -> Void) rethrows {
        context.saveGState()
        if opacity != 1 {
            context.setAlpha(opacity)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        defer {
            if opacity != 1 { context.endTransparencyLayer() }
            context.restoreGState()
        }
        try body()
    }
}

func svgPNG(_ context: CGContext, named name: String) throws {
    guard let directory = ProcessInfo.processInfo.environment["PHASMA_SVG_PICTURES"] else { return }
    let url = URL(fileURLWithPath: directory).appendingPathComponent(name + ".png")
    let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(writer, try #require(context.makeImage()), nil)
    #expect(CGImageDestinationFinalize(writer))
}

func svgPixel(_ context: CGContext, x: Int, y: Int) throws -> [UInt8] {
    let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    let start = (context.height - 1 - y) * context.bytesPerRow + x * 4
    return Array(UnsafeBufferPointer(start: bytes + start, count: 4))
}

func expectSVGPicture(_ actual: CGContext, matches expected: CGContext, name: String) throws {
    let a = try #require(actual.data).assumingMemoryBound(to: UInt8.self)
    let b = try #require(expected.data).assumingMemoryBound(to: UInt8.self)
    var interiorErrors = 0, edgeErrors = 0, maxError = 0
    for y in 0..<actual.height {
        for x in 0..<actual.width {
            let offsetA = y * actual.bytesPerRow + x * 4, offsetB = y * expected.bytesPerRow + x * 4
            let edge = (1...254).contains(Int(a[offsetA + 3])) || (1...254).contains(Int(b[offsetB + 3]))
            let delta = (0..<4).map { abs(Int(a[offsetA + $0]) - Int(b[offsetB + $0])) }.max() ?? 0
            maxError = max(maxError, delta)
            if edge && delta > 1 { edgeErrors += 1 }
            if !edge && delta != 0 { interiorErrors += 1 }
        }
    }
    #expect(interiorErrors == 0, "\(name) interior pixels, max channel error \(maxError)")
    #expect(edgeErrors == 0, "\(name) edge pixels, max channel error \(maxError)")
    try svgPNG(actual, named: "\(name)-import")
    try svgPNG(expected, named: "\(name)-reference")
}
