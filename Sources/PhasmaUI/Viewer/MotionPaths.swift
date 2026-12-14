// OWNER: Viewer workstream. Motion paths: the selected layers' position over time, sampled from the
// same evaluator the renderer uses — a dot per frame (their spacing shows speed), a box per keyframe,
// and each keyframe's spatial tangents — and the edits made by dragging them. A separated Position
// (X, Y, Z) draws the same path with a box wherever any dimension has a key and no tangents.
import Foundation
import PhasmaCore
import PhasmaEval
import simd

struct MotionPath: Hashable {
    struct Key: Hashable {
        var id: UUID
        /// Composition time of the key.
        var time: MediaTime
        var point: Vec2
        /// Tangent handle ends in composition pixels (nil = straight on that side).
        var inHandle: Vec2?
        var outHandle: Vec2?
        /// The property `id` is a key of: Position, or (separated) the first dimension keyed here.
        var path: PropertyPath = .position
        /// Separated Position: every dimension's key at this time (what dragging the marker moves).
        var dimensionKeys: [KeyframeLocator] = []

        /// The key a selection or a drag holds this marker by.
        func locator(layerID: UUID) -> KeyframeLocator { KeyframeLocator(layerID: layerID, path: path, keyframeID: id) }
    }

    var layerID: UUID
    var label: LabelColor
    /// The path's samples, one per frame, in composition pixels.
    var dots: [Vec2]
    /// Composition time of `dots[0]`, and the frame step between dots.
    var firstTime: MediaTime
    var keys: [Key]
    /// The layer's parent space → composition, at the playhead (the path is drawn in it).
    var parentWorld: Affine2
}

enum MotionPaths {
    /// Most dots one path draws; longer animations are sampled every few frames.
    static let maximumDots = 3000

    /// True when `layer`'s Position moves through keyframes at two or more times (joined or separated).
    static func hasPath(_ layer: Layer) -> Bool {
        guard let separated = layer.transform.separatedPosition else { return layer.transform.position.keyframes.count >= 2 }
        var times = Set<MediaTime>()
        for d in 0..<(layer.positionPaths.count) { times.formUnion(separated[d].keyframes.map(\.time)) }
        return times.count >= 2
    }

    /// The motion path of `layer`'s position, or nil when it has fewer than two keyframes.
    static func build(_ layer: Layer, in composition: Composition, evaluator: Evaluator, parentWorld: Affine2) -> MotionPath? {
        if layer.isPositionSeparated { return buildSeparated(layer, in: composition, evaluator: evaluator, parentWorld: parentWorld) }
        let property = layer.transform.position
        guard property.keyframes.count >= 2, let first = property.keyframes.first, let last = property.keyframes.last else { return nil }
        let rate = composition.frameRate
        let start = first.time + layer.startTime, end = last.time + layer.startTime
        let firstFrame = rate.frameIndex(at: start), lastFrame = rate.frameIndex(at: end)
        let count = max(lastFrame - firstFrame, 0) + 1
        let stride = max(1, (count + maximumDots - 1) / maximumDots)
        let address = PropertyAddress(compositionID: composition.id, layerID: layer.id, path: .position)
        var dots: [Vec2] = []
        dots.reserveCapacity(count / stride + 1)
        var frame = firstFrame
        while frame <= lastFrame {
            let t = max(rate.time(ofFrame: frame), start)
            if let v = evaluator.value(of: address, at: t)?.vec2 { dots.append(parentWorld.apply(v)) }
            frame += stride
        }
        let keys = property.keyframes.compactMap { key -> MotionPath.Key? in
            guard let v = key.value.vec2 else { return nil }
            func handle(_ t: Vec3?) -> Vec2? {
                guard let t, simd_length(Vec2(t.x, t.y)) > 1e-9 else { return nil }
                return parentWorld.apply(v + Vec2(t.x, t.y))
            }
            return MotionPath.Key(id: key.id, time: key.time + layer.startTime, point: parentWorld.apply(v),
                                  inHandle: handle(key.spatialIn), outHandle: handle(key.spatialOut))
        }
        return MotionPath(layerID: layer.id, label: layer.label, dots: dots, firstTime: rate.time(ofFrame: firstFrame), keys: keys,
                          parentWorld: parentWorld)
    }

