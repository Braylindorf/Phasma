// OWNER: lead (contract). These signatures and their documented meaning are fixed. The Core workstream
// owns the bodies and adds the rest of the editing operations in its own files beside this one.
//
// Every editing operation is a pure function of (value, arguments): it changes the value it is called
// on and nothing else, and it leaves the document valid (see `Project.validate`). The interface commits
// edits through `EditorSession`, one undo step per gesture.
import Foundation

extension Composition {
    // MARK: Layers

    /// Adds `layer` at `index` (0 = the top of the stack; nil = the top).
    public mutating func insertLayer(_ layer: Layer, at index: Int? = nil) {
        layers.insert(layer, at: min(max(index ?? 0, 0), layers.count))
    }

    /// Removes layers. Other layers that named one of them as parent or matte lose that link; a child
    /// keeps the place it had at `time` (its transform is rewritten into composition space).
    public mutating func removeLayers(_ ids: Set<UUID>, at time: MediaTime = .zero) {
        var survivors = layers.filter { !ids.contains($0.id) }
        for index in survivors.indices {
            if let parent = survivors[index].parentID, ids.contains(parent) {
                let matrix = worldMatrix(of: survivors[index].id, at: time)
                if !survivors[index].setLocalMatrix(matrix, at: time) {
                    let local = survivors[index].layerTime(at: time)
                    let transform = survivors[index].transform
                    let anchor = transform.anchorPoint.value(at: local).vec3 ?? .zero
                    let position = matrix.apply(anchor)
                    let value: PropertyValue = survivors[index].switches.is3D ? .vec3(position) : .vec2(Vec2(position.x, position.y))
                    survivors[index].transform.setPositionValue(value, at: local)
                }
                survivors[index].parentID = nil
            }
            if let matte = survivors[index].matte, ids.contains(matte.layerID) { survivors[index].matte = nil }
            survivors[index].remapLayerInputs { ids.contains($0) ? nil : $0 }
        }
        layers = survivors
    }

    /// Copies of the layers, each placed directly above its original, with fresh ids throughout
    /// (masks, effects, shape items, keyframes). Links between duplicated layers point at the copies;
    /// links to layers that weren't duplicated are kept. Returns the new layers' ids, in stack order.
    @discardableResult
    public mutating func duplicateLayers(_ ids: Set<UUID>) -> [UUID] {
        var mapping: [UUID: UUID] = [:]
        for id in ids { mapping[id] = UUID() }
        var result: [Layer] = []
        var created: [UUID] = []
        for layer in layers {
            if let newID = mapping[layer.id] {
                var copy = layer
                copy.id = newID
                copy.name = Self.duplicateName(layer.name)
                if let parent = copy.parentID, let mapped = mapping[parent] { copy.parentID = mapped }
                if let matte = copy.matte, let mapped = mapping[matte.layerID] { copy.matte?.layerID = mapped }
                copy.refreshElementIDs()
                copy.remapLayerInputs { mapping[$0] ?? $0 }
                result.append(copy)
                created.append(newID)
            }
            result.append(layer)
        }
        layers = result
        return created
    }

    /// "Solid 1" → "Solid 2", "Title" → "Title 2", as After Effects numbers duplicates.
    static func duplicateName(_ name: String) -> String {
        let parts = name.split(separator: " ", omittingEmptySubsequences: false)
        if let last = parts.last, let number = Int(last), number < Int.max, parts.count > 1 {
            return parts.dropLast().joined(separator: " ") + " \(number + 1)"
        }
        return name + " 2"
    }

    /// Moves layers so they sit together starting at `index` of the stack that remains once they are
    /// taken out, keeping their order among themselves.
    public mutating func moveLayers(_ ids: Set<UUID>, to index: Int) {
        let moving = layers.filter { ids.contains($0.id) }
        var rest = layers.filter { !ids.contains($0.id) }
        rest.insert(contentsOf: moving, at: min(max(index, 0), rest.count))
        layers = rest
    }

    // MARK: Parenting

