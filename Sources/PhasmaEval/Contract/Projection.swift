// OWNER: lead (contract). The public signatures and their documented meaning are fixed.
import Foundation
import simd
import PhasmaCore

/// How a layer's own pixel plane appears in the composition at one time: through its world
/// transform, and through the active (or default) camera when it is a 3D layer — exactly the mapping
/// the picture is drawn with. Selection boxes, handles, hit-testing and dragging in the viewer use
/// this, so what a person selects and drags is what they see.
public struct LayerProjection: Sendable {
    /// Layer pixels `(x, y, 0, 1)` → homogeneous composition pixels (divide x and y by w). Affine
    /// (w = 1) for a 2D layer; `camera.viewProjection × world` for a 3D layer.
    public var matrix: Matrix4
    public var is3D: Bool
    /// The layer's content bounds in its own pixels (`Evaluator.contentBounds`).
    public var bounds: Rect
    /// The outline of `bounds` in composition pixels, in order from its top-left corner, clipped at
    /// the camera's near plane (so it may have 3 to 5 points for a 3D layer crossing the camera).
    /// Empty when nothing of the layer is in front of the camera.
    public var outline: [Vec2]
    /// The depth of the layer's anchor as the renderer sorts it (larger = further); 0 for a 2D layer.
    public var depth: Double

    public init(matrix: Matrix4, is3D: Bool, bounds: Rect, outline: [Vec2], depth: Double) {
        self.matrix = matrix
        self.is3D = is3D
        self.bounds = bounds
        self.outline = outline
        self.depth = depth
    }

    /// Where a point of the layer's plane is drawn. Nil when it is at or behind the camera.
    public func compositionPoint(_ layerPoint: Vec2) -> Vec2? {
        let p = matrix.simd * SIMD4(layerPoint.x, layerPoint.y, 0, 1)
        guard p.w > 1e-8, p.x.isFinite, p.y.isFinite else { return nil } // the renderer's near plane
        return Vec2(p.x / p.w, p.y / p.w)
    }

    /// The point of the layer's plane drawn at a composition point (the inverse of the planar
    /// mapping). Nil when the plane is seen edge-on or the point maps behind the camera.
    public func layerPoint(_ compositionPoint: Vec2) -> Vec2? {
        let c = matrix.columns
        let homography = simd_double3x3(columns: (SIMD3(c.0.x, c.0.y, c.0.w), SIMD3(c.1.x, c.1.y, c.1.w), SIMD3(c.3.x, c.3.y, c.3.w)))
        let determinant = simd_determinant(homography)
        guard determinant.isFinite, abs(determinant) > 1e-12 else { return nil }
        let local = homography.inverse * SIMD3(compositionPoint.x, compositionPoint.y, 1)
        // local.z is 1/w up to the determinant's sign: the point is in front of the camera when the
        // forward mapping's w is positive.
        guard abs(local.z) > 1e-12 else { return nil }
        let point = Vec2(local.x / local.z, local.y / local.z)
        guard point.x.isFinite, point.y.isFinite, self.compositionPoint(point) != nil else { return nil }
        return point
    }

    /// True when the composition point lies on the layer's content.
    public func contains(_ compositionPoint: Vec2) -> Bool {
        layerPoint(compositionPoint).map { bounds.contains($0) } ?? false
    }
}

extension Evaluator {
    /// The projection of a layer at composition time `time`, or nil when there is no such layer.
    /// Cameras and layers with no extent (an empty text layer) have empty bounds and outline.
    public func projection(of layerID: UUID, in compositionID: UUID, at time: MediaTime) -> LayerProjection? {
        layerProjection(of: layerID, in: compositionID, at: time)
    }

    /// Every layer under a composition point that a click could select, **front to back as the
    /// picture shows them**: stack order, except that inside a run of consecutive 3D layers the
    /// nearer layer comes first. Layers that are out of range or whose eye is off are left out;
    /// nulls are included (their 100 × 100 box); cameras are not. Locked layers are included — the
    /// interface decides what a lock means for a click.
    public func layers(at point: Vec2, in compositionID: UUID, at time: MediaTime) -> [UUID] {
        layersUnderPoint(point, in: compositionID, at: time)
    }
}
