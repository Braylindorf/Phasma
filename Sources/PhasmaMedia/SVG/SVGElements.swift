import CoreGraphics
import Foundation
import PhasmaCore

extension SVGArtworkReader {
    private static let geometryNames: Set<String> = ["path", "rect", "circle", "ellipse", "line", "polyline", "polygon"]
    private static let metadata: Set<String> = ["title", "desc", "metadata", "style", "namedview", "sodipodi:namedview"]
    private static let definitionNames: Set<String> = ["defs", "symbol", "linearGradient", "radialGradient", "clipPath", "stop"]

    func children(of element: SVGElement, context: SVGReadContext, depth: Int) throws -> [SVGGraphic] {
        var result: [SVGGraphic] = []
        for child in element.children {
            if let graphic = try graphic(child, context: context, ordinal: result.count + 1, depth: depth + 1) {
                result.append(graphic)
            }
        }
        return result
    }

    private func graphic(_ element: SVGElement, context: SVGReadContext, ordinal: Int, depth: Int,
                         instanceSize: SVGViewport? = nil) throws -> SVGGraphic? {
        try budget.visit()
        try budget.spendSource(element.attributeBytes)
        guard depth < 96 else { warn(element, "the reference and group nesting limit was reached"); return nil }
        if Self.metadata.contains(element.name) { return nil }
        if Self.definitionNames.contains(element.name), instanceSize == nil { return nil }
        let style = styled(element, inherited: context.style)
        if style["display"] == "none" || style.opacity == 0 { return nil }
        let isGeometry = Self.geometryNames.contains(element.name)
        let isGroup = ["g", "a", "svg", "symbol", "use"].contains(element.name)
        guard isGeometry || isGroup else {
            warn(element, "this element was left out")
            return nil
        }
        warnAboutPresentation(element, style: style)
        if isGeometry && style.isHidden { return nil }

        do {
            var context = context
            context.style = style
            var local = try transform(for: element, style: style)
            var viewportClip: CGRect?
            if element.name == "use" {
                // SVG 2 appends x/y to the use transform itself, including for its own clip.
                // https://www.w3.org/TR/SVG2/struct.html#UseLayout
                let x = try svgLength(style["x"] ?? "0", relativeTo: context.viewport.width)
                let y = try svgLength(style["y"] ?? "0", relativeTo: context.viewport.height)
                local = local.composed(with: CGAffineTransform(translationX: x, y: y))
            } else if element.name == "svg" || element.name == "symbol" {
                let canvas = try instanceSize ?? containerSize(style, relativeTo: context.viewport)
                guard canvas.width > 0, canvas.height > 0 else { return nil }
                let x = try svgLength(style["x"] ?? "0", relativeTo: context.viewport.width)
                let y = try svgLength(style["y"] ?? "0", relativeTo: context.viewport.height)
                let box = try SVGViewport.viewBox(element.attributes["viewBox"])
                let map = try canvas.mapping(from: box, aspectRatio: element.attributes["preserveAspectRatio"])
                if style["overflow"] != "visible" {
                    viewportClip = CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height).applying(map.inverted())
                }
                local = local.composed(with: CGAffineTransform(translationX: x, y: y)).composed(with: map)
                context.viewport = SVGViewport(width: box.map { Double($0.width) } ?? canvas.width, height: box.map { Double($0.height) } ?? canvas.height)
            }
            context.world = context.world.composed(with: local)
            guard context.world.svgFinite, context.world.svgScaleBound.isFinite,
                  context.world.svgDeterminant.isFinite else { throw SVGSyntaxError.invalid }
            if context.world.svgDeterminant == 0 { return nil }
            let name = element.displayName("\(isGroup ? "Group" : "Path") \(ordinal)")
            var node = SVGGraphic(name: name, element: element, transform: local, opacity: style.opacity)
            if isGeometry {
                guard let geometry = try readGeometry(element, context: context) else { return nil }
                let paints = try brushes(for: element, geometry: geometry, context: context)
                node.outline = .init(geometry: geometry, brushes: paints)
            } else if element.name == "use" {
                if let clone = try use(element, context: context, depth: depth) { node.children = [clone] }
                else { return nil }
            } else { node.children = try children(of: element, context: context, depth: depth) }
            node.measure()
            if let clip = try clip(for: node, context: context, depth: depth) { node.clips.append(clip) }
            if let viewportClip, !node.paintedBounds.isNull, !viewportClip.contains(node.paintedBounds) {
                node.clips.append(.viewport(viewportClip))
            }
            return node
        } catch SVGSyntaxError.invalid {
            warn(element, "invalid SVG geometry, units, or a transform were left out")
            return nil
        }
    }

    func readGeometry(_ element: SVGElement, context: SVGReadContext) throws -> SVGGeometry? {
        let bytes = (context.style["d"] ?? element.attributes["points"])?.utf8.count ?? 0
        try budget.spendSource(bytes)
        let result: SVGGeometry?
        do {
            let magnitude = max(context.world.svgScaleBound, 1)
            result = try SVGGeometry.read(element, style: context.style, viewport: context.viewport,
                                          scaleBound: magnitude, vertexLimit: 25_000)
        } catch SVGSyntaxError.limit {
            warn(element, "the path exceeded the SVG geometry limit")
            return nil
        }
        if let result { try budget.spendGeometry(result.path.vertexCount) }
        return result
    }

    private func containerSize(_ style: SVGStyle, relativeTo viewport: SVGViewport) throws -> SVGViewport {
        func coordinate(_ text: String?, _ basis: Double) throws -> Double {
            guard let text, text != "auto" else { return basis }
            let length = try svgLength(text, relativeTo: basis)
            guard length <= 1e12 else { throw SVGSyntaxError.invalid }
            return length
        }
        return try SVGViewport(width: coordinate(style["width"], viewport.width),
                               height: coordinate(style["height"], viewport.height))
    }

    private func use(_ element: SVGElement, context: SVGReadContext, depth: Int) throws -> SVGGraphic? {
        guard let target = useTarget(element, chain: context.uses) else { return nil }
        var context = context
        if let id = target.id { context.uses.insert(id) }
        var instanceSize: SVGViewport?
        if target.name == "symbol" || target.name == "svg" {
            let targetStyle = styled(target, inherited: context.style)
            var values: [String: String] = [:]
            for key in ["width", "height"] {
                values[key] = context.style[key].flatMap { $0 == "auto" ? nil : $0 } ?? targetStyle[key]
            }
            instanceSize = try containerSize(SVGStyle().applying(values), relativeTo: context.viewport)
        }
        return try graphic(target, context: context, ordinal: 1, depth: depth + 1, instanceSize: instanceSize)
    }

    func useTarget(_ element: SVGElement, chain: Set<String>) -> SVGElement? {
        guard let reference = element.href?.svgTrimmed, !reference.isEmpty else {
            warn(element, "the use element has no target")
            return nil
        }
        guard reference.first == "#" else {
            warn(element, "an external use reference was left out")
            return nil
        }
        let id = String(reference.dropFirst())
        guard !chain.contains(id), chain.count < 24 else {
            warn(element, "a cyclic or deeply nested use reference was left out")
            return nil
        }
        guard let target = definitions[id] else {
            warn(element, "the use target could not be found")
            return nil
        }
        var ancestor: SVGElement? = element
        while let node = ancestor {
            if node === target {
                warn(element, "a cyclic or deeply nested use reference was left out")
                return nil
            }
            ancestor = node.parent
        }
        return target
    }
}