    /// True when making `parent` the parent of `child` would close a loop (or they are the same layer).
    public func parentingWouldCycle(child: UUID, parent: UUID) -> Bool {
        var current: UUID? = parent
        var steps = 0
        while let id = current, steps <= layers.count {
            if id == child { return true }
            current = layer(id)?.parentID
            steps += 1
        }
        return false
    }

    /// The matrix that carries `layerID`'s pixel space into composition space at composition time
    /// `time`: its own transform and every ancestor's, each evaluated on its own clock. From keyframed
    /// values; PhasmaEval computes the same with expressions applied.
    public func worldMatrix(of layerID: UUID, at time: MediaTime) -> Matrix4 {
        var matrix = Matrix4.identity
        var current: UUID? = layerID
        var steps = 0
        while let id = current, let layer = layer(id), steps <= layers.count {
            matrix = layer.transform.matrix(at: layer.layerTime(at: time), is3D: layer.switches.is3D) * matrix
            current = layer.parentID
            steps += 1
        }
        return matrix
    }

    // MARK: Properties and keyframes

    /// The property at `path` of layer `layerID`.
    public func property(_ path: PropertyPath, of layerID: UUID) -> AnimatedProperty? {
        layer(layerID)?.property(at: path)
    }

    /// Sets a property's value at composition time `time`: changes the constant value, or changes or
    /// adds a keyframe when the property is animated. Returns false when there is no such property or
    /// the value is of the wrong kind.
    @discardableResult
    public mutating func setValue(_ value: PropertyValue, of path: PropertyPath, layer layerID: UUID, at time: MediaTime) -> Bool {
        guard time.isDocumentTime, value.hasFiniteNumbers, let index = layerIndex(layerID),
              let current = layers[index].property(at: path), current.kind == value.kind else { return false }
        let layerTime = layers[index].layerTime(at: frameRate.round(time))
        return layers[index].updateProperty(at: path) { $0.setValue(value, at: layerTime) }
    }

    /// The stopwatch: turns a property's animation on (a first keyframe at `time`) or off.
    @discardableResult
    public mutating func setAnimated(_ animated: Bool, of path: PropertyPath, layer layerID: UUID, at time: MediaTime) -> Bool {
        guard time.isDocumentTime, let index = layerIndex(layerID) else { return false }
        let layerTime = layers[index].layerTime(at: frameRate.round(time))
        return layers[index].updateProperty(at: path) { $0.setAnimated(animated, at: layerTime) }
    }

    // MARK: Time

    /// Moves a layer in time by `delta` (frame-aligned): its start, in and out points together, so its
    /// keyframes move with it.
    public mutating func shiftLayer(_ layerID: UUID, by delta: MediaTime) {
        guard delta.isDocumentTime else { return }
        let delta = frameRate.round(delta)
        updateLayer(layerID) { $0.shift(by: delta) }
    }

    /// Sets a layer's in or out point (trims it), keeping at least one frame of length.
    public mutating func trimLayer(_ layerID: UUID, inPoint: MediaTime? = nil, outPoint: MediaTime? = nil) {
        let rate = frameRate
        let frame = rate.frameDuration
        updateLayer(layerID) {
            if let inPoint { $0.inPoint = min(rate.round(inPoint), $0.outPoint - frame) }
            if let outPoint { $0.outPoint = max(rate.round(outPoint), $0.inPoint + frame) }
        }
    }
}

extension Project {
    /// Adds a composition and returns its id.
    @discardableResult
    public mutating func addComposition(_ composition: Composition) -> UUID {
        compositions.append(composition)
        return composition.id
    }

    /// True when showing composition `nested` inside composition `container` would make a
    /// composition contain itself, directly or through other compositions.
    public func nestingWouldCycle(nested: UUID, container: UUID) -> Bool {
        if nested == container { return true }
        var visited = Set<UUID>()
        func contains(_ id: UUID) -> Bool {
            guard visited.insert(id).inserted, let composition = composition(id) else { return false }
            for layer in composition.layers {
                if let child = layer.source.compositionID, child == container || contains(child) { return true }
            }
            return false
        }
        return contains(nested)
    }
}
