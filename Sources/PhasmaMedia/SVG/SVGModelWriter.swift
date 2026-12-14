import CoreGraphics
import Foundation
import PhasmaCore

final class SVGModelWriter {
    private let size: PixelSize
    private let frameRate: FrameRate
    private let duration: MediaTime
    private unowned let reader: SVGArtworkReader
    private var nested: [Composition] = []

    init(size: PixelSize, frameRate: FrameRate, duration: MediaTime, reader: SVGArtworkReader) {
        self.size = size
        self.frameRate = frameRate
        self.duration = duration
        self.reader = reader
    }

    func write(_ artwork: SVGGraphic) throws -> SVGImport {
        var main = composition(artwork.name)
        if artwork.needsIsolation || !artwork.clips.isEmpty {
            main.layers = try layer(artwork, parent: .identity, inheritedOpacity: 1)
        } else {
            main.layers = try layers(artwork.children, parent: artwork.transform, inheritedOpacity: artwork.opacity)
        }
        let compositions = [main] + nested
        var project = Project()
        project.compositions = compositions
        guard !project.validate().contains(where: { $0.severity == .error }) else {
            throw PhasmaError("The SVG artwork could not be converted into a valid composition.")
        }
        return SVGImport(compositionID: main.id, compositions: compositions, warnings: reader.warnings)
    }

    private func composition(_ name: String) -> Composition {
        Composition(name: name, size: size, frameRate: frameRate, duration: duration)
    }

    private func layers(_ nodes: [SVGGraphic], parent: CGAffineTransform, inheritedOpacity: Double) throws -> [Layer] {
        var result: [Layer] = []
        for node in nodes.reversed() {
            result += try layer(node, parent: parent, inheritedOpacity: inheritedOpacity)
        }
        return result
    }

    private func layer(_ node: SVGGraphic, parent: CGAffineTransform, inheritedOpacity: Double) throws -> [Layer] {
        let world = parent.composed(with: node.transform)
        var layer: Layer
        if node.needsIsolation || node.descendantNeedsLayers {
            var content = composition(node.name)
            let childOpacity = node.needsIsolation ? 1 : node.opacity * inheritedOpacity
            content.layers = try layers(node.children, parent: world, inheritedOpacity: childOpacity)
            nested.append(content)
            var transform = LayerTransform()
            transform.opacity = .number((node.needsIsolation ? node.opacity * inheritedOpacity : 1) * 100)
            layer = Layer(name: node.name, source: .precomp(compositionID: content.id), outPoint: duration, transform: transform)
        } else {
            // The node's own clip can be applied to its layer. Further clips require independent layers.
            let item = try group(node, pending: parent, inheritedOpacity: inheritedOpacity)
            layer = Layer(name: node.name, source: .shape(ShapeLayerData(contents: [item])), outPoint: duration)
        }

        var matte: Layer?
        for clip in node.clips {
            if clip.shapes.count == 1, let shape = clip.shapes.first,
               !shape.evenOdd, shape.path.contours.count == 1 {
                do {
                    let path = try shape.path.svgTransformed(world).svgChecked()
                    layer.masks.append(Mask(name: clip.name, path: path, mode: layer.masks.isEmpty ? .add : .intersect))
                } catch SVGSyntaxError.invalid {
                    reader.warn(node.element, "a clip that exceeds the supported coordinate range was left out")
                }
            } else {
                if let previous = matte {
                    var content = composition(node.name)
                    content.layers = [layer, previous]
                    nested.append(content)
                    layer = Layer(name: node.name, source: .precomp(compositionID: content.id), outPoint: duration)
                }
                var contents: [ShapeItem] = []
                for shape in clip.shapes.reversed() {
                    do {
                        let path = try shape.path.svgTransformed(world).svgChecked()
                        let geometry = ShapeItem(type: .path, properties: ["path": AnimatedProperty(.path(path))])
                        let fill = ShapeItem(type: .fill, properties: ["color": .color(.white),
                                                                      "fillRule": .numberChoice(shape.evenOdd ? 1 : 0)])
                        contents.append(ShapeItem(type: .group, name: clip.name, properties: [:], items: [geometry, fill]))
                    } catch SVGSyntaxError.invalid {
                        reader.warn(node.element, "clip geometry that exceeds the supported coordinate range was left out")
                    }
                }
                var provider = Layer(name: clip.name, source: .shape(ShapeLayerData(contents: contents)), outPoint: duration)
                provider.switches.isVisible = false
                layer.matte = TrackMatte(layerID: provider.id)
                matte = provider
            }
        }
        if let matte { return [layer, matte] }
        return [layer]
    }

