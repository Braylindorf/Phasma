// OWNER: Viewer workstream. Moving, scaling, rotating and re-anchoring layers by direct manipulation.
//
// Every function here is pure: it takes the composition as it was when the drag began, the layers'
// poses then, and the drag's *total* change so far, and returns the edited composition (the session's
// interactive-edit rule). Values are written with `Composition.setLayerValue(_:of:layer:at:)` at the
// playhead, so an animated property gets a keyframe there (Position joined or separated alike).
import Foundation
import PhasmaCore
import simd

/// What part of a selected layer's box the pointer took hold of.
enum TransformHandle: Hashable {
    case body
    /// Clockwise from the top-left.
    case corner(Int)
    /// 0 top, 1 right, 2 bottom, 3 left.
    case edge(Int)
    /// Just outside corner `n`.
    case rotate(Int)
    case anchor

    /// The handle's point in the layer's content rectangle.
    func point(in r: Rect) -> Vec2? {
        switch self {
        case .corner(let i), .rotate(let i): return r.corners[i % 4]
        case .edge(let i):
            switch i % 4 {
            case 0: return Vec2(r.center.x, r.minY)
            case 1: return Vec2(r.maxX, r.center.y)
            case 2: return Vec2(r.center.x, r.maxY)
            default: return Vec2(r.minX, r.center.y)
            }
        case .body, .anchor: return nil
        }
    }

    /// The handle on the other side (scaling about the opposite corner or edge).
    var opposite: TransformHandle {
        switch self {
        case .corner(let i): .corner((i + 2) % 4)
        case .edge(let i): .edge((i + 2) % 4)
        default: self
        }
    }

    /// Which axes a scale handle changes.
    var axes: (x: Bool, y: Bool) {
        switch self {
        case .corner: (true, true)
        case .edge(let i): (i % 2 == 1, i % 2 == 0)
        default: (false, false)
        }
    }
}

struct TransformDrag {
    let base: Composition
    /// Composition time the values are written at (the playhead).
    let time: MediaTime
    /// Poses of the dragged layers when the drag began.
    let poses: [UUID: LayerPose]
    /// The layers that move: the selection, without locked layers and without layers whose
    /// ancestor is also selected (they follow their parent already).
    let layerIDs: [UUID]
    /// The layer whose handle was taken.
    let primary: UUID
    let handle: TransformHandle
    /// Where the pointer went down, in composition pixels.
    let start: Vec2
    /// The point of the primary layer's plane under `start` (what stays under the pointer as a 3D
    /// layer moves).
    let grab: Vec2?

    /// Accumulated rotation (full turns count) and the last raw angle seen.
    private(set) var rotation = 0.0
    private var lastAngle: Double?

    init(base: Composition, time: MediaTime, poses: [UUID: LayerPose], selection: Set<UUID>, primary: UUID,
         handle: TransformHandle, start: Vec2) {
        self.base = base
        self.time = time
        self.poses = poses
        self.primary = primary
        self.handle = handle
        self.start = start
        grab = poses[primary]?.layerPoint(start)
        layerIDs = Self.topLevel(selection, in: base)
    }

    /// The selected layers that aren't locked and have no selected ancestor, in stack order.
    static func topLevel(_ selection: Set<UUID>, in composition: Composition) -> [UUID] {
        composition.layers.compactMap { layer in
            guard selection.contains(layer.id), !layer.switches.isLocked else { return nil }
            var parent = layer.parentID
            var steps = 0
            while let id = parent, steps <= composition.layers.count {
                if selection.contains(id) { return nil }
                parent = composition.layer(id)?.parentID
                steps += 1
            }
            return layer.id
        }
    }

    // MARK: Values

    /// The keyframed value of a vector property at `time`; `transform/position` reads Position joined
    /// or separated alike.
    static func vec(_ composition: Composition, _ path: PropertyPath, _ layerID: UUID, at time: MediaTime) -> (Vec2, Double?)? {
        guard let value = composition.keyframedValue(of: path, layer: layerID, at: time) else { return nil }
        if value.kind == .vec3, let v = value.vec3 { return (Vec2(v.x, v.y), v.z) }
        if let v = value.vec2 { return (v, nil) }
        return nil
    }

