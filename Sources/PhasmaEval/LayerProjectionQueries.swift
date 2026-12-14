import Foundation
import PhasmaCore
import simd

// Match PictureTransform.bounds in PhasmaRender. Clip before dividing by w so
// a corner behind the camera cannot make the visible part of the quad disappear.
private let cameraNear = 1e-8

extension Evaluator {
    func layerProjection(of layerID: UUID, in compositionID: UUID, at time: MediaTime) -> LayerProjection? {
        guard let comp = index.compositions[compositionID],
              let layer = index.layer(layerID, in: comp) else { return nil }
        let evaluation = Evaluation(self)
        let camera = layer.switches.is3D && layer.source.camera == nil
            ? evaluation.plannedCamera(in: comp, at: time) : nil
        return evaluation.projection(of: layer, in: comp, at: time, camera: camera)
    }

    /// Projects a set of layers at one composition time, sharing the sampled camera
    /// and any parent transforms. IDs absent from the composition are omitted.
    public func projections(of layerIDs: [UUID], in compositionID: UUID, at time: MediaTime) -> [UUID: LayerProjection] {
        guard let comp = index.compositions[compositionID] else { return [:] }
        let evaluation = Evaluation(self)
        var camera: PlannedCamera?
        var result: [UUID: LayerProjection] = [:]
        result.reserveCapacity(min(layerIDs.count, comp.layers.count))
        for id in layerIDs where result[id] == nil {
            guard let layer = index.layer(id, in: comp) else { continue }
            if camera == nil && layer.switches.is3D && layer.source.camera == nil {
                camera = evaluation.plannedCamera(in: comp, at: time)
            }
            result[id] = evaluation.projection(of: layer, in: comp, at: time, camera: camera)
        }
        return result
    }