    private func group(_ node: SVGGraphic, pending: CGAffineTransform, inheritedOpacity: Double) throws -> ShapeItem {
        let mapping = pending.composed(with: node.transform)
        let properties = mapping.svgGroupProperties
        let residual = properties == nil ? mapping : .identity
        let opacity = inheritedOpacity * node.opacity
        var values = properties ?? [:]
        var children: [ShapeItem]
        if let outline = node.outline {
            children = try items(outline, bake: residual, element: node.element)
            if opacity != 1 { values["opacity"] = .number(opacity * 100) }
        } else {
            // This group has disjoint or single-child content, so its opacity distributes over the children.
            children = try node.children.reversed().map {
                try group($0, pending: residual, inheritedOpacity: opacity)
            }
        }
        return ShapeItem(type: .group, name: node.name, properties: values, items: children)
    }

    private func items(_ outline: SVGGraphic.Outline, bake: CGAffineTransform, element: SVGElement) throws -> [ShapeItem] {
        var parts: [(path: ShapeItem?, paint: ShapeItem, wrappers: [[String: AnimatedProperty]])] = []
        for brush in outline.brushes {
            do {
                if let part = try painted(brush, geometry: outline.geometry, bake: bake, element: element) {
                    parts.append(part)
                }
            } catch SVGSyntaxError.invalid {
                reader.warn(element, "paint that exceeds the supported coordinate range was left out")
            }
        }
        let common: ShapeItem
        do {
            common = try outline.geometry.item(mappedBy: bake)
        } catch SVGSyntaxError.invalid {
            reader.warn(element, "path geometry that exceeds the supported coordinate range was left out")
            return []
        }
        if parts.allSatisfy({ $0.path == nil }) { return [common] + parts.map(\.paint) }
        // Different paths (a baked stroke or a gradient coordinate space) each need their own
        // paint scope. Rebuild the shared path per scope, so every item has a fresh model id.
        return try parts.map { part in
            let path = try part.path ?? outline.geometry.item(mappedBy: bake)
            let content = ShapeItem(type: .group, name: part.paint.name, properties: part.wrappers.last ?? [:],
                                    items: [path, part.paint])
            return part.wrappers.dropLast().reversed().reduce(content) { item, properties in
                ShapeItem(type: .group, name: part.paint.name, properties: properties, items: [item])
            }
        }
    }

