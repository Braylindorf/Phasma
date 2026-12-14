import CoreGraphics
import Foundation
import PhasmaCore

final class SVGBudget {
    private var elements = 0
    private var geometry = 0
    private var sourceBytes = 0

    func visit() throws {
        elements += 1
        guard elements <= 60_000 else { throw SVGSyntaxError.limit }
    }

    func spendGeometry(_ count: Int) throws {
        geometry += count
        guard geometry <= 1_000_000 else { throw SVGSyntaxError.limit }
    }

    func spendSource(_ count: Int) throws {
        sourceBytes += count
        guard sourceBytes <= 32 * 1_024 * 1_024 else { throw SVGSyntaxError.limit }
    }
}

struct SVGClip {
    struct Shape {
        let path: BezierPath
        let evenOdd: Bool
    }

    let name: String
    var shapes: [Shape]

    static func viewport(_ box: CGRect) -> Self {
        let rect = Rect(x: box.minX, y: box.minY, width: box.width, height: box.height)
        return Self(name: "SVG Viewport", shapes: [Shape(path: .rectangle(rect), evenOdd: false)])
    }
}

struct SVGGraphic {
    struct Outline {
        let geometry: SVGGeometry
        let brushes: [SVGBrush] // Top first, as in a shape group.
    }

    let name: String
    let element: SVGElement
    var transform: CGAffineTransform = .identity
    var opacity: Double = 1
    var outline: Outline?
    var children: [Self] = [] // SVG order, back first.
    var clips: [SVGClip] = []
    var paintedBounds = CGRect.null // Conservative bounds, in this node's coordinates.
    var needsIsolation = false
    var descendantNeedsLayers = false

    mutating func measure() {
        if let outline {
            paintedBounds = outline.geometry.bounds
            for brush in outline.brushes {
                if let stroke = brush.stroke {
                    let extensionFactor = stroke.join == 0 ? max(2, stroke.miterLimit) : 2
                    let expansion = min(1e12, stroke.width * extensionFactor / 2)
                    paintedBounds = paintedBounds.insetBy(dx: -expansion, dy: -expansion)
                }
            }
        } else {
            for child in children {
                paintedBounds = paintedBounds.union(child.paintedBounds.applying(child.transform))
            }
            needsIsolation = opacity < 1 && Self.mayOverlap(children)
            descendantNeedsLayers = children.contains { $0.needsIsolation || !$0.clips.isEmpty || $0.descendantNeedsLayers }
        }
    }

    func geometryBounds(budget: SVGBudget, mappedBy transform: CGAffineTransform = .identity) throws -> CGRect {
        if let outline {
            if transform.isIdentity { return outline.geometry.bounds }
            try budget.spendGeometry(outline.geometry.path.vertexCount)
            return outline.geometry.path.svgTransformed(transform).svgCGPath.boundingBoxOfPath
        }
        var bounds = CGRect.null
        for child in children {
            let childTransform = transform.composed(with: child.transform)
            bounds = try bounds.union(child.geometryBounds(budget: budget, mappedBy: childTransform))
        }
        return bounds
    }

    private static func mayOverlap(_ children: [Self]) -> Bool {
        // Bound the sweep work. A dense arrangement with uncertain overlap needs isolation.
        guard children.count > 1 else { return false }
        let boxes = children.map { $0.paintedBounds.applying($0.transform) }.filter { !$0.isNull }
            .sorted { $0.minX < $1.minX }
        var active: [CGRect] = []
        var comparisons = 0
        for box in boxes {
            active.removeAll { $0.maxX < box.minX }
            comparisons += active.count
            if comparisons > 32_768 || active.contains(where: { $0.minY <= box.maxY && box.minY <= $0.maxY }) { return true }
            active.append(box)
        }
        return false
    }
}