    /// Writes a vector property at `time` (a key when it is animated). `transform/position` on a layer
    /// whose Position is separated writes only the dimensions that change.
    static func write(_ v: Vec2, z: Double?, _ path: PropertyPath, _ layerID: UUID, in composition: inout Composition, at time: MediaTime) {
        let value: PropertyValue = z.map { .vec3(Vec3(v.x, v.y, $0)) } ?? .vec2(v)
        composition.setLayerValue(value, of: path, layer: layerID, at: time)
    }

    static func number(_ composition: Composition, _ path: PropertyPath, _ layerID: UUID, at time: MediaTime) -> Double {
        guard let layer = composition.layer(layerID) else { return 0 }
        return layer.property(at: path)?.value(at: layer.layerTime(at: time)).number ?? 0
    }

    // MARK: Move

    /// Moves every dragged layer by `delta` composition pixels, each in its parent's space.
    func moved(by delta: Vec2) -> Composition {
        Self.move(layerIDs, by: delta, in: base, poses: poses, at: time, grab: grab.map { (primary, $0) })
    }

    /// Moves `ids` so their drawn picture moves by `delta`. A 2D layer moves in its parent's space; a
    /// 3D layer moves in its parent's x–y plane (its depth there kept) so that a point of it — the
    /// grabbed point of the layer in `grab`, otherwise its anchor — is drawn `delta` further on: the
    /// pointer keeps hold of what it took, whatever the camera.
    static func move(_ ids: [UUID], by delta: Vec2, in base: Composition, poses: [UUID: LayerPose], at time: MediaTime,
                     grab: (layer: UUID, point: Vec2)? = nil) -> Composition {
        var result = base
        for id in ids {
            guard let pose = poses[id], let (position, z) = vec(base, .position, id, at: time) else { continue }
            if pose.is3D {
                let reference = grab.flatMap { $0.layer == id ? $0.point : nil } ?? pose.anchor
                guard let drawn = pose.point(reference), let step = pose.parentPlane(through: reference).layerPoint(drawn + delta) else { continue }
                write(position + step, z: z, .position, id, in: &result, at: time)
                continue
            }
            let inComposition = pose.parentWorld.apply(position) + delta
            write(pose.parentWorld.inverse.apply(inComposition), z: z, .position, id, in: &result, at: time)
        }
        return result
    }

    /// ⇧ keeps a move on the axis it has travelled furthest along.
    static func constrained(_ delta: Vec2) -> Vec2 { abs(delta.x) >= abs(delta.y) ? Vec2(delta.x, 0) : Vec2(0, delta.y) }

    // MARK: Scale

    /// The per-axis scale factor for the pointer at `pointer` (composition pixels).
    func scaleFactors(pointer: Vec2, proportional: Bool, aboutOpposite: Bool) -> Vec2 {
        // In the layer's own plane: the pointer's point of the plane, through the projection.
        guard let pose = poses[primary], let h = handle.point(in: pose.bounds), let u = pose.layerPoint(pointer) else { return Vec2(1, 1) }
        let o = aboutOpposite ? (handle.opposite.point(in: pose.bounds) ?? pose.anchor) : pose.anchor
        let axes = handle.axes
        let d = h - o
        func factor(_ du: Double, _ dd: Double) -> Double { abs(dd) > 1e-9 ? du / dd : 1 }
        var f = Vec2(axes.x ? factor(u.x - o.x, d.x) : 1, axes.y ? factor(u.y - o.y, d.y) : 1)
        if proportional {
            let uniform: Double
            if axes.x && axes.y {
                let length = simd_length_squared(d)
                uniform = length > 1e-12 ? simd_dot(u - o, d) / length : 1
            } else {
                uniform = axes.x ? f.x : f.y
            }
            f = Vec2(uniform, uniform)
        }
        return f
    }

    /// Scales every dragged layer by `factors`, about its anchor (or the handle's opposite point,
    /// keeping that point's place in the composition).
    func scaled(by factors: Vec2, aboutOpposite: Bool) -> Composition {
        var result = base
        for id in layerIDs {
            guard let pose = poses[id], let (scale, sz) = Self.vec(base, .scale, id, at: time) else { continue }
            Self.write(scale * factors, z: sz, .scale, id, in: &result, at: time)
            guard aboutOpposite, let o = handle.opposite.point(in: pose.bounds),
                  let (position, pz) = Self.vec(base, .position, id, at: time) else { continue }
            // T(p')·R·S'·T(−a) must carry the pivot where T(p)·R·S·T(−a) did: p' = p + L·(o−a) − L·(f∘(o−a)).
            let offset = o - pose.anchor
            if pose.is3D {
                let local = pose.localMatrix.simd
                let shift = local * SIMD4(offset.x, offset.y, 0, 0) - local * SIMD4(offset.x * factors.x, offset.y * factors.y, 0, 0)
                Self.write(position + Vec2(shift.x, shift.y), z: pz.map { $0 + shift.z }, .position, id, in: &result, at: time)
                continue
            }
            let local = pose.local
            let shift = local.applyVector(offset) - local.applyVector(offset * factors)
            Self.write(position + shift, z: pz, .position, id, in: &result, at: time)
        }
        return result
    }

