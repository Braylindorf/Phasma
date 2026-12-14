import CoreGraphics
import Foundation
import PhasmaCore

extension SVGArtworkReader {
    func brushes(for element: SVGElement, geometry: SVGGeometry, context: SVGReadContext) throws -> [SVGBrush] {
        let style = context.style
        let fillOpacity = style["fill-opacity"].flatMap(svgUnit) ?? 1
        let strokeOpacity = style["stroke-opacity"].flatMap(svgUnit) ?? 1
        var fill: SVGBrush?, stroke: SVGBrush?
        if element.name != "line", fillOpacity > 0,
           let ink = try paint(style["fill"] ?? "black", owner: element, geometry: geometry, context: context) {
            fill = SVGBrush(ink: ink, opacity: fillOpacity, evenOdd: style["fill-rule"] == "evenodd")
        }
        if strokeOpacity > 0,
           let ink = try paint(style["stroke"] ?? "none", owner: element, geometry: geometry, context: context) {
            do {
                if let line = try SVGStroke.read(style, viewport: context.viewport) {
                    stroke = SVGBrush(ink: ink, opacity: strokeOpacity, stroke: line)
                }
            } catch { warn(element, "invalid or unsupported stroke settings were left out") }
        }
        let strokeFirst = style["paint-order"]?.split(whereSeparator: \.isWhitespace).first == "stroke"
        return (strokeFirst ? [fill, stroke] : [stroke, fill]).compactMap { $0 }
    }

    private func paint(_ value: String, owner: SVGElement, geometry: SVGGeometry,
                       context: SVGReadContext) throws -> SVGInk? {
        if value == "none" { return nil }
        if let reference = svgReference(value) {
            if reference.target.first != "#" {
                warn(owner, "an external paint reference was left out")
            } else {
                let id = String(reference.target.dropFirst())
                if let target = definitions[id], target.name == "linearGradient" || target.name == "radialGradient" {
                    if let definition = try gradient(target, id: id, chain: []) {
                        try budget.spendGeometry(definition.stops.count)
                        do {
                            return try definition.ink(bounds: geometry.bounds, viewport: context.viewport) { warn(target, $0) }
                        } catch SVGSyntaxError.invalid {
                            warn(target, "invalid gradient geometry or units were left out")
                        }
                    }
                } else if let target = definitions[id] {
                    warn(target, "this element was left out")
                } else { warn(owner, "the referenced paint could not be found") }
            }
            return SVGColors.read(reference.fallback, current: context.style.currentColor).map(SVGInk.solid)
        }
        if let color = SVGColors.read(value, current: context.style.currentColor) { return .solid(color) }
        warn(owner, "an unsupported paint value was left out")
        return nil
    }

    private func gradient(_ node: SVGElement, id: String, chain: Set<String>) throws -> SVGGradientDefinition? {
        if let cached = gradientCache[id] { return cached }
        if failedGradients.contains(id) { return nil }
        guard !chain.contains(id), chain.count < 24 else {
            warn(node, "a cyclic or deeply nested gradient reference was left out")
            return nil
        }
        try budget.visit()
        var definition = SVGGradientDefinition(kind: node.name, attributes: [:])
        if let href = node.href?.svgTrimmed {
            if href.first == "#" {
                let parentID = String(href.dropFirst())
                if let parent = definitions[parentID], parent.name == "linearGradient" || parent.name == "radialGradient" {
                    if let inherited = try gradient(parent, id: parentID, chain: chain.union([id])) {
                        definition = inherited
                        if node.name != inherited.kind {
                            definition.kind = node.name
                            let common = Set(["gradientUnits", "gradientTransform", "spreadMethod"])
                            definition.attributes = definition.attributes.filter { common.contains($0.key) }
                        }
                    }
                } else { warn(node, "the gradient reference could not be found") }
            } else { warn(node, "an external gradient reference was left out") }
        }
        for key in ["gradientUnits", "gradientTransform", "spreadMethod", "x1", "y1", "x2", "y2",
                    "cx", "cy", "r", "fx", "fy", "fr"] {
            if let value = node.attributes[key] { definition.attributes[key] = value.svgTrimmed }
        }
        let local = node.children.filter { $0.name == "stop" }
        if !local.isEmpty { definition.stopElements = local }
        // SVG 2 clones the template's stop elements into the referencing gradient.
        // They inherit CSS from the gradient that will actually paint the artwork.
        definition.stops = try gradientStops(definition.stopElements, inherited: definitionStyle(node))
        if definition.stopElements.isEmpty {
            failedGradients.insert(id)
            return nil
        }
        gradientCache[id] = definition
        return definition
    }

