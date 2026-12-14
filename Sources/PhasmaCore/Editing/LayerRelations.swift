import Foundation
import simd

extension Composition {
    /// Changes parent links as a single edit. Keeping place preserves the sampled world matrix
    /// at the edit time when it can be represented by a layer transform.
    @discardableResult
    public mutating func setParent(_ parentID: UUID?, of layerIDs: Set<UUID>, at time: MediaTime, keepingPlace: Bool = true) -> Bool {
        let selected = layers.indices.filter { layerIDs.contains(layers[$0].id) && layers[$0].parentID != parentID }
        if let parentID, layer(parentID) == nil || layerIDs.contains(parentID) { return false }
        if let parentID, selected.contains(where: { parentingWouldCycle(child: layers[$0].id, parent: parentID) }) { return false }
        guard !selected.isEmpty else { return true }
        let parentMatrix = parentID.map { worldMatrix(of: $0, at: time) } ?? .identity
        if keepingPlace && !parentMatrix.isInvertible { return false }
        var updated = layers
        for i in selected {
            if keepingPlace {
                let relative = parentMatrix.inverse * worldMatrix(of: layers[i].id, at: time)
                guard updated[i].setLocalMatrix(relative, at: time) else { return false }
            }
            updated[i].parentID = parentID
        }
        layers = updated
        return true
    }

    /// Sets the matte and hides its provider in the layer stack. Cycles and missing providers are refused.
    public mutating func setMatte(_ matte: TrackMatte?, of layerID: UUID) {
        guard let index = layerIndex(layerID) else { return }
        if let matte {
            guard let provider = layerIndex(matte.layerID) else { return }
            var current: UUID? = matte.layerID
            var visited: Set<UUID> = [layerID]
            while let id = current {
                guard visited.insert(id).inserted else { return }
                current = layer(id)?.matte?.layerID
            }
            layers[provider].switches.isVisible = false
        }
        layers[index].matte = matte
    }

    /// Switches transform dimensionality, preserving XY values and animation.
    public mutating func setThreeD(_ is3D: Bool, of ids: Set<UUID>) {
        for i in layers.indices where ids.contains(layers[i].id) { layers[i].setThreeD(is3D) }
    }
}

extension Layer {
    /// Converts keyframed position, anchor and scale to the selected number of dimensions.
    public mutating func setThreeD(_ is3D: Bool) {
        guard switches.is3D != is3D else { return }
        if !is3D, case .camera = source { return }
        switches.is3D = is3D
        func convert(_ property: inout AnimatedProperty, z: Double) {
            func value(_ value: PropertyValue) -> PropertyValue {
                if is3D, case .vec2(let p) = value { return .vec3(Vec3(p.x, p.y, z)) }
                if !is3D, case .vec3(let p) = value { return .vec2(Vec2(p.x, p.y)) }
                return value
            }
            property.base = value(property.base)
            property.keyframes = property.keyframes.map { original in
                var key = original
                key.value = value(key.value)
                if !is3D {
                    key.spatialIn?.z = 0
                    key.spatialOut?.z = 0
                }
                if !property.isSpatial {
                    func resize(_ ease: [TemporalEase]) -> [TemporalEase] {
                        guard ease.count > 1 else { return ease }
                        if !is3D { return Array(ease.prefix(2)) }
                        return Array(ease.prefix(2)) + [TemporalEase(speed: 0)]
                    }
                    key.easeIn = resize(key.easeIn)
                    key.easeOut = resize(key.easeOut)
                }
                return key
            }
        }
        convert(&transform.anchorPoint, z: 0)
        convert(&transform.position, z: 0)
        convert(&transform.scale, z: 100)
    }

    /// Decomposes orthogonal basis columns as signed scale and rotation, verifying the recomposition.
    /// Arbitrary shear cannot be stored by the layer's translation/rotation/scale transform.
    mutating func setLocalMatrix(_ matrix: Matrix4, at time: MediaTime) -> Bool {
        let local = layerTime(at: time), is3D = switches.is3D
        let (c0, c1, c2, _) = matrix.columns
        let x = Vec3(c0.x, c0.y, c0.z), y = Vec3(c1.x, c1.y, c1.z), z = Vec3(c2.x, c2.y, c2.z)
        let anchor = transform.anchorPoint.value(at: local).vec3 ?? .zero
        var candidate = transform
        let place = matrix.apply(is3D ? anchor : Vec3(anchor.x, anchor.y, 0))
        if is3D {
            let sx = simd_length(x), sy = simd_length(y), sz = simd_length(z)
            let nx = sx > 0 ? x / sx : (sy > 0 && sz > 0 ? simd_normalize(simd_cross(y, z)) : Vec3(1, 0, 0))
            let ny = sy > 0 ? y / sy : (sz > 0 ? simd_normalize(simd_cross(z, nx)) : Vec3(0, 1, 0))
            let cross = simd_cross(nx, ny)
            let sign: Double = simd_dot(z, cross) < 0 ? -1 : 1
            let cosineY = hypot(cross.y, cross.z)
            let angleY = atan2(cross.x, cosineY)
            let angleX = cosineY > 1e-12 ? atan2(-cross.y, cross.z) : atan2(ny.z, ny.y)
            let angleZ = cosineY > 1e-12 ? atan2(-ny.x, nx.x) : 0
            let degrees = 180 / Double.pi
            candidate.setPositionValue(.vec3(place), at: local)
            candidate.scale.setValue(.vec3(Vec3(sx, sy, sz * sign) * 100), at: local)
            candidate.orientation.setValue(.vec3(Vec3(angleX, angleY, angleZ) * degrees), at: local)
            candidate.rotation.setValue(.number(0), at: local)
            candidate.xRotation.setValue(.number(0), at: local)
            candidate.yRotation.setValue(.number(0), at: local)
        } else {
            let sx = hypot(x.x, x.y)
            let rotation = sx > 0 ? atan2(x.y, x.x) : atan2(-y.x, y.y)
            let sy = -sin(rotation) * y.x + cos(rotation) * y.y
            candidate.setPositionValue(.vec2(Vec2(place.x, place.y)), at: local)
            candidate.scale.setValue(.vec2(Vec2(sx, sy) * 100), at: local)
            candidate.rotation.setValue(.number(rotation * 180 / .pi), at: local)
        }
        let reconstructed = candidate.matrix(at: local, is3D: is3D).simd
        for column in 0..<4 {
            for row in 0..<4 where !(abs(reconstructed[column][row] - matrix.simd[column][row]) <= 1e-9) {
                return false
            }
        }
        transform = candidate
        return true
    }
}
