import Foundation
import PhasmaCore
import simd

/// The active camera's composition-to-camera transform. Camera coordinates have x right,
/// y down and positive z in front of the camera.
public struct CameraView: Sendable {
    public let layerID: UUID
    public let matrix: Matrix4
    /// Distance in pixels at which an object appears at 100%.
    public let zoom: Double
}

extension Evaluator {
    /// The topmost active camera, respecting the eye, solo, and the layer's half-open range.
    public func cameraView(in compositionID: UUID, at time: MediaTime) -> CameraView? {
        guard let comp = index.compositions[compositionID] else { return nil }
        return Evaluation(self).cameraView(in: comp, at: time)
    }

    /// The projection used by the composition viewer, including its default camera.
    public func cameraView(for compositionID: UUID, at time: MediaTime) -> PlannedCamera? {
        guard let comp = index.compositions[compositionID] else { return nil }
        return Evaluation(self).plannedCamera(in: comp, at: time)
    }
}

extension Evaluation {
    func activeCamera(in comp: Composition, at time: MediaTime, includesGuides: Bool = true) -> Layer? {
        let solo = comp.layers.contains { $0.switches.isSolo }
        return comp.layers.first {
            $0.source.camera != nil && $0.switches.isVisible && (!solo || $0.switches.isSolo) &&
                (includesGuides || !$0.switches.isGuide) && $0.isActive(at: time)
        }
    }

    /// `frameTime` is the frame whose camera this is, when `time` is one of its shutter times: which
    /// camera is active is decided once per frame, so a cut between cameras never smears a frame.
    func cameraView(in comp: Composition, at time: MediaTime, includesGuides: Bool = true, frameTime: MediaTime? = nil) -> CameraView? {
        guard let layer = activeCamera(in: comp, at: frameTime ?? time, includesGuides: includesGuides),
              let camera = layer.source.camera else { return nil }

        func read(_ id: String) -> PropertyValue? {
            let path = PropertyPath(["camera", id])
            return layer.property(at: path).map { sample($0, path: path, layer: layer, in: comp.id, at: time) }
        }

        let parent = layer.parentID.map { matrix($0, in: comp.id, at: time) } ?? .identity
        let world = matrix(layer, in: comp, at: time)
        let anchor = sample(layer.transform.anchorPoint, path: .anchorPoint, layer: layer, in: comp.id, at: time).vec3 ?? .zero
        let position = world.apply(anchor)
        let z = Vec3(0, 0, 1), y = Vec3(0, 1, 0)
        let forward: Vec3
        let downHint: Vec3
        if camera.isTwoNode {
            let interest = read("pointOfInterest")?.vec3 ?? .zero
            forward = normalizedDirection(parent.apply(interest) - position, fallback: z)
            downHint = normalizedDirection(parent.apply(y) - parent.apply(Vec3.zero), fallback: y)
        } else {
            forward = normalizedDirection(world.apply(anchor + z) - position, fallback: z)
            downHint = normalizedDirection(world.apply(anchor + y) - position, fallback: y)
        }
        let lateral = abs(simd_dot(forward, downHint)) > 0.999
            ? (abs(forward.y) < 0.9 ? y : Vec3(1, 0, 0)) : downHint
        let right = simd_normalize(simd_cross(lateral, forward))
        let down = simd_cross(forward, right)
        let view = Matrix4(
            SIMD4(right.x, down.x, forward.x, 0),
            SIMD4(right.y, down.y, forward.y, 0),
            SIMD4(right.z, down.z, forward.z, 0),
            SIMD4(-simd_dot(right, position), -simd_dot(down, position), -simd_dot(forward, position), 1)
        )
        let zoom = read("zoom")?.number ?? 2666.667
        if read("depthOfField")?.bool == true {
            diagnostic(.unsupported, layer: layer, "“\(layer.name)” uses depth of field, which isn't rendered yet.")
        }
        return CameraView(layerID: layer.id, matrix: view, zoom: zoom.isFinite ? max(1, zoom) : 2666.667)
    }

    func plannedCamera(in comp: Composition, at time: MediaTime, includesGuides: Bool = true, frameTime: MediaTime? = nil) -> PlannedCamera {
        let center = Vec2(Double(comp.size.width) / 2, Double(comp.size.height) / 2)
        let active = cameraView(in: comp, at: time, includesGuides: includesGuides, frameTime: frameTime)
        let zoom = active?.zoom ?? 2 * center.x * 50 / 36
        let defaultPosition = Vec3(center.x, center.y, -zoom)
        let view = active?.matrix ?? .translation(-defaultPosition)
        // Pinhole projection in pixels: x' = cx + zoom*x/z, y' = cy + zoom*y/z.
        // Homogeneous w is camera-space z. The depth 1 - 1/z increases with distance
        // in front of the camera and preserves its ordering after the divide.
        let projection = Matrix4(SIMD4(zoom, 0, 0, 0), SIMD4(0, zoom, 0, 0),
                                 SIMD4(center.x, center.y, 1, 1), SIMD4(0, 0, -1, 0))
        return PlannedCamera(viewProjection: projection * view, position: active == nil ? defaultPosition : view.inverse.apply(Vec3.zero))
    }
}

private func normalizedDirection(_ value: Vec3, fallback: Vec3) -> Vec3 {
    let size = simd_length(value)
    return size.isFinite && size > 1e-12 ? value / size : fallback
}
