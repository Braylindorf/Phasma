// OWNER: Viewer workstream. Mask and shape paths of selected layers: finding them, hit-testing their
// vertices, tangents and segments, and the edits the Selection and Pen tools make to them.
import Foundation
import PhasmaCore
import PhasmaEval
import simd

/// A path property the viewer can edit: a mask's path or a shape layer's Path item.
struct EditablePath: Hashable {
    enum Owner: Hashable {
        case mask(UUID)
        /// A Path item, inside the groups `groupPath` (top level first).
        case shape(itemID: UUID, groupPath: [UUID])
    }

    var layerID: UUID
    var owner: Owner
    var property: PropertyPath
    /// The value at the playhead, in the owner's space (layer pixels for a mask; the containing
    /// group's space for a shape path).
    var path: BezierPath
    /// The owner's space → composition pixels.
    var toComposition: Affine2
    var label: LabelColor
    var isLocked: Bool

    var compositionPath: BezierPath {
        var result = path
        for c in result.contours.indices {
            for v in result.contours[c].vertices.indices {
                let vertex = result.contours[c].vertices[v]
                let p = toComposition.apply(vertex.point)
                result.contours[c].vertices[v] = PathVertex(p, inTangent: toComposition.applyVector(vertex.inTangent),
                                                            outTangent: toComposition.applyVector(vertex.outTangent))
            }
        }
        return result
    }
}

/// One vertex of an editable path.
struct VertexRef: Hashable {
    var layerID: UUID
    var property: PropertyPath
    var contour: Int
    var vertex: Int
}

/// What the pointer is over on a path.
enum PathPart: Hashable {
    case vertex(VertexRef)
    case inTangent(VertexRef)
    case outTangent(VertexRef)
    case segment(layerID: UUID, property: PropertyPath, contour: Int, segment: Int, t: Double)
}

enum PathEditing {
    // MARK: Finding paths

    /// Every mask path and shape Path item of `layer` at `time`, with where each sits in the composition.
    static func paths(of layer: Layer, in composition: Composition, evaluator: Evaluator, at time: MediaTime, world: Affine2) -> [EditablePath] {
        var result: [EditablePath] = []
        let compositionID = composition.id
        func value(_ path: PropertyPath) -> PropertyValue? {
            evaluator.value(of: PropertyAddress(compositionID: compositionID, layerID: layer.id, path: path), at: time)
        }
        for mask in layer.masks {
            let property = PropertyPath(["masks", mask.id.uuidString, "path"])
            guard let path = value(property)?.path else { continue }
            result.append(EditablePath(layerID: layer.id, owner: .mask(mask.id), property: property, path: path, toComposition: world,
                                       label: mask.label, isLocked: mask.isLocked || layer.switches.isLocked))
        }
        if case .shape(let data) = layer.source {
            func walk(_ items: [ShapeItem], groups: [UUID], matrix: Affine2) {
                for item in items where item.isEnabled {
                    let base = PropertyPath(["contents"] + (groups + [item.id]).map(\.uuidString))
                    switch item.type {
                    case .group:
                        func vec(_ id: String, _ fallback: Vec2) -> Vec2 { value(base.appending(id))?.vec2 ?? fallback }
                        let rotation = value(base.appending("rotation"))?.number ?? 0
                        let scale = vec("scale", Vec2(100, 100))
                        let group = Affine2.translation(vec("position", .zero)) * Affine2.rotation(degrees: rotation)
                            * Affine2.scale(scale / 100) * Affine2.translation(-vec("anchorPoint", .zero))
                        walk(item.items, groups: groups + [item.id], matrix: matrix * group)
                    case .path:
                        let property = base.appending("path")
                        guard let path = value(property)?.path else { continue }
                        result.append(EditablePath(layerID: layer.id, owner: .shape(itemID: item.id, groupPath: groups), property: property,
                                                   path: path, toComposition: matrix, label: layer.label, isLocked: layer.switches.isLocked))
                    default:
                        continue
                    }
                }
            }
            walk(data.contents, groups: [], matrix: world)
        }
        return result
    }

    // MARK: Hit-testing (composition pixels; `slop` is the pointer tolerance in composition pixels)