    private func gradientStops(_ elements: [SVGElement], inherited: SVGStyle) throws -> [GradientStop] {
        try budget.spendGeometry(elements.count)
        var stops: [GradientStop] = []
        var previous = 0.0
        for stop in elements {
            let style = styled(stop, inherited: inherited)
            guard let offset = svgUnit(stop.attributes["offset"] ?? "0"),
                  var color = SVGColors.read(style["stop-color"] ?? "black", current: style.currentColor),
                  let opacity = svgUnit(style["stop-opacity"] ?? "1") else {
                warn(stop, "an invalid gradient stop was left out")
                continue
            }
            previous = max(previous, offset)
            color.alpha *= opacity
            stops.append(GradientStop(offset: previous, color: color))
        }
        return stops
    }

    // https://www.w3.org/TR/css-masking-1/#SVGClipPathElement
    func clip(for graphic: SVGGraphic, context: SVGReadContext, depth: Int) throws -> SVGClip? {
        guard let value = context.style["clip-path"], value != "none" else { return nil }
        let owner = graphic.element
        guard let reference = svgReference(value) else {
            warn(owner, "an unsupported clip path was left out")
            return nil
        }
        guard reference.target.first == "#" else {
            warn(owner, "an external clip reference was left out")
            return nil
        }
        let id = String(reference.target.dropFirst())
        guard let element = definitions[id], element.name == "clipPath" else {
            warn(owner, "the referenced clip path could not be found")
            return nil
        }
        var clipContext = context
        let parentStyle = element.parent.map { definitionStyle($0) } ?? SVGStyle()
        clipContext.style = styled(element, inherited: parentStyle)
        let name = element.displayName("Clip Path")
        if let nested = clipContext.style["clip-path"], nested != "none" {
            warn(element, "a nested clip-path was left out")
        }
        if clipContext.style["display"] == "none" { return SVGClip(name: name, shapes: []) }
        do {
            var units = CGAffineTransform.identity
            switch element.attributes["clipPathUnits"] ?? "userSpaceOnUse" {
            case "objectBoundingBox":
                let box = try graphic.geometryBounds(budget: budget)
                guard !box.isNull, box.width > 0, box.height > 0 else { return SVGClip(name: name, shapes: []) }
                units = CGAffineTransform(a: box.width, b: 0, c: 0, d: box.height, tx: box.minX, ty: box.minY)
                clipContext.viewport = SVGViewport(width: 1, height: 1)
            case "userSpaceOnUse": break
            default: throw SVGSyntaxError.invalid
            }
            let mapping = try units.composed(with: transform(for: element, style: clipContext.style))
            var shapes: [SVGClip.Shape] = []
            for child in element.children {
                try clipShapes(child, mappedBy: mapping, context: clipContext, depth: depth + 1, into: &shapes)
            }
            return SVGClip(name: name, shapes: shapes)
        } catch SVGSyntaxError.invalid {
            warn(element, "invalid clip path geometry or units were left out")
            return nil
        }
    }

    private func clipShapes(_ element: SVGElement, mappedBy parent: CGAffineTransform,
                            context: SVGReadContext, depth: Int, into shapes: inout [SVGClip.Shape]) throws {
        try budget.visit()
        try budget.spendSource(element.attributeBytes)
        guard depth < 96 else { warn(element, "the clip nesting limit was reached"); return }
        if ["title", "desc", "metadata", "style"].contains(element.name) { return }
        var context = context
        context.style = styled(element, inherited: context.style)
        if context.style["display"] == "none" { return }
        if let clip = context.style["clip-path"], clip != "none" { warn(element, "a nested clip-path was left out") }
        do {
            var mapping = try parent.composed(with: transform(for: element, style: context.style))
            guard mapping.svgFinite else { throw SVGSyntaxError.invalid }
            if mapping.svgDeterminant == 0 { return }
            switch element.name {
            case "g":
                for child in element.children {
                    try clipShapes(child, mappedBy: mapping, context: context, depth: depth + 1, into: &shapes)
                }
            case "use":
                guard let target = useTarget(element, chain: context.uses) else { return }
                if let id = target.id { context.uses.insert(id) }
                let x = try svgLength(context.style["x"] ?? "0", relativeTo: context.viewport.width)
                let y = try svgLength(context.style["y"] ?? "0", relativeTo: context.viewport.height)
                mapping = mapping.composed(with: CGAffineTransform(translationX: x, y: y))
                try clipShapes(target, mappedBy: mapping, context: context, depth: depth + 1, into: &shapes)
            case "path", "rect", "circle", "ellipse", "polyline", "polygon":
                if !context.style.isHidden {
                    context.world = context.world.composed(with: mapping)
                    if let geometry = try readGeometry(element, context: context) {
                        var path = try geometry.path.svgTransformed(mapping).svgChecked()
                        for i in path.contours.indices { path.contours[i].isClosed = true }
                        shapes.append(SVGClip.Shape(path: path, evenOdd: context.style["clip-rule"] == "evenodd"))
                    }
                }
            case "line": break // A line has no interior.
            default: warn(element, "this clip element was left out")
            }
        } catch SVGSyntaxError.invalid {
            warn(element, "invalid clip geometry was left out")
        }
    }
}
