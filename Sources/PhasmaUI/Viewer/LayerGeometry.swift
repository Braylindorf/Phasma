// OWNER: Viewer workstream. Where each layer is at a moment — through `LayerProjection`, the mapping the
// picture is drawn with (a 2D layer's world transform; a 3D layer's camera × world) — and which layer is
// under a point, front to back as the picture shows them (`Evaluator.layers(at:in:at:)`). Selection
// outlines, handles, hit-testing, click-cycling, the marquee and dragging all read these, so what a
// person selects and drags is what they see, tilted and camera-viewed layers included.
import Foundation
import PhasmaCore
import PhasmaEval
import simd

/// One layer's geometry at one composition time.
struct LayerPose {
    enum Kind: Hashable { case picture, null, camera, text, shape, precomp }

    var id: UUID
    var kind: Kind
    var label: LabelColor
    /// Layer pixels → composition pixels as drawn (homogeneous for a 3D layer seen through a camera).
    var projection: LayerProjection
    /// The world transform's 2D part: exact for a 2D layer. A 3D layer's points go through `projection`.
    var world: Affine2
    /// The parent's space → composition pixels (identity without a parent), 2D part.
    var parentWorld: Affine2
    /// The full world matrix (layer → world space) and the parent's (parent space → world space).
    var worldMatrix: Matrix4
    var parentMatrix: Matrix4
    /// The layer's own content rectangle in its pixels (`Evaluator.contentBounds`).
    var bounds: Rect
    /// The anchor point in layer pixels.
    var anchor: Vec2
    var isActive: Bool
    var isVisible: Bool
    var isLocked: Bool

    var is3D: Bool { projection.is3D }

    /// Where a point of the layer's plane is drawn (nil behind the camera).
    func point(_ layerPoint: Vec2) -> Vec2? {
        is3D ? projection.compositionPoint(layerPoint) : world.apply(layerPoint)
    }

    /// The point of the layer's plane drawn at a composition point (nil when it can't be: edge-on, or
    /// behind the camera).
    func layerPoint(_ compositionPoint: Vec2) -> Vec2? {
        if is3D { return projection.layerPoint(compositionPoint) }
        return world.isInvertible ? world.inverse.apply(compositionPoint) : nil
    }

    /// The content's outline in composition pixels, from its top-left corner, clipped at the camera's
    /// near plane (3 to 5 points for a 3D layer crossing the camera; empty when nothing is in front).
    var corners: [Vec2] { is3D ? projection.outline : bounds.corners.map(world.apply) }
    var anchorInComposition: Vec2 { point(anchor) ?? world.apply(anchor) }
    /// Layer → parent space (2D part).
    var local: Affine2 { parentWorld.inverse * world }
    /// Layer → parent space.
    var localMatrix: Matrix4 { parentMatrix.inverse * worldMatrix }

    /// The axis-aligned box around the drawn outline, in composition pixels.
    var compositionBox: Rect { corners.isEmpty ? Rect(x: anchorInComposition.x, y: anchorInComposition.y, width: 0, height: 0) : Rect(enclosing: corners) }

    /// True when clicking can select it: in range, eye on, unlocked, and something to click.
    var isSelectable: Bool { isActive && isVisible && !isLocked && kind != .camera && !corners.isEmpty }

    func contains(_ p: Vec2) -> Bool {
        guard !bounds.isEmpty, let local = layerPoint(p) else { return false }
        return bounds.containsInclusive(local)
    }

    /// The composition → composition mapping of a point dragged in the parent's plane: `(a, b)` in the
    /// parent's x and y directions, from the plane through `reference` (a layer point) to where that
    /// point is drawn. Its `layerPoint` solves where the reference must move to sit under a pointer.
    func parentPlane(through reference: Vec2) -> LayerProjection {
        // Composition = K · world-space point, K = the camera's view-projection (identity in 2D).
        let w = worldMatrix.simd
        let k = projection.matrix.simd * w.inverse
        let origin = w * SIMD4(reference.x, reference.y, 0, 1)
        let pw = parentMatrix.simd
        let u = k * (pw * SIMD4(1, 0, 0, 0)), v = k * (pw * SIMD4(0, 1, 0, 0)), o = k * origin
        let matrix = Matrix4(u, v, SIMD4(0, 0, 0, 0), o)
        return LayerProjection(matrix: matrix, is3D: true, bounds: .zero, outline: [], depth: 0)
    }
}

/// Caches content bounds of shape and text layers, whose measuring lays out text or builds paths.
/// An entry is reused while what the bounds depend on is unchanged — the layer's source and, for text
/// on a path, the mask it follows — and nothing that shapes them animates (or has an expression).
final class ContentBoundsCache {
    private struct Key: Equatable {
        var source: LayerSource
        /// Text on a path: the mask whose path the characters follow.
        var pathMask: Mask?
    }

    private struct Entry {
        var key: Key
        var isStatic: Bool
        var bounds: Rect?
    }

    private var entries: [UUID: Entry] = [:]
    /// Bounds computed (not reused), for tests.
    private(set) var computed = 0

    func bounds(of layer: Layer, compute: () -> Rect) -> Rect {
        switch layer.source {
        case .text, .shape: break
        default: return compute()
        }
        let maskID = layer.source.text?.pathOptions?.maskID
        let key = Key(source: layer.source, pathMask: maskID.flatMap { id in layer.masks.first { $0.id == id } })
        if let entry = entries[layer.id], entry.key == key, entry.isStatic, let bounds = entry.bounds { return bounds }
        let pathMaskPrefix = maskID.map { PropertyPath(["masks", $0.uuidString]) }
        let isStatic = !layer.animatedProperties().contains { property in
            ["contents", "text"].contains(property.path.first ?? "") || pathMaskPrefix.map { property.path.hasPrefix($0) } == true
        }
        computed += 1
        let bounds = compute()
        entries[layer.id] = Entry(key: key, isStatic: isStatic, bounds: isStatic ? bounds : nil)
        return bounds
    }

