// OWNER: Viewer workstream. The Pen tool (G): click for corner points, drag for smooth points, click
// the first point to close. The path in progress is drawn by the overlay and becomes a mask on the
// selected layer, a path in the selected shape layer, or a new shape layer's path when it is closed or
// finished (Return, Escape or another tool) — one undo step.
import Foundation
import PhasmaCore
import simd

struct PenDraft: Hashable {
    var target: ShapeToolTarget
    /// In the target's space (see `ShapeDraft`).
    var vertices: [PathVertex] = []
    var isClosed = false
    /// The target's space → composition pixels.
    var toComposition: Affine2

    var path: BezierPath { BezierPath(vertices: vertices, isClosed: isClosed) }

    /// A click (or the start of a drag) at `p`: a new corner vertex.
    mutating func addVertex(at p: Vec2) {
        vertices.append(PathVertex(p))
    }

    /// Dragging from the vertex just placed (or the first one, when closing) to `p`: its outgoing
    /// tangent follows the pointer; its incoming one stays opposite unless `broken` (⌥).
    mutating func dragTangent(of index: Int, to p: Vec2, broken: Bool) {
        guard vertices.indices.contains(index) else { return }
        let out = p - vertices[index].point
        vertices[index].outTangent = out
        if !broken { vertices[index].inTangent = -out }
    }

    /// True when a click at `p` (target space) lands on the first vertex and closes the path.
    func closes(at p: Vec2, slop: Double) -> Bool {
        vertices.count >= 2 && simd_length(p - vertices[0].point) <= slop
    }

    /// Writes the finished path into `base` (it needs two vertices). An open path makes a mask that
    /// combines with nothing (mode None) or a stroked shape, as After Effects does.
    func commit(to base: Composition, fill: RGBAColor?, stroke: RGBAColor?, strokeWidth: Double)
        -> (composition: Composition, layerID: UUID, itemID: UUID)? {
        guard vertices.count >= 2 else { return nil }
        var result = base
        switch target {
        case .mask(let layerID):
            guard let layer = base.layer(layerID) else { return nil }
            var mask = Mask(name: "Mask \(layer.masks.count + 1)", path: path)
            if !isClosed { mask.mode = .none }
            result.addMask(mask, to: layerID)
            return (result, layerID, mask.id)
        case .shapeGroup(let layerID):
            guard let layer = base.layer(layerID), case .shape(let data) = layer.source else { return nil }
            let count = data.contents.filter { $0.name.hasPrefix("Shape") }.count
            let group = Self.group(path, name: "Shape \(count + 1)", fill: isClosed ? fill : nil, stroke: stroke ?? (isClosed ? nil : .white),
                                   strokeWidth: strokeWidth)
            result.insertShapeItem(group, into: [], at: 0, layer: layerID)
            return (result, layerID, group.id)
        case .newShapeLayer:
            let group = Self.group(path, name: "Shape 1", fill: isClosed ? fill : nil, stroke: stroke ?? (isClosed ? nil : .white),
                                   strokeWidth: strokeWidth)
            let layer = Layer.shape(ShapeLayerData(contents: [group]), in: base)
            result.insertLayer(layer)
            return (result, layer.id, group.id)
        }
    }

    /// A group with one Path item, then the paints.
    static func group(_ path: BezierPath, name: String, fill: RGBAColor?, stroke: RGBAColor?, strokeWidth: Double) -> ShapeItem {
        var item = ShapeItem(type: .path)
        item.properties["path"] = AnimatedProperty(.path(path))
        return ShapeItem(type: .group, name: name, items: ShapeLayerData.simple(item, fill: fill, stroke: stroke, strokeWidth: strokeWidth).contents[0].items)
    }

    /// The space a new shape layer's contents use: the composition's, with the origin at its centre
    /// (where `Layer.shape` puts the layer).
    static func newLayerSpace(_ composition: Composition) -> Affine2 {
        .translation(Vec2(Double(composition.size.width) / 2, Double(composition.size.height) / 2))
    }
}