    private func painted(_ brush: SVGBrush, geometry: SVGGeometry, bake: CGAffineTransform, element: SVGElement) throws
        -> (path: ShapeItem?, paint: ShapeItem, wrappers: [[String: AnimatedProperty]])? {
        var mapping = bake
        var stroke = brush.stroke
        var path = geometry.path
        var altered = false
        var wrappers: [[String: AnimatedProperty]] = []
        var values: [String: AnimatedProperty] = ["opacity": .number(brush.opacity * 100)]
        let isGradient: Bool
        switch brush.ink {
        case .solid(let color):
            guard color.alpha > 0 else { return nil }
            isGradient = false
            values["color"] = .color(color)
        case .linear(let gradient, let start, let end):
            isGradient = true
            guard let points = svgLinearGradient(start, end, mappedBy: bake) else { throw SVGSyntaxError.invalid }
            setGradient(gradient, radial: false, start: points.start, end: points.end, into: &values)
        case .radial(let gradient, let center, let radius, let space):
            isGradient = true
            let target = bake.composed(with: space)
            let start: Vec2, end: Vec2
            if let scale = target.svgUniformScale {
                start = target.svgPoint(center)
                end = start + Vec2(radius * scale, 0)
            } else {
                wrappers = try radialGroups(target)
                mapping = space.inverted()
                start = center
                end = center + Vec2(radius, 0)
                altered = true
            }
            guard [start.x, start.y, end.x, end.y].allSatisfy({ $0.isFinite && abs($0) <= 1e12 })
            else { throw SVGSyntaxError.invalid }
            setGradient(gradient, radial: true, start: start, end: end, into: &values)
        }

        if let line = stroke {
            let uniform = mapping.svgUniformScale
            let outline = uniform == nil || brush.needsStrokeOutline
            let dashed = !line.pattern.isEmpty
            let nativeDash = !isGradient && line.pattern.count == 2 && line.pattern[1] > 0
            if dashed {
                guard let cost = line.dashCost(path) else {
                    reader.warn(element, "the stroke dash pattern was too dense to import")
                    return nil
                }
                try reader.budget.spendGeometry(cost)
                if !nativeDash || outline {
                    path = line.dashed(path)
                    altered = true
                } else if geometry.primitive != nil {
                    altered = true // Use the SVG primitive's original start point for its dash phase.
                }
            }
            if outline {
                try reader.budget.spendGeometry(path.vertexCount * 8)
                path = BezierPath(svgCGPath: line.outlined(path.svgCGPath))
                altered = true
                stroke = nil
            } else if let uniform {
                let width = line.width * uniform
                guard width.isFinite else { throw SVGSyntaxError.invalid }
                values["width"] = .number(width)
                values["lineCap"] = .numberChoice(line.cap)
                values["lineJoin"] = .numberChoice(line.join)
                values["miterLimit"] = .number(line.miterLimit)
                if dashed && nativeDash {
                    let period = line.pattern[0] + line.pattern[1]
                    values["dash"] = .number(line.pattern[0] * uniform)
                    values["gap"] = .number(line.pattern[1] * uniform)
                    values["dashOffset"] = .number(line.offset.truncatingRemainder(dividingBy: period) * uniform)
                }
            }
        }
        if stroke == nil { values["fillRule"] = .numberChoice(brush.evenOdd ? 1 : 0) }
        let type: ShapeItemType = isGradient
            ? (stroke == nil ? .gradientFill : .gradientStroke) : (stroke == nil ? .fill : .stroke)
        let storedPath: ShapeItem?
        if altered {
            let mapped = try path.svgTransformed(mapping).svgChecked()
            storedPath = ShapeItem(type: .path, properties: ["path": AnimatedProperty(.path(mapped))])
        } else { storedPath = nil }
        return (storedPath, ShapeItem(type: type, properties: values), wrappers)
    }

    private func setGradient(_ gradient: Gradient, radial: Bool, start: Vec2, end: Vec2,
                             into values: inout [String: AnimatedProperty]) {
        values["type"] = .numberChoice(radial ? 1 : 0)
        values["startPoint"] = AnimatedProperty(.vec2(start))
        values["endPoint"] = AnimatedProperty(.vec2(end))
        values["colors"] = AnimatedProperty(.gradient(gradient))
    }

    private func radialGroups(_ transform: CGAffineTransform) throws -> [[String: AnimatedProperty]] {
        if let properties = transform.svgGroupProperties { return [properties] }
        // A radial gradient must keep its full affine map to stay elliptical. Split a large
        // shear into a larger x scale and a bounded shear, using two exact group transforms.
        let sx = hypot(transform.a, transform.b)
        guard sx > 0 else { throw SVGSyntaxError.invalid }
        let c = transform.a / sx, s = transform.b / sx
        let offAxis = c * transform.c + s * transform.d, sy = c * transform.d - s * transform.c
        let expanded = max(sx, abs(offAxis))
        let outer = CGAffineTransform(a: c * expanded, b: s * expanded, c: -s * sy, d: c * sy, tx: transform.tx, ty: transform.ty)
        let inner = CGAffineTransform(a: sx / expanded, b: 0, c: offAxis / expanded, d: 1, tx: 0, ty: 0)
        guard let a = outer.svgGroupProperties, let b = inner.svgGroupProperties else { throw SVGSyntaxError.invalid }
        return [a, b]
    }
}

private extension AnimatedProperty {
    static func numberChoice(_ index: Int) -> Self { Self(.choice(index)) }
}
