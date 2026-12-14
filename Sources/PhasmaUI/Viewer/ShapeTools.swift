// OWNER: Viewer workstream. The shape tools (Q cycles rectangle, rounded rectangle, ellipse, polygon,
// star): a drag draws a mask on the selected layer (in its own pixels, through the inverse of its
// world matrix), or a shape — a new group in the selected shape layer, or a new shape layer — with
// the toolbar's fill and stroke.
import Foundation
import PhasmaCore
import simd

/// How the shape tools choose between a mask and a shape (the toolbar's control).
public enum ShapeToolMode: String, Hashable, Sendable, CaseIterable {
    /// A shape layer selected: a shape in it. Another layer selected: a mask on it. Nothing: a new shape layer.
    case automatic
    /// Always a mask on the selected layer (a new shape layer when nothing is selected).
    case mask
    /// Always a shape: in the selected shape layer, or a new shape layer.
    case shape
}

enum ShapeKind: Hashable, CaseIterable {
    case rectangle, roundedRectangle, ellipse, polygon, star

    init?(_ tool: Tool) {
        switch tool {
        case .rectangle: self = .rectangle
        case .roundedRectangle: self = .roundedRectangle
        case .ellipse: self = .ellipse
        case .polygon: self = .polygon
        case .star: self = .star
        default: return nil
        }
    }

    var name: String {
        switch self {
        case .rectangle: "Rectangle"
        case .roundedRectangle: "Rounded Rectangle"
        case .ellipse: "Ellipse"
        case .polygon: "Polygon"
        case .star: "Star"
        }
    }

    var isPolystar: Bool { self == .polygon || self == .star }
}

/// A shape tool drag in progress, in the target's own space (layer pixels for a mask or a group in a
/// selected shape layer; the new layer's pixels for a new shape layer).
struct ShapeDraft: Hashable {
    var kind: ShapeKind
    var start: Vec2
    var current: Vec2
    /// ⌥: from the centre (polystars always are).
    var fromCentre = false
    /// ⇧: a square or circle.
    var constrained = false
    /// Arrow keys while dragging: corner roundness (rounded rectangles) in pixels, point count (polystars).
    var roundness: Double?
    var points = 5

    /// The rectangle the drag covers (for rectangles and ellipses).
    var rect: Rect {
        var d = current - start
        if constrained {
            let side = max(abs(d.x), abs(d.y))
            d = Vec2(d.x < 0 ? -side : side, d.y < 0 ? -side : side)
        }
        return fromCentre ? Rect(from: start - d, to: start + d) : Rect(from: start, to: start + d)
    }

    var effectiveRoundness: Double {
        let r = rect
        return min(max(roundness ?? min(r.width, r.height) / 8, 0), min(r.width, r.height) / 2)
    }

    /// Polystar: outer radius and rotation (a point toward the pointer).
    var radius: Double { simd_length(current - start) }
    var rotation: Double { simd_length(current - start) > 1e-9 ? Geometry2D.angle(current - start) + 90 : 0 }

    var isEmpty: Bool { kind.isPolystar ? radius < 0.5 : (rect.width < 0.5 || rect.height < 0.5) }

    /// The drawn outline as a Bézier path (what a mask stores, and what the overlay previews).
    var bezier: BezierPath {
        switch kind {
        case .rectangle: return .rectangle(rect)
        case .roundedRectangle: return ShapeTools.roundedRectangle(rect, radius: effectiveRoundness)
        case .ellipse: return .ellipse(in: rect)
        case .polygon, .star:
            return ShapeTools.polystar(center: start, points: points, outer: radius, inner: kind == .star ? radius / 2 : radius,
                                       rotation: rotation, star: kind == .star)
        }
    }
}

enum ShapeTools {
    /// What a shape tool drag makes for this session's selection and the toolbar's mode.
    static func target(for session: EditorSession) -> ShapeToolTarget {
        guard let composition = session.composition else { return .newShapeLayer }
        return target(selection: session.selection.layerIDs, in: composition, mode: session.viewerState.shapeToolMode)
    }

    static func target(selection: Set<UUID>, in composition: Composition, mode: ShapeToolMode) -> ShapeToolTarget {
        // The top-most selected layer that can carry a mask.
        guard let layer = composition.layers.first(where: { selection.contains($0.id) && canTakeMask($0) && !$0.switches.isLocked }) else {
            return .newShapeLayer
        }
        let isShape = layer.source.shape != nil
        switch mode {
        case .automatic: return isShape ? .shapeGroup(layerID: layer.id) : .mask(layerID: layer.id)
        case .mask: return .mask(layerID: layer.id)
        case .shape: return isShape ? .shapeGroup(layerID: layer.id) : .newShapeLayer
        }
    }

    /// Layers with a picture of their own can take masks (not nulls or cameras).
    static func canTakeMask(_ layer: Layer) -> Bool { layer.source.hasPicture }

    private static let maskLabels: [LabelColor] = [.yellow, .blue, .magenta, .green, .mango, .cerulean, .rose, .teal]

