import Foundation
import simd

/// The stable address of a selected keyframe.
public struct KeyframeLocator: Hashable, Sendable {
    public var layerID: UUID
    public var path: PropertyPath
    public var keyframeID: UUID

    public init(layerID: UUID, path: PropertyPath, keyframeID: UUID) {
        self.layerID = layerID
        self.path = path
        self.keyframeID = keyframeID
    }
}

/// Interpolation commands for a keyframe selection.
public enum EaseKind: Sendable { case linear, easyEase, easyEaseIn, easyEaseOut, hold, autoBezier }

/// Keys captured relative to the earliest copied key in composition time.
public struct KeyframeClipboard: Hashable, Codable, Sendable {
    public struct Item: Hashable, Codable, Sendable {
        public var path: PropertyPath
        public var keyframe: Keyframe
        var portablePath: ClipboardPropertyPath?
        var sourceLayerID: UUID?

        public init(path: PropertyPath, keyframe: Keyframe) {
            self.path = path
            self.keyframe = keyframe
        }
    }

    public var items: [Item]
    public var isEmpty: Bool { items.isEmpty }

    public init(items: [Item] = []) { self.items = items }
}

extension Composition {
    /// Inserts the sampled value at a frame on the composition clock, or selects the key already there.
    @discardableResult
    public mutating func addKeyframe(at time: MediaTime, to path: PropertyPath, layer: UUID) -> UUID? {
        guard time.isDocumentTime, let index = layerIndex(layer), layers[index].spec(at: path)?.isAnimatable != false else { return nil }
        let local = layers[index].layerTime(at: frameRate.round(time))
        var id: UUID?
        layers[index].updateProperty(at: path) { property in
            if let key = property.keyframe(at: local) {
                id = key.id
            } else {
                let key = Keyframe(time: local, value: property.value(at: local))
                if property.isAnimated {
                    property.setValue(key.value, at: local)
                    id = property.keyframe(at: local)?.id
                } else {
                    property.insertKeyframe(key)
                    id = key.id
                }
            }
        }
        return id
    }

    /// Deletes selected keys. The final removed key becomes the constant value if none remain.
    public mutating func removeKeyframes(_ keys: [KeyframeLocator]) {
        editKeys(keys) { property, ids, _ in
            if property.keyframes.allSatisfy({ ids.contains($0.id) }), let last = property.keyframes.last {
                property.base = last.value
            }
            property.keyframes.removeAll { ids.contains($0.id) }
        }
    }

    /// Shifts keys together by a composition-time offset. The moving keys win collisions.
    @discardableResult
    public mutating func moveKeyframes(_ keys: [KeyframeLocator], by delta: MediaTime) -> [KeyframeLocator] {
        guard delta.isDocumentTime else { return [] }
        let rate = frameRate
        retimeKeys(keys) { key, start, _ in
            let time = rate.round(start + key.time + delta) - start
            if time.isDocumentTime { key.time = time }
        }
        var seen = Set<KeyframeLocator>()
        return keys.filter { seen.insert($0).inserted && property($0.path, of: $0.layerID)?.keyframe(id: $0.keyframeID) != nil }
    }

    /// Changes the spacing of selected keys around a pivot in composition time, keeping the shape of
    /// the animation: times are multiplied by `factor` about the pivot and each key's ease speeds are
    /// divided by it (influences are fractions of the interval, so they stay), as a Time Stretch does.
    public mutating func scaleKeyframes(_ keys: [KeyframeLocator], about pivot: MediaTime, factor: Double) {
        guard pivot.isDocumentTime, factor.isFinite, factor > 0 else { return }
        let rate = frameRate
        retimeKeys(keys) { key, start, _ in
            let time = rate.round(pivot + (start + key.time - pivot).scaled(by: factor)) - start
            guard time.isDocumentTime else { return }
            key.time = time
            key.easeIn = key.easeIn.map { TemporalEase(influence: $0.influence, speed: $0.speed / factor) }
            key.easeOut = key.easeOut.map { TemporalEase(influence: $0.influence, speed: $0.speed / factor) }
        }
    }

    /// Changes either side of each selected key, seeding new Bézier handles from the prior slope.
    public mutating func setInterpolation(_ keys: [KeyframeLocator], in incoming: KeyInterpolation?, out outgoing: KeyInterpolation?) {
        editKeys(keys) { property, ids, _ in
            property.convertInterpolation(in: incoming, out: outgoing, of: ids)
        }
    }

    /// Sets linear, hold, Easy Ease or automatic Bézier handles on the selection.
    public mutating func applyEase(_ kind: EaseKind, to keys: [KeyframeLocator]) {
        switch kind {
        case .linear: setInterpolation(keys, in: .linear, out: .linear)
        // Hold is an outgoing interpolation (the value stays until the next key): the incoming side
        // keeps what it had, as After Effects' Toggle Hold Keyframe does.
        case .hold: setInterpolation(keys, in: nil, out: .hold)
        case .easyEase: setEase(keys, easeIn: [.easy], easeOut: [.easy])
        case .easyEaseIn: setEase(keys, easeIn: [.easy], easeOut: nil)
        case .easyEaseOut: setEase(keys, easeIn: nil, easeOut: [.easy])
        case .autoBezier:
            editKeys(keys) { property, ids, _ in property.makeAutoBezier(keys: ids) }
        }
    }