    func layersUnderPoint(_ point: Vec2, in compositionID: UUID, at time: MediaTime, picturesOnly: Bool = false) -> [UUID] {
        guard let comp = index.compositions[compositionID] else { return [] }
        // The unblurred viewer geometry uses the same samples and 2D separators as
        // the renderer, including 2D layers that only supply a matte or effect input.
        let evaluation = Evaluation(self)
        let plan = evaluation.frame(comp, RenderRequest(time: time, intent: .interactive))
        let samples = Dictionary(plan.layers.map { ($0.layerID, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [UUID] = []
        var run: [ProjectionHit] = []
        func finishRun() {
            // The renderer paints far to near, preserving bottom-first order for ties.
            // Here the input and output are both front first.
            let sorted = run.enumerated().filter { !$0.element.isNull }.sorted {
                if $0.element.depth == $1.element.depth { return $0.offset < $1.offset }
                return $0.element.depth < $1.element.depth
            }
            var next = sorted.makeIterator()
            for hit in run {
                if hit.isNull { result.append(hit.id) }
                else if let picture = next.next() { result.append(picture.element.id) }
            }
            run.removeAll(keepingCapacity: true)
        }

        for layer in comp.layers {
            if let planned = samples[layer.id] {
                if !planned.is3D { finishRun() }
                let sample = planned.centerSample
                guard planned.drawsInStack, sample.isActive,
                      !picturesOnly || (sample.opacity > 0 && !planned.isAdjustment) else { continue }
                let projection = LayerProjection(world: sample.transform, bounds: sample.bounds, anchor: sample.anchor,
                                                 camera: planned.is3D ? plan.camera : nil)
                guard projection.hits(point) else { continue }
                if planned.is3D { run.append(ProjectionHit(id: layer.id, depth: projection.depth)) }
                else { result.append(layer.id) }
            } else if !picturesOnly, case .null = layer.source, layer.switches.isVisible, layer.isActive(at: time) {
                // Nulls are selectable overlays. Keep their slots without splitting
                // the renderer's 3D runs or changing the order of any pictures.
                let camera = layer.switches.is3D ? plan.camera ?? evaluation.plannedCamera(in: comp, at: time) : nil
                if evaluation.projection(of: layer, in: comp, at: time, camera: camera).hits(point) {
                    run.append(ProjectionHit(id: layer.id, depth: 0, isNull: true))
                }
            }
        }
        finishRun()
        return result
    }
}

private struct ProjectionHit {
    let id: UUID
    let depth: Double
    var isNull = false
}

private extension Evaluation {
    func projection(of layer: Layer, in comp: Composition, at time: MediaTime, camera: PlannedCamera?) -> LayerProjection {
        let world = matrix(layer, in: comp, at: time)
        guard layer.source.camera == nil else {
            return LayerProjection(matrix: world, is3D: false, bounds: .zero, outline: [], depth: 0)
        }
        let reference = layer.switches.is3D ? camera : nil
        let anchor = reference == nil ? .zero
            : sample(layer.transform.anchorPoint, path: .anchorPoint, layer: layer, in: comp.id, at: time).vec3 ?? .zero
        return LayerProjection(world: world, bounds: bounds(of: layer, in: comp, at: time), anchor: anchor, camera: reference)
    }
}

extension LayerProjection {
    fileprivate init(world: Matrix4, bounds: Rect, anchor: Vec3, camera: PlannedCamera?) {
        let matrix = camera.map { $0.viewProjection * world } ?? world
        let depth: Double
        if camera != nil {
            let p = matrix.simd * SIMD4(anchor.x, anchor.y, anchor.z, 1)
            let divided = p.z / p.w
            depth = p.w > 0 && divided.isFinite ? divided : -.infinity
        } else {
            depth = 0
        }
        self.init(matrix: matrix, is3D: camera != nil, bounds: bounds,
                  outline: projectedOutline(bounds, through: matrix), depth: depth)
    }

    fileprivate func hits(_ point: Vec2) -> Bool {
        guard !outline.isEmpty, let local = layerPoint(point), bounds.contains(local) else { return false }
        return !is3D || (matrix.simd * SIMD4(local.x, local.y, 0, 1)).w > cameraNear
    }

    var enclosingBounds: Rect {
        guard let first = outline.first else { return .zero }
        let low = outline.dropFirst().reduce(first, simd_min)
        let high = outline.dropFirst().reduce(first, simd_max)
        return Rect(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y)
    }
}

/// Sutherland–Hodgman clipping against w = near, before the perspective divide.
/// See Sutherland & Hodgman, "Reentrant polygon clipping", CACM 17(1), 1974.
private func projectedOutline(_ bounds: Rect, through transform: Matrix4) -> [Vec2] {
    guard !bounds.isEmpty else { return [] }
    let matrix = transform.simd
    let corners = [matrix * SIMD4(bounds.minX, bounds.minY, 0, 1),
                   matrix * SIMD4(bounds.maxX, bounds.minY, 0, 1),
                   matrix * SIMD4(bounds.maxX, bounds.maxY, 0, 1),
                   matrix * SIMD4(bounds.minX, bounds.maxY, 0, 1)]
    guard corners.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.w.isFinite }) else { return [] }
    if corners.allSatisfy({ $0.w > cameraNear }) {
        return corners.map { Vec2($0.x, $0.y) / $0.w }
    }
    guard corners.contains(where: { $0.w > cameraNear }) else { return [] }

    var result: [Vec2] = []
    result.reserveCapacity(5)
    for i in corners.indices {
        let a = corners[i]
        let b = corners[(i + 1) % corners.count]
        if a.w >= cameraNear { result.append(Vec2(a.x, a.y) / a.w) }
        if min(a.w, b.w) < cameraNear && max(a.w, b.w) > cameraNear {
            let edge = a + (b - a) * ((cameraNear - a.w) / (b.w - a.w))
            result.append(Vec2(edge.x, edge.y) / cameraNear)
        }
    }
    return result
}