    // MARK: Rotate

    /// The pivot rotation is measured about: the primary layer's anchor in the composition.
    var rotationPivot: Vec2 { poses[primary]?.anchorInComposition ?? start }

    /// Follows the pointer around the pivot, accumulating whole turns. For a 3D layer the angle is
    /// measured in the layer's own plane (where its Z rotation turns it), through the projection.
    mutating func track(pointer: Vec2) {
        guard let angle = angle(of: pointer) else { return }
        let previous = lastAngle ?? self.angle(of: start) ?? angle
        var step = angle - previous
        while step > 180 { step -= 360 }
        while step < -180 { step += 360 }
        rotation += step
        lastAngle = angle
    }

    /// The pointer's angle about the pivot, in degrees clockwise: on screen for a 2D layer; in the plane
    /// the layer's Z rotation turns for a 3D one (its scaled pixels about the anchor, as the drag began).
    func angle(of pointer: Vec2) -> Double? {
        if let pose = poses[primary], pose.is3D {
            guard let u = pose.layerPoint(pointer), let (scale, _) = Self.vec(base, .scale, primary, at: time) else { return nil }
            let v = Vec2((u.x - pose.anchor.x) * scale.x / 100, (u.y - pose.anchor.y) * scale.y / 100)
            return simd_length(v) > 1e-9 ? Geometry2D.angle(v) : nil
        }
        let v = pointer - rotationPivot
        return simd_length(v) > 1e-9 ? Geometry2D.angle(v) : nil
    }

    /// Adds the accumulated rotation to every dragged layer (⇧: the result in 45° steps). A layer in
    /// a mirrored parent turns the other way in its own space, so it still follows the pointer.
    func rotated(stepped: Bool) -> Composition {
        Self.rotate(layerIDs, by: rotation, stepped: stepped, in: base, poses: poses, at: time)
    }

    static func rotate(_ ids: [UUID], by degrees: Double, stepped: Bool, in base: Composition, poses: [UUID: LayerPose],
                       at time: MediaTime) -> Composition {
        var result = base
        for id in ids {
            guard let pose = poses[id] else { continue }
            // Measured on screen, a layer in a mirrored parent turns the other way in its own space; a
            // 3D layer's angle was measured in its own plane already.
            let sign: Double = !pose.is3D && pose.parentWorld.determinant < 0 ? -1 : 1
            var value = number(base, .rotation, id, at: time) + degrees * sign
            if stepped { value = (value / 45).rounded() * 45 }
            result.setValue(.number(value), of: .rotation, layer: id, at: time)
        }
        return result
    }

    // MARK: Anchor point

    /// Moves every dragged layer's anchor by `delta` composition pixels while its picture stays put:
    /// the new anchor a′ is the layer point now under the moved anchor, and the position becomes
    /// local(a′), so `T(p′)·R·S·T(−a′)` equals the old matrix.
    func anchorMoved(by delta: Vec2) -> Composition {
        var result = base
        for id in layerIDs {
            guard let pose = poses[id], let (_, az) = Self.vec(base, .anchorPoint, id, at: time),
                  let (_, pz) = Self.vec(base, .position, id, at: time),
                  let anchor = pose.layerPoint(pose.anchorInComposition + delta) else { continue }
            if pose.is3D {
                // a′ keeps its depth (z) in the layer; the position is where a′ sits in the parent.
                let a = SIMD4(anchor.x, anchor.y, az ?? 0, 1)
                let placed = pose.localMatrix.simd * a
                Self.write(anchor, z: az, .anchorPoint, id, in: &result, at: time)
                Self.write(Vec2(placed.x, placed.y), z: pz.map { _ in placed.z }, .position, id, in: &result, at: time)
                continue
            }
            Self.write(anchor, z: az, .anchorPoint, id, in: &result, at: time)
            Self.write(pose.local.apply(anchor), z: pz, .position, id, in: &result, at: time)
        }
        return result
    }
}