    /// Sets the specified sides to Bézier with the supplied per-dimension easing.
    public mutating func setEase(_ keys: [KeyframeLocator], easeIn: [TemporalEase]?, easeOut: [TemporalEase]?) {
        editKeys(keys) { property, ids, _ in
            func valid(_ eases: [TemporalEase]) -> Bool {
                let dimensions = property.isSpatial ? 1 : max(property.kind.dimensions == 4 ? 1 : property.kind.dimensions, 1)
                return (eases.count == 1 || eases.count == dimensions)
                    && eases.allSatisfy { $0.speed.isFinite && (0...1).contains($0.influence) }
            }
            let incoming = easeIn.flatMap { valid($0) ? $0 : nil }
            let outgoing = easeOut.flatMap { valid($0) ? $0 : nil }
            var updated = property.keyframes
            for i in updated.indices where ids.contains(updated[i].id) {
                if let incoming { updated[i].interpolationIn = .bezier; updated[i].easeIn = incoming }
                if let outgoing { updated[i].interpolationOut = .bezier; updated[i].easeOut = outgoing }
                if incoming != nil || outgoing != nil { updated[i].isAutoBezier = false }
            }
            property.keyframes = updated
        }
    }

    /// Replaces the key's spatial handles. Nil clears the handle on that side.
    public mutating func setSpatialTangents(_ key: KeyframeLocator, in incoming: Vec3?, out outgoing: Vec3?) {
        guard [incoming, outgoing].compactMap({ $0 }).allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { return }
        editKeys([key]) { property, ids, _ in
            guard property.isSpatial, let index = property.keyframes.firstIndex(where: { ids.contains($0.id) }) else { return }
            var updated = property.keyframes
            updated[index].spatialIn = incoming
            updated[index].spatialOut = outgoing
            property.keyframes = updated
        }
    }

    /// Reverses the selection around its first and last keys, including their handles.
    public mutating func timeReverseKeyframes(_ keys: [KeyframeLocator]) {
        let times = keys.compactMap { locator -> MediaTime? in
            guard let layer = layer(locator.layerID), let key = layer.property(at: locator.path)?.keyframe(id: locator.keyframeID) else { return nil }
            return layer.startTime + key.time
        }
        guard let first = times.min(), let last = times.max(), first < last else { return }
        let rate = frameRate
        editKeys(keys) { property, ids, start in
            property.reverseKeys(ids, startTime: start, frameRate: rate) { local in
                rate.round(first + (last - (start + local))) - start
            }
        }
    }

    /// Copies keys in stack order, normalizing their times to the earliest one.
    public func copyKeyframes(_ keys: [KeyframeLocator]) -> KeyframeClipboard {
        let byLayer = Dictionary(grouping: Set(keys), by: \.layerID)
        var items: [KeyframeClipboard.Item] = []
        for layer in layers {
            for locator in (byLayer[layer.id] ?? []).sorted(by: {
                ($0.path.description, $0.keyframeID.uuidString) < ($1.path.description, $1.keyframeID.uuidString)
            }) {
                guard var key = layer.property(at: locator.path)?.keyframe(id: locator.keyframeID) else { continue }
                key.time += layer.startTime
                var item = KeyframeClipboard.Item(path: locator.path, keyframe: key)
                item.portablePath = ClipboardPropertyPath(matching: locator.path, in: layer)
                item.sourceLayerID = layer.id
                items.append(item)
            }
        }
        guard let first = items.map(\.keyframe.time).min() else { return .init() }
        for index in items.indices { items[index].keyframe.time -= first }
        return .init(items: items)
    }

    /// Pastes matching properties at composition time, generating fresh ids and replacing collisions.
    @discardableResult
    public mutating func pasteKeyframes(_ clipboard: KeyframeClipboard, at time: MediaTime, onto layers: Set<UUID>) -> [KeyframeLocator] {
        guard time.isDocumentTime else { return [] }
        let rate = frameRate
        let targets = self.layers.indices.filter { layers.contains(self.layers[$0].id) }
        var seen = Set<UUID>()
        let sources = clipboard.items.compactMap(\.sourceLayerID).filter { seen.insert($0).inserted }
        let pairs = sources.count > 1 && sources.count == targets.count
        var pasted: [KeyframeLocator] = []
        for (ordinal, index) in targets.enumerated() {
            let layer = self.layers[index]
            let start = layer.startTime
            for item in clipboard.items where !pairs || item.sourceLayerID == sources[ordinal] {
                let path = layer.property(at: item.path) != nil ? item.path : item.portablePath?.path(in: layer)
                guard let path, layer.property(at: path)?.kind == item.keyframe.value.kind,
                      layer.spec(at: path)?.isAnimatable != false, item.keyframe.value.hasFiniteNumbers,
                      item.keyframe.time.isDocumentTime, item.keyframe.hasValidHandles else { continue }
                var key = item.keyframe
                key.id = UUID()
                key.time = rate.round(time + key.time) - start
                guard key.time.isDocumentTime else { continue }
                if self.layers[index].updateProperty(at: path, { $0.insertKeyframe(key) }) {
                    pasted.append(KeyframeLocator(layerID: layer.id, path: path, keyframeID: key.id))
                }
            }
        }
        return pasted.filter { property($0.path, of: $0.layerID)?.keyframe(id: $0.keyframeID) != nil }
    }