    static func hit(_ p: Vec2, paths: [EditablePath], selectedVertices: Set<VertexRef>, slop: Double, includeSegments: Bool = true) -> PathPart? {
        // Tangent handles of selected vertices first (they sit on top), then vertices, then segments.
        for editable in paths where !editable.isLocked {
            let path = editable.compositionPath
            for (c, contour) in path.contours.enumerated() {
                for (v, vertex) in contour.vertices.enumerated() {
                    let ref = VertexRef(layerID: editable.layerID, property: editable.property, contour: c, vertex: v)
                    guard selectedVertices.contains(ref) else { continue }
                    if simd_length(vertex.outTangent) > 1e-9, simd_length(vertex.point + vertex.outTangent - p) <= slop { return .outTangent(ref) }
                    if simd_length(vertex.inTangent) > 1e-9, simd_length(vertex.point + vertex.inTangent - p) <= slop { return .inTangent(ref) }
                }
            }
        }
        for editable in paths where !editable.isLocked {
            for (c, contour) in editable.compositionPath.contours.enumerated() {
                for (v, vertex) in contour.vertices.enumerated() where simd_length(vertex.point - p) <= slop {
                    return .vertex(VertexRef(layerID: editable.layerID, property: editable.property, contour: c, vertex: v))
                }
            }
        }
        guard includeSegments else { return nil }
        var best: (PathPart, Double)?
        for editable in paths where !editable.isLocked {
            guard let hit = editable.compositionPath.nearestHit(to: p), hit.distance <= slop else { continue }
            if hit.distance < (best?.1 ?? .infinity) {
                best = (.segment(layerID: editable.layerID, property: editable.property, contour: hit.contour, segment: hit.segment, t: hit.t), hit.distance)
            }
        }
        return best?.0
    }

    // MARK: Reading and writing a path at the playhead

    static func path(_ property: PropertyPath, of layerID: UUID, in composition: Composition, at time: MediaTime) -> BezierPath? {
        guard let layer = composition.layer(layerID) else { return nil }
        return layer.property(at: property)?.value(at: layer.layerTime(at: time)).path
    }

    static func write(_ path: BezierPath, _ property: PropertyPath, of layerID: UUID, in composition: inout Composition, at time: MediaTime) {
        composition.setValue(.path(path), of: property, layer: layerID, at: time)
    }

    /// Moves vertices by `delta` composition pixels (each path in its own space).
    static func moveVertices(_ refs: Set<VertexRef>, by delta: Vec2, in base: Composition, paths: [EditablePath], at time: MediaTime) -> Composition {
        transformVertices(refs, in: base, paths: paths, at: time) { _ in Affine2.translation(delta) }
    }

    /// Carries vertices (points and tangents) through `transform`, given in composition pixels.
    static func transformVertices(_ refs: Set<VertexRef>, in base: Composition, paths: [EditablePath], at time: MediaTime,
                                  _ transform: (EditablePath) -> Affine2) -> Composition {
        var result = base
        let grouped = Dictionary(grouping: refs) { [$0.layerID.uuidString] + $0.property.components }
        for (_, group) in grouped {
            guard let first = group.first,
                  let editable = paths.first(where: { $0.layerID == first.layerID && $0.property == first.property }),
                  var path = path(first.property, of: first.layerID, in: base, at: time) else { continue }
            // Composition-space transform expressed in the owner's space.
            let m = editable.toComposition.inverse * transform(editable) * editable.toComposition
            for ref in group where ref.contour < path.contours.count && ref.vertex < path.contours[ref.contour].vertices.count {
                let vertex = path.contours[ref.contour].vertices[ref.vertex]
                let p = m.apply(vertex.point)
                path.contours[ref.contour].vertices[ref.vertex] = PathVertex(p, inTangent: m.applyVector(vertex.inTangent),
                                                                             outTangent: m.applyVector(vertex.outTangent))
            }
            write(path, first.property, of: first.layerID, in: &result, at: time)
        }
        return result
    }

    /// Drags one tangent handle to `pointer` (composition pixels). Unless `broken`, the opposite
    /// tangent turns to stay collinear, keeping its length (a corner's other side stays a corner).
    static func dragTangent(_ ref: VertexRef, outgoing: Bool, to pointer: Vec2, broken: Bool, in base: Composition,
                            paths: [EditablePath], at time: MediaTime) -> Composition {
        guard let editable = paths.first(where: { $0.layerID == ref.layerID && $0.property == ref.property }),
              var path = path(ref.property, of: ref.layerID, in: base, at: time),
              ref.contour < path.contours.count, ref.vertex < path.contours[ref.contour].vertices.count else { return base }
        var vertex = path.contours[ref.contour].vertices[ref.vertex]
        let tangent = editable.toComposition.inverse.apply(pointer) - vertex.point
        if outgoing { vertex.outTangent = tangent } else { vertex.inTangent = tangent }
        if !broken {
            let other = outgoing ? vertex.inTangent : vertex.outTangent
            let length = simd_length(other)
            if length > 1e-9, simd_length(tangent) > 1e-9 {
                let turned = -tangent / simd_length(tangent) * length
                if outgoing { vertex.inTangent = turned } else { vertex.outTangent = turned }
            }
        }
        path.contours[ref.contour].vertices[ref.vertex] = vertex
        var result = base
        write(path, ref.property, of: ref.layerID, in: &result, at: time)
        return result
    }

