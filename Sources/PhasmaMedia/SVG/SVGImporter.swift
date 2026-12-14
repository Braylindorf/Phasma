import CoreGraphics
import Foundation
import PhasmaCore

enum SVGImporter {
    static func looksLikeSVG(_ url: URL) -> Bool {
        (try? SVGDocument.read(url)) != nil
    }

    static func read(_ url: URL, frameRate: FrameRate, duration: MediaTime) throws -> SVGImport {
        let root = try SVGDocument.read(url)
        guard duration > .zero, duration.ticks <= Int64.max / 4 else {
            throw PhasmaError("The SVG composition needs a valid positive duration.")
        }
        let reader = SVGArtworkReader(root: root)
        do {
            return try reader.read(name: url.deletingPathExtension().lastPathComponent,
                                   frameRate: frameRate, duration: duration)
        } catch SVGSyntaxError.limit {
            throw PhasmaError("The SVG file is too complex to import.")
        } catch SVGSyntaxError.invalid {
            throw PhasmaError("The SVG file has an invalid viewport or artwork geometry.")
        }
    }
}

final class SVGArtworkReader {
    let root: SVGElement
    let budget = SVGBudget()
    var definitions: [String: SVGElement] = [:]
    var sheet = SVGStyleSheet()
    var gradientCache: [String: SVGGradientDefinition] = [:]
    var failedGradients = Set<String>()
    var definitionStyles: [ObjectIdentifier: SVGStyle] = [:]
    var warnings: [String] = []
    private var distinctWarnings = Set<String>()

    init(root: SVGElement) {
        self.root = root
        let unsupported: Set<String> = ["image", "text", "foreignObject", "animate", "animateColor", "animateMotion",
                                        "animateTransform", "set", "discard", "pattern", "mask", "filter", "marker", "script"]
        var pending = [root]
        while let element = pending.popLast() {
            if let id = element.id, !id.isEmpty {
                if definitions[id] == nil { definitions[id] = element }
                else { warn(element, "a duplicate id was ignored for local references") }
            }
            if element.name == "style", !sheet.add(element.text) { warn(element, "some CSS selectors could not be imported") }
            if unsupported.contains(element.name) { warn(element, "this element was left out") }
            pending.append(contentsOf: element.children.reversed())
        }
    }

    func warn(_ element: SVGElement, _ reason: String) {
        let message = "In \(element.description), \(reason)."
        if warnings.count < 1_000, distinctWarnings.insert(message).inserted {
            warnings.append(message)
        } else if warnings.count == 1_000 {
            warnings.append("Additional SVG import warnings were omitted.")
        }
    }

    func styled(_ element: SVGElement, inherited: SVGStyle) -> SVGStyle {
        inherited.applying(sheet.declarations(for: element))
    }

    func definitionStyle(_ element: SVGElement) -> SVGStyle {
        let key = ObjectIdentifier(element)
        if let style = definitionStyles[key] { return style }
        let parent = element.parent.map { definitionStyle($0) } ?? SVGStyle()
        let style = styled(element, inherited: parent)
        definitionStyles[key] = style
        return style
    }

    func read(name: String, frameRate: FrameRate, duration: MediaTime) throws -> SVGImport {
        let style = styled(root, inherited: SVGStyle())
        let box = try SVGViewport.viewBox(root.attributes["viewBox"])
        let w = style["width"].flatMap { $0 == "auto" ? nil : $0 }
        let h = style["height"].flatMap { $0 == "auto" ? nil : $0 }
        let baseWidth = box.map { Double($0.width) } ?? 300
        let baseHeight = box.map { Double($0.height) } ?? 150
        let width = try w.map { try svgLength($0, relativeTo: baseWidth) }
        let height = try h.map { try svgLength($0, relativeTo: baseHeight) }
        let inferredWidth = height.map { $0 * (baseWidth / baseHeight) }
        let inferredHeight = width.map { $0 * (baseHeight / baseWidth) }
        let pixelWidth = width ?? (box == nil ? nil : inferredWidth) ?? baseWidth
        let pixelHeight = height ?? (box == nil ? nil : inferredHeight) ?? baseHeight
        guard pixelWidth >= 0.5, pixelHeight >= 0.5, pixelWidth <= 32_768, pixelHeight <= 32_768 else {
            throw PhasmaError("The SVG viewport has an unsupported width or height.")
        }
        let size = PixelSize(width: Int(pixelWidth.rounded()), height: Int(pixelHeight.rounded()))
        let canvas = SVGViewport(width: pixelWidth, height: pixelHeight)
        let viewport = SVGViewport(width: box.map { Double($0.width) } ?? canvas.width, height: box.map { Double($0.height) } ?? canvas.height)
        let mapping = try canvas.mapping(from: box, aspectRatio: root.attributes["preserveAspectRatio"])
        let rootTransform = try transform(for: root, style: style).composed(with: mapping)
        let context = SVGReadContext(style: style, viewport: viewport, world: rootTransform)
        var artwork = SVGGraphic(name: root.displayName(name), element: root, transform: rootTransform, opacity: style.opacity)
        warnAboutPresentation(root, style: style)
        if style["display"] != "none", style.opacity > 0, rootTransform.svgDeterminant != 0 {
            artwork.children = try children(of: root, context: context, depth: 0)
            artwork.measure()
            if let clip = try clip(for: artwork, context: context, depth: 0) { artwork.clips.append(clip) }
        }
        let writer = SVGModelWriter(size: size, frameRate: frameRate, duration: duration, reader: self)
        return try writer.write(artwork)
    }

    func transform(for element: SVGElement, style: SVGStyle) throws -> CGAffineTransform {
        if let origin = style["transform-origin"], origin != "0" && origin != "0 0" {
            warn(element, "CSS transform-origin was left out")
        }
        return try .svgTransform(style["transform"])
    }

    func warnAboutPresentation(_ element: SVGElement, style: SVGStyle) {
        let features = ["filter", "mask", "mix-blend-mode", "marker", "marker-start", "marker-mid",
                        "marker-end", "vector-effect"]
        for feature in features {
            if let value = style[feature], value != "none", feature != "mix-blend-mode" || value != "normal" {
                warn(element, "\(feature) was left out")
            }
        }
        if let text = style["opacity"], svgUnit(text) == nil { warn(element, "invalid opacity was left out") }
        if element.attributes["pathLength"] != nil { warn(element, "pathLength scaling was left out") }
    }
}

struct SVGReadContext {
    var style: SVGStyle
    var viewport: SVGViewport
    var world: CGAffineTransform
    var uses: Set<String> = []
}