    /// A separated Position's path: the sampled X and Y (expressions applied), and a marker at every
    /// time any dimension has a key, at the keyframed position there. Dimensions are plain numbers, so
    /// there are no spatial tangents.
    private static func buildSeparated(_ layer: Layer, in composition: Composition, evaluator: Evaluator, parentWorld: Affine2) -> MotionPath? {
        guard let separated = layer.transform.separatedPosition else { return nil }
        let paths = layer.positionPaths
        var byTime: [MediaTime: [KeyframeLocator]] = [:]
        for (d, path) in paths.enumerated() {
            for key in separated[d].keyframes {
                byTime[key.time, default: []].append(KeyframeLocator(layerID: layer.id, path: path, keyframeID: key.id))
            }
        }
        let times = byTime.keys.sorted()
        guard times.count >= 2, let firstTime = times.first, let lastTime = times.last else { return nil }
        let rate = composition.frameRate
        let start = firstTime + layer.startTime, end = lastTime + layer.startTime
        let firstFrame = rate.frameIndex(at: start), lastFrame = rate.frameIndex(at: end)
        let count = max(lastFrame - firstFrame, 0) + 1
        let stride = max(1, (count + maximumDots - 1) / maximumDots)
        let x = PropertyAddress(compositionID: composition.id, layerID: layer.id, path: .xPosition)
        let y = PropertyAddress(compositionID: composition.id, layerID: layer.id, path: .yPosition)
        var dots: [Vec2] = []
        dots.reserveCapacity(count / stride + 1)
        var frame = firstFrame
        while frame <= lastFrame {
            let t = max(rate.time(ofFrame: frame), start)
            let local = layer.layerTime(at: t)
            let vx = evaluator.value(of: x, at: t)?.number ?? separated.x.value(at: local).number ?? 0
            let vy = evaluator.value(of: y, at: t)?.number ?? separated.y.value(at: local).number ?? 0
            dots.append(parentWorld.apply(Vec2(vx, vy)))
            frame += stride
        }
        let keys = times.compactMap { time -> MotionPath.Key? in
            guard let locators = byTime[time], let first = locators.first, let v = layer.transform.positionValue(at: time).vec2 else { return nil }
            return MotionPath.Key(id: first.keyframeID, time: time + layer.startTime, point: parentWorld.apply(v), inHandle: nil, outHandle: nil,
                                  path: first.path, dimensionKeys: locators)
        }
        return MotionPath(layerID: layer.id, label: layer.label, dots: dots, firstTime: rate.time(ofFrame: firstFrame), keys: keys,
                          parentWorld: parentWorld)
    }

    private static func keyframe(_ composition: Composition, _ key: KeyframeLocator) -> Keyframe? {
        composition.property(key.path, of: key.layerID)?.keyframe(id: key.keyframeID)
    }

    /// Moves a keyframe in space by `delta` composition pixels (in the parent's space). A key of a
    /// separated Position's dimension stands for the marker at its time: every dimension key there
    /// moves (only keys that exist; a dimension without one keeps its curve).
    static func moveKey(_ key: KeyframeLocator, by delta: Vec2, in base: Composition, parentWorld: Affine2) -> Composition {
        guard let k = keyframe(base, key) else { return base }
        if key.path != .position {
            guard let layer = base.layer(key.layerID), layer.isPositionSeparated,
                  layer.positionPaths.contains(key.path), let v = layer.transform.positionValue(at: k.time).vec2 else { return base }
            let moved = parentWorld.inverse.apply(parentWorld.apply(v) + delta)
            var result = base
            for (d, path) in layer.positionPaths.prefix(2).enumerated() {
                guard let other = layer.property(at: path)?.keyframe(at: k.time) else { continue }
                result.setKeyframeValue(KeyframeLocator(layerID: key.layerID, path: path, keyframeID: other.id), to: .number(d == 0 ? moved.x : moved.y))
            }
            return result
        }
        var result = base
        let z = k.value.kind == .vec3 ? k.value.vec3?.z : nil
        guard let v = k.value.vec2 else { return base }
        let moved = parentWorld.inverse.apply(parentWorld.apply(v) + delta)
        result.setKeyframeValue(key, to: z.map { .vec3(Vec3(moved.x, moved.y, $0)) } ?? .vec2(moved))
        return result
    }