    /// Adds a vertex on a segment without changing the shape.
    static func insertVertex(layerID: UUID, property: PropertyPath, contour: Int, segment: Int, t: Double, in base: Composition,
                             at time: MediaTime) -> (Composition, VertexRef)? {
        guard var path = path(property, of: layerID, in: base, at: time), contour < path.contours.count,
              segment < path.contours[contour].segmentCount else { return nil }
        let index = path.insertVertex(contour: contour, segment: segment, at: t)
        var result = base
        // An animated path gets the vertex on every keyframe, so its keyframes keep interpolating.
        everyKeyframe(of: property, layer: layerID, in: &result) { keyed in
            guard contour < keyed.contours.count, segment < keyed.contours[contour].segmentCount else { return }
            keyed.insertVertex(contour: contour, segment: segment, at: t)
        }
        write(path, property, of: layerID, in: &result, at: time)
        return (result, VertexRef(layerID: layerID, property: property, contour: contour, vertex: index))
    }

    /// Applies a change of vertex count to every keyframe of an animated path.
    private static func everyKeyframe(of property: PropertyPath, layer layerID: UUID, in composition: inout Composition,
                                      _ body: (inout BezierPath) -> Void) {
        composition.updateLayer(layerID) { layer in
            layer.updateProperty(at: property) { animated in
                for k in animated.keyframes.indices {
                    guard var keyed = animated.keyframes[k].value.path else { continue }
                    body(&keyed)
                    animated.keyframes[k].value = .path(keyed)
                }
            }
        }
    }

    /// Removes a vertex (a path keeps at least one).
    static func deleteVertex(_ ref: VertexRef, in base: Composition, at time: MediaTime) -> Composition {
        guard var path = path(ref.property, of: ref.layerID, in: base, at: time), ref.contour < path.contours.count,
              path.contours[ref.contour].vertices.count > 1, ref.vertex < path.contours[ref.contour].vertices.count else { return base }
        path.contours[ref.contour].vertices.remove(at: ref.vertex)
        var result = base
        everyKeyframe(of: ref.property, layer: ref.layerID, in: &result) { keyed in
            guard ref.contour < keyed.contours.count, ref.vertex < keyed.contours[ref.contour].vertices.count,
                  keyed.contours[ref.contour].vertices.count > 1 else { return }
            keyed.contours[ref.contour].vertices.remove(at: ref.vertex)
        }
        write(path, ref.property, of: ref.layerID, in: &result, at: time)
        return result
    }

    /// Corner ↔ smooth: a vertex with tangents loses them; a corner gets tangents along the line from
    /// its previous vertex to its next, each a third of the distance to that neighbour.
    static func convertVertex(_ ref: VertexRef, in base: Composition, at time: MediaTime) -> Composition {
        guard var path = path(ref.property, of: ref.layerID, in: base, at: time), ref.contour < path.contours.count else { return base }
        var contour = path.contours[ref.contour]
        guard ref.vertex < contour.vertices.count else { return base }
        var vertex = contour.vertices[ref.vertex]
        if simd_length(vertex.inTangent) > 1e-9 || simd_length(vertex.outTangent) > 1e-9 {
            vertex.inTangent = .zero
            vertex.outTangent = .zero
        } else {
            let n = contour.vertices.count
            let hasPrevious = contour.isClosed || ref.vertex > 0, hasNext = contour.isClosed || ref.vertex < n - 1
            let previous = hasPrevious && n > 1 ? contour.vertices[(ref.vertex - 1 + n) % n].point : nil
            let next = hasNext && n > 1 ? contour.vertices[(ref.vertex + 1) % n].point : nil
            var direction: Vec2
            switch (previous, next) {
            case let (p?, q?): direction = q - p
            case let (p?, nil): direction = vertex.point - p
            case let (nil, q?): direction = q - vertex.point
            default: return base
            }
            guard simd_length(direction) > 1e-9 else { return base }
            direction /= simd_length(direction)
            if let previous { vertex.inTangent = -direction * simd_length(vertex.point - previous) / 3 }
            if let next { vertex.outTangent = direction * simd_length(next - vertex.point) / 3 }
        }
        contour.vertices[ref.vertex] = vertex
        path.contours[ref.contour] = contour
        var result = base
        write(path, ref.property, of: ref.layerID, in: &result, at: time)
        return result
    }

    /// The vertices of every editable path, for "select all points".
    static func allVertices(of paths: [EditablePath]) -> Set<VertexRef> {
        var refs = Set<VertexRef>()
        for editable in paths {
            for (c, contour) in editable.path.contours.enumerated() {
                for v in contour.vertices.indices { refs.insert(VertexRef(layerID: editable.layerID, property: editable.property, contour: c, vertex: v)) }
            }
        }
        return refs
    }

    /// Composition positions of vertices.
    static func points(of refs: Set<VertexRef>, paths: [EditablePath]) -> [Vec2] {
        refs.compactMap { ref in
            guard let editable = paths.first(where: { $0.layerID == ref.layerID && $0.property == ref.property }),
                  ref.contour < editable.path.contours.count, ref.vertex < editable.path.contours[ref.contour].vertices.count else { return nil }
            return editable.toComposition.apply(editable.path.contours[ref.contour].vertices[ref.vertex].point)
        }
    }
}