    func prune(keeping ids: Set<UUID>) {
        if entries.count > ids.count { entries = entries.filter { ids.contains($0.key) } }
    }
}

enum LayerGeometry {
    static func kind(of source: LayerSource) -> LayerPose.Kind {
        switch source {
        case .null: .null
        case .camera: .camera
        case .text: .text
        case .shape: .shape
        case .precomp: .precomp
        case .footage, .solid: .picture
        }
    }

    /// The layer's pose at composition time `time`. A 3D layer's comes from `Evaluator.projection`; a
    /// 2D layer's projection is its world transform with the content bounds (cached), which is what
    /// the contract defines it to be.
    static func pose(of layer: Layer, in composition: Composition, evaluator: Evaluator, at time: MediaTime,
                     cache: ContentBoundsCache? = nil) -> LayerPose {
        let compositionID = composition.id
        let worldMatrix = evaluator.worldMatrix(of: layer.id, in: compositionID, at: time)
        let parentMatrix = layer.parentID.map { evaluator.worldMatrix(of: $0, in: compositionID, at: time) } ?? .identity
        let anchorValue = evaluator.value(of: PropertyAddress(compositionID: compositionID, layerID: layer.id, path: .anchorPoint), at: time)
        let anchor = anchorValue.flatMap { $0.vec2 ?? $0.vec3.map { Vec2($0.x, $0.y) } } ?? .zero
        let world = Affine2(worldMatrix)
        let projection: LayerProjection
        let bounds: Rect
        if layer.switches.is3D, layer.source.camera == nil, let projected = evaluator.projection(of: layer.id, in: compositionID, at: time) {
            projection = projected
            bounds = projected.bounds
        } else {
            let compute = { layer.source.camera == nil ? evaluator.contentBounds(of: layer.id, in: compositionID, at: time) : .zero }
            bounds = cache?.bounds(of: layer, compute: compute) ?? compute()
            projection = LayerProjection(matrix: worldMatrix, is3D: false, bounds: bounds,
                                         outline: bounds.isEmpty ? [] : bounds.corners.map(world.apply), depth: 0)
        }
        return LayerPose(id: layer.id, kind: kind(of: layer.source), label: layer.label, projection: projection, world: world,
                         parentWorld: Affine2(parentMatrix), worldMatrix: worldMatrix, parentMatrix: parentMatrix, bounds: bounds,
                         anchor: anchor, isActive: layer.isActive(at: time), isVisible: layer.switches.isVisible,
                         isLocked: layer.switches.isLocked)
    }

    /// Every layer a click at `p` could select, front to back as the picture shows them (the
    /// evaluator's order: stack order, nearer first among consecutive 3D layers). Locked layers are
    /// left out: a lock means a click passes through.
    static func layers(at p: Vec2, in composition: Composition, evaluator: Evaluator, at time: MediaTime,
                       cache: ContentBoundsCache? = nil) -> [UUID] {
        evaluator.layers(at: p, in: composition.id, at: time).filter { id in
            guard let layer = composition.layer(id) else { return false }
            return !layer.switches.isLocked && layer.source.camera == nil
        }
    }

    /// The layer a click at `p` selects: the front-most under it, or — clicking again where the
    /// selection already is — the next one behind the current selection, wrapping around.
    static func clickTarget(at p: Vec2, current: Set<UUID>, cycling: Bool, in composition: Composition,
                            evaluator: Evaluator, at time: MediaTime, cache: ContentBoundsCache? = nil) -> UUID? {
        let under = layers(at: p, in: composition, evaluator: evaluator, at: time, cache: cache)
        guard let first = under.first else { return nil }
        guard cycling, current.count == 1, let selected = current.first, let index = under.firstIndex(of: selected) else { return first }
        return under[(index + 1) % under.count]
    }

    /// Every selectable layer whose drawn outline touches `rect` (a marquee).
    static func layers(touching rect: Rect, in composition: Composition, evaluator: Evaluator, at time: MediaTime,
                       cache: ContentBoundsCache? = nil) -> Set<UUID> {
        Set(composition.layers.compactMap { layer in
            guard layer.isActive(at: time), layer.switches.isVisible, !layer.switches.isLocked, layer.source.camera == nil else { return nil }
            let pose = pose(of: layer, in: composition, evaluator: evaluator, at: time, cache: cache)
            let outline = pose.corners
            guard !pose.bounds.isEmpty, outline.count >= 3 else { return nil }
            return Geometry2D.convexPolygon(outline, intersects: rect) ? layer.id : nil
        })
    }

    /// The transform handles of a pose, where they are drawn: the four corners and the four edge
    /// midpoints of the content, each through the projection (a handle behind the camera is left out).
    static func handles(of pose: LayerPose) -> [(handle: TransformHandle, point: Vec2)] {
        guard !pose.bounds.isEmpty else { return [] }
        var result: [(TransformHandle, Vec2)] = []
        for i in 0..<4 {
            if let h = TransformHandle.corner(i).point(in: pose.bounds), let p = pose.point(h) { result.append((.corner(i), p)) }
        }
        for i in 0..<4 {
            if let h = TransformHandle.edge(i).point(in: pose.bounds), let p = pose.point(h) { result.append((.edge(i), p)) }
        }
        return result
    }
}