    /// Attaches, disables or removes a property's expression without changing its keyframed value.
    public mutating func setExpression(_ source: ExpressionSource?, on path: PropertyPath, layer: UUID) {
        updateLayer(layer) { $0.updateProperty(at: path) { $0.expression = source } }
    }

    /// Returns sorted, distinct key times on the composition clock, optionally restricted to visible rows.
    public func keyframeTimes(of layerID: UUID, visibleOnly paths: Set<PropertyPath>?) -> [MediaTime] {
        guard let layer = layer(layerID) else { return [] }
        var times: Set<MediaTime> = []
        for (path, property) in layer.animatedProperties() where paths?.contains(path) ?? true {
            for key in property.keyframes { times.insert(key.time + layer.startTime) }
        }
        return times.sorted()
    }

    /// Snap candidates from the work area, composition markers and layers outside the moving selection.
    public func snapTargets(excluding ids: Set<UUID>) -> [MediaTime] {
        var times: Set<MediaTime> = [workArea.start, workArea.end]
        for marker in markers {
            times.insert(marker.time)
            if marker.duration > .zero { times.insert(marker.time + marker.duration) }
        }
        for layer in layers where !ids.contains(layer.id) {
            times.insert(layer.inPoint)
            times.insert(layer.outPoint)
            for (_, property) in layer.animatedProperties() {
                for key in property.keyframes { times.insert(key.time + layer.startTime) }
            }
            for marker in layer.markers {
                times.insert(layer.startTime + marker.time)
                if marker.duration > .zero { times.insert(layer.startTime + marker.time + marker.duration) }
            }
        }
        return times.sorted()
    }

    private mutating func editKeys(_ keys: [KeyframeLocator], _ edit: (inout AnimatedProperty, Set<UUID>, MediaTime) -> Void) {
        for (id, locators) in Dictionary(grouping: keys, by: \.layerID) {
            updateLayer(id) { layer in
                let start = layer.startTime
                for (path, selection) in Dictionary(grouping: locators, by: \.path) {
                    layer.updateProperty(at: path) { edit(&$0, Set(selection.map(\.keyframeID)), start) }
                }
            }
        }
    }

    private mutating func retimeKeys(_ keys: [KeyframeLocator], _ change: (inout Keyframe, MediaTime, Bool) -> Void) {
        editKeys(keys) { property, ids, start in
            var stayed: [Keyframe] = [], moved: [Keyframe] = []
            for var key in property.keyframes {
                if ids.contains(key.id) { change(&key, start, property.isSpatial); moved.append(key) }
                else { stayed.append(key) }
            }
            property.keyframes = AnimatedProperty.sortedUnique(stayed + moved)
        }
    }
}

extension Keyframe {
    mutating func reverseHandles(spatial: Bool) {
        swap(&interpolationIn, &interpolationOut)
        swap(&easeIn, &easeOut)
        swap(&spatialIn, &spatialOut)
        if !spatial && (value.kind == .number || value.kind == .vec2 || value.kind == .vec3) {
            easeIn = easeIn.map { TemporalEase(influence: $0.influence, speed: -$0.speed) }
            easeOut = easeOut.map { TemporalEase(influence: $0.influence, speed: -$0.speed) }
        }
    }
}

extension AnimatedProperty {
    mutating func reverseKeys(_ selection: Set<UUID>? = nil, startTime: MediaTime, frameRate: FrameRate,
                              mapping: (MediaTime) -> MediaTime) {
        var stationary: [Keyframe] = [], reversed: [Keyframe] = [], steps: [Keyframe] = []
        func selected(_ key: Keyframe) -> Bool { selection?.contains(key.id) ?? true }
        for i in keyframes.indices.reversed() {
            var key = keyframes[i]
            guard selected(key) else { stationary.append(key); continue }
            if i + 1 < keyframes.count, selected(keyframes[i + 1]),
               key.interpolationOut == .hold || !kind.interpolates {
                let next = keyframes[i + 1]
                if let index = reversed.indices.last { reversed[index].interpolationOut = .hold }
                let mirrored = startTime + mapping(next.time)
                let following = frameRate.time(ofFrame: frameRate.frameIndex(at: mirrored) + 1) - startTime
                if following < mapping(key.time) {
                    steps.append(Keyframe(time: following, value: key.value, interpolationOut: .hold))
                }
            }
            key.time = mapping(key.time)
            key.reverseHandles(spatial: isSpatial)
            reversed.append(key)
        }
        keyframes = Self.sortedUnique(stationary + steps + reversed)
    }
}