    /// Drags a keyframe's tangent handle to `pointer` (composition pixels). The dragged tangent
    /// becomes `pointer − key` in the parent's space. Unless `broken` (⌥), the other tangent turns to
    /// stay opposite, keeping its own length (or taking the dragged one's when it had none).
    static func dragTangent(_ key: KeyframeLocator, outgoing: Bool, to pointer: Vec2, broken: Bool, in base: Composition,
                            parentWorld: Affine2) -> Composition {
        guard let k = keyframe(base, key), let v = k.value.vec2 else { return base }
        let t = parentWorld.inverse.apply(pointer) - v
        let dragged = Vec3(t.x, t.y, 0)
        let other = outgoing ? k.spatialIn : k.spatialOut
        var otherResult = other
        if !broken {
            let length = other.map { simd_length(Vec2($0.x, $0.y)) } ?? 0
            let l = length > 1e-9 ? length : simd_length(t)
            let n = simd_length(t) > 1e-9 ? -t / simd_length(t) : Vec2.zero
            otherResult = Vec3(n.x * l, n.y * l, other?.z ?? 0)
        }
        var result = base
        result.setSpatialTangents(key, in: outgoing ? otherResult : dragged, out: outgoing ? dragged : otherResult)
        return result
    }

    /// ⌘-click on a key: a key with tangents becomes linear in space (both straight); a linear key
    /// gets Bézier tangents along the direction from its previous key to its next, each a third of
    /// the distance to that neighbour (a first or last key points at its one neighbour).
    static func toggleSpatialInterpolation(_ key: KeyframeLocator, in base: Composition) -> Composition {
        // Only a spatial (joined) Position has tangents in space.
        guard key.path == .position, let property = base.property(key.path, of: key.layerID), property.isSpatial,
              let index = property.keyframes.firstIndex(where: { $0.id == key.keyframeID }),
              let v = property.keyframes[index].value.vec2 else { return base }
        let k = property.keyframes[index]
        let hasTangents = [k.spatialIn, k.spatialOut].contains { $0.map { simd_length($0) > 1e-9 } ?? false }
        var result = base
        if hasTangents {
            result.setSpatialTangents(key, in: nil, out: nil)
            return result
        }
        let previous = index > 0 ? property.keyframes[index - 1].value.vec2 : nil
        let next = index + 1 < property.keyframes.count ? property.keyframes[index + 1].value.vec2 : nil
        var direction: Vec2
        switch (previous, next) {
        case let (p?, n?): direction = n - p
        case let (p?, nil): direction = v - p
        case let (nil, n?): direction = n - v
        default: return base
        }
        guard simd_length(direction) > 1e-9 else { return base }
        direction /= simd_length(direction)
        let inLength = previous.map { simd_length(v - $0) / 3 } ?? 0
        let outLength = next.map { simd_length($0 - v) / 3 } ?? 0
        let tIn = inLength > 0 ? Vec3(-direction.x * inLength, -direction.y * inLength, 0) : nil
        let tOut = outLength > 0 ? Vec3(direction.x * outLength, direction.y * outLength, 0) : nil
        result.setSpatialTangents(key, in: tIn, out: tOut)
        return result
    }
}