    /// Applies a drag (already in the target's space). `ids` are the new layer's id (used only for a
    /// new shape layer) and the new mask's or group's id, so every preview of one drag makes the same
    /// objects. Returns the edited composition, the layer that changed, and the new mask or group's id.
    static func apply(_ draft: ShapeDraft, target: ShapeToolTarget, to base: Composition, fill: RGBAColor?, stroke: RGBAColor?,
                      strokeWidth: Double, ids: (UUID, UUID) = (UUID(), UUID())) -> (composition: Composition, layerID: UUID, itemID: UUID)? {
        guard !draft.isEmpty else { return nil }
        var result = base
        switch target {
        case .mask(let layerID):
            guard let layer = base.layer(layerID) else { return nil }
            var mask = Mask(id: ids.1, name: "Mask \(layer.masks.count + 1)", path: draft.bezier)
            mask.label = maskLabels[layer.masks.count % maskLabels.count]
            result.addMask(mask, to: layerID)
            return (result, layerID, mask.id)
        case .shapeGroup(let layerID):
            guard let layer = base.layer(layerID), case .shape(let data) = layer.source else { return nil }
            let count = data.contents.filter { $0.name.hasPrefix(draft.kind.name) }.count
            var group = shapeGroup(draft, name: "\(draft.kind.name) \(count + 1)", fill: fill, stroke: stroke, strokeWidth: strokeWidth)
            group.id = ids.1
            result.insertShapeItem(group, into: [], at: 0, layer: layerID)
            return (result, layerID, group.id)
        case .newShapeLayer:
            var group = shapeGroup(draft, name: "\(draft.kind.name) 1", fill: fill, stroke: stroke, strokeWidth: strokeWidth)
            group.id = ids.1
            var layer = Layer.shape(ShapeLayerData(contents: [group]), in: base)
            layer.id = ids.0
            result.insertLayer(layer)
            return (result, layer.id, group.id)
        }
    }

    /// A group holding the parametric path item at the drag's place, then a stroke and a fill, the
    /// way After Effects' shape tools build one: the group's position is the shape's centre.
    static func shapeGroup(_ draft: ShapeDraft, name: String, fill: RGBAColor?, stroke: RGBAColor?, strokeWidth: Double) -> ShapeItem {
        var path: ShapeItem
        let center: Vec2
        switch draft.kind {
        case .rectangle, .roundedRectangle:
            let r = draft.rect
            center = r.center
            path = ShapeItem(type: .rectangle)
            path.properties["size"] = .vec2(r.width, r.height)
            path.properties["position"] = .vec2(0, 0, spatial: true)
            path.properties["roundness"] = .number(draft.kind == .roundedRectangle ? draft.effectiveRoundness : 0)
        case .ellipse:
            let r = draft.rect
            center = r.center
            path = ShapeItem(type: .ellipse)
            path.properties["size"] = .vec2(r.width, r.height)
            path.properties["position"] = .vec2(0, 0, spatial: true)
        case .polygon, .star:
            center = draft.start
            path = ShapeItem(type: .polystar)
            path.properties["type"] = AnimatedProperty(.choice(draft.kind == .star ? 0 : 1))
            path.properties["points"] = .number(Double(draft.points))
            path.properties["position"] = .vec2(0, 0, spatial: true)
            path.properties["rotation"] = .number(draft.rotation)
            path.properties["outerRadius"] = .number(draft.radius)
            path.properties["innerRadius"] = .number(draft.kind == .star ? draft.radius / 2 : draft.radius)
        }
        var items = [path]
        if let stroke {
            var item = ShapeItem(type: .stroke)
            item.properties["color"] = .color(stroke)
            item.properties["width"] = .number(strokeWidth)
            items.append(item)
        }
        if let fill {
            var item = ShapeItem(type: .fill)
            item.properties["color"] = .color(fill)
            items.append(item)
        }
        var group = ShapeItem(type: .group, name: name, items: items)
        group.properties["position"] = .vec2(center.x, center.y, spatial: true)
        return group
    }

    // MARK: Bézier outlines

    /// A rectangle with circular corners of `radius`, clockwise from the top edge's left end.
    static func roundedRectangle(_ rect: Rect, radius: Double) -> BezierPath {
        let r = min(max(radius, 0), min(rect.width, rect.height) / 2)
        guard r > 0 else { return .rectangle(rect) }
        let k = 0.5522847498307936 * r
        let x0 = rect.minX, x1 = rect.maxX, y0 = rect.minY, y1 = rect.maxY
        return BezierPath(vertices: [
            PathVertex(Vec2(x0 + r, y0), inTangent: Vec2(-k, 0)),
            PathVertex(Vec2(x1 - r, y0), outTangent: Vec2(k, 0)),
            PathVertex(Vec2(x1, y0 + r), inTangent: Vec2(0, -k)),
            PathVertex(Vec2(x1, y1 - r), outTangent: Vec2(0, k)),
            PathVertex(Vec2(x1 - r, y1), inTangent: Vec2(k, 0)),
            PathVertex(Vec2(x0 + r, y1), outTangent: Vec2(-k, 0)),
            PathVertex(Vec2(x0, y1 - r), inTangent: Vec2(0, k)),
            PathVertex(Vec2(x0, y0 + r), outTangent: Vec2(0, -k)),
        ])
    }

    /// A polygon or star: `points` outer vertices starting `rotation` degrees clockwise from straight up.
    static func polystar(center: Vec2, points: Int, outer: Double, inner: Double, rotation: Double, star: Bool) -> BezierPath {
        let n = max(points, 3)
        let count = star ? n * 2 : n
        let start = (rotation - 90) * .pi / 180
        return BezierPath(vertices: (0..<count).map { i in
            let radius = star && i % 2 == 1 ? inner : outer
            let angle = start + Double(i) * 2 * .pi / Double(count)
            return PathVertex(Vec2(center.x + cos(angle) * radius, center.y + sin(angle) * radius))
        })
    }

    /// The draft a double-click on a shape tool makes: the whole layer (a mask) or the whole composition.
    static func fullSizeDraft(_ kind: ShapeKind, bounds: Rect) -> ShapeDraft {
        if kind.isPolystar {
            let c = bounds.center
            return ShapeDraft(kind: kind, start: c, current: Vec2(c.x, c.y - min(bounds.width, bounds.height) / 2))
        }
        return ShapeDraft(kind: kind, start: Vec2(bounds.minX, bounds.minY), current: Vec2(bounds.maxX, bounds.maxY))
    }
}
