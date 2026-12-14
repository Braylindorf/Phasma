import Foundation

/// The point of the old canvas held fixed by a composition resize.
public enum CompositionAnchor: Sendable {
    case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight

    var fraction: Vec2 {
        switch self {
        case .topLeft: Vec2(0, 0)
        case .top: Vec2(0.5, 0)
        case .topRight: Vec2(1, 0)
        case .left: Vec2(0, 0.5)
        case .center: Vec2(0.5, 0.5)
        case .right: Vec2(1, 0.5)
        case .bottomLeft: Vec2(0, 1)
        case .bottom: Vec2(0.5, 1)
        case .bottomRight: Vec2(1, 1)
        }
    }
}

/// An edge or midpoint of a layer's composition-space bounds.
public enum LayerAlignment: Sendable {
    case left, horizontalCenter, right, top, verticalCenter, bottom

    var horizontal: Bool {
        switch self {
        case .left, .horizontalCenter, .right: true
        default: false
        }
    }

    func coordinate(_ rect: Rect) -> Double {
        switch self {
        case .left: rect.minX
        case .horizontalCenter: rect.center.x
        case .right: rect.maxX
        case .top: rect.minY
        case .verticalCenter: rect.center.y
        case .bottom: rect.maxY
        }
    }
}

extension Composition {
    /// Changes the canvas dimensions, translating each root's entire position animation.
    public mutating func resize(to size: PixelSize, anchor: CompositionAnchor = .center) {
        guard !size.isEmpty, size != self.size else { return }
        let delta = Vec2(Double(size.width) - Double(self.size.width), Double(size.height) - Double(self.size.height)) * anchor.fraction
        for i in layers.indices where layers[i].parentID == nil {
            layers[i].transform.translatePosition(by: Vec3(delta.x, delta.y, 0))
        }
        self.size = size
    }

    /// Changes the rate, re-snapping layer edges and the work area to its frame grid.
    public mutating func setFrameRate(_ rate: FrameRate) {
        guard rate.isUsable, rate != frameRate else { return }
        frameRate = rate
        duration = max(rate.frameDuration, rate.round(duration))
        let area = workArea
        setWorkArea(inPoint: area.start, outPoint: area.end)
        for index in layers.indices {
            let first = rate.round(layers[index].inPoint)
            layers[index].inPoint = first
            let next = rate.time(ofFrame: rate.frameIndex(at: first) + 1)
            layers[index].outPoint = max(next, rate.round(layers[index].outPoint))
        }
    }

    /// Changes the composition's length, keeping the existing layers and fitting the work area.
    public mutating func setDuration(_ time: MediaTime) {
        guard time.isDocumentTime else { return }
        duration = max(frameRate.frameDuration, frameRate.round(time))
        setWorkArea(inPoint: workArea.start, outPoint: workArea.end)
    }

    /// Sets work area edges, preserving a span of at least one frame inside the composition.
    public mutating func setWorkArea(inPoint: MediaTime? = nil, outPoint: MediaTime? = nil) {
        let frame = frameRate.frameDuration
        let last = min(duration, max(frame, frameRate.round(outPoint ?? workArea.end)))
        let first = max(.zero, min(last - frame, frameRate.round(inPoint ?? workArea.start)))
        workArea = TimeRange(start: first, end: last)
    }

    /// Trims the composition to the work area and makes its first frame the composition origin.
    public mutating func trimToWorkArea() {
        guard workArea.duration > .zero else { return }
        let range = workArea
        for i in layers.indices { layers[i].shift(by: -range.start) }
        for i in markers.indices { markers[i].time -= range.start }
        duration = range.duration
        workArea = TimeRange(start: .zero, duration: duration)
    }

    /// Inserts or updates a composition marker or a marker on a layer, using composition time.
    public mutating func setMarker(_ marker: Marker, on layerID: UUID? = nil) {
        var marker = marker
        marker.time = frameRate.round(marker.time)
        marker.duration = max(.zero, frameRate.round(marker.duration))
        if let layerID {
            updateLayer(layerID) {
                marker.time -= $0.startTime
                $0.markers.setMarker(marker)
            }
        } else { markers.setMarker(marker) }
    }

    /// Removes markers by id from a layer or from the composition.
    public mutating func removeMarkers(_ ids: Set<UUID>, from layerID: UUID? = nil) {
        if let layerID { updateLayer(layerID) { $0.markers.removeAll { ids.contains($0.id) } } }
        else { markers.removeAll { ids.contains($0.id) } }
    }

    /// Moves selected layers to the front, keeping their relative order.
    public mutating func bringToFront(_ ids: Set<UUID>) { moveLayers(ids, to: 0) }

    /// Moves selected layers to the back, keeping their relative order.
    public mutating func sendToBack(_ ids: Set<UUID>) { moveLayers(ids, to: layers.count) }

    /// Steps the selection toward the front by one unselected layer.
    public mutating func bringForward(_ ids: Set<UUID>) {
        for i in layers.indices.dropFirst() where ids.contains(layers[i].id) && !ids.contains(layers[i - 1].id) {
            layers.swapAt(i, i - 1)
        }
    }

    /// Steps the selection toward the back by one unselected layer.
    public mutating func sendBackward(_ ids: Set<UUID>) {
        for i in layers.indices.dropLast().reversed() where ids.contains(layers[i].id) && !ids.contains(layers[i + 1].id) {
            layers.swapAt(i, i + 1)
        }
    }

    /// Fits the unrotated source to a centered box with the supplied dimensions, preserving aspect ratio.
    /// Pass the source size for footage, nested compositions or sources whose bounds were measured.
    public mutating func fit(layer id: UUID, to size: PixelSize, sourceSize: PixelSize? = nil, at time: MediaTime = .zero) {
        guard let index = layerIndex(id), !size.isEmpty else { return }
        let time = frameRate.round(time)
        let compCenter = Vec2(Double(self.size.width) / 2, Double(self.size.height) / 2)
        let target = Rect(x: compCenter.x - Double(size.width) / 2, y: compCenter.y - Double(size.height) / 2,
                          width: Double(size.width), height: Double(size.height))
        let fallback: PixelSize
        if case .solid(let solid) = layers[index].source { fallback = solid.size }
        else { fallback = self.size }
        let source = sourceSize ?? fallback
        guard !source.isEmpty else { return }
        let localBounds = Rect(x: 0, y: 0, width: Double(source.width), height: Double(source.height))
        fit(layer: id, to: target, bounds: localBounds, at: time)
    }

    /// Uniformly scales the layer's sampled world bounds into the target and centers them.
    public mutating func fit(layer id: UUID, to target: Rect, bounds localBounds: Rect, at time: MediaTime = .zero) {
        guard let index = layerIndex(id), !target.isEmpty, !localBounds.isEmpty else { return }
        let time = frameRate.round(time)
        let old = worldMatrix(of: id, at: time).boundingBox(of: localBounds)
        guard !old.isEmpty else { return }
        let factor = min(target.width / old.width, target.height / old.height)
        guard factor.isFinite, factor > 0 else { return }
        let local = layers[index].layerTime(at: time)
        let property = layers[index].transform.scale
        if let scale = property.value(at: local).vec3 {
            let new = scale * factor
            layers[index].transform.scale.setValue(layers[index].switches.is3D ? .vec3(new) : .vec2(Vec2(new.x, new.y)), at: local)
        }
        let current = worldMatrix(of: id, at: time).boundingBox(of: localBounds)
        translateLayers([id: target.center - current.center], at: time)
    }

    /// Aligns selected layer bounds to the same edge or midpoint of the target or selection.
    public mutating func alignLayers(_ alignment: LayerAlignment, bounds: [UUID: Rect], to target: Rect? = nil, at time: MediaTime = .zero) {
        guard let target = target ?? bounds.values.reduce(nil as Rect?, { rect, next in rect.map { $0.union(next) } ?? next }) else { return }
        let coordinate = alignment.coordinate(target)
        translateLayers(bounds.mapValues {
            let delta = coordinate - alignment.coordinate($0)
            return alignment.horizontal ? Vec2(delta, 0) : Vec2(0, delta)
        }, at: time)
    }

    /// Evenly spaces the chosen feature of each layer's bounds, keeping the two outer layers fixed.
    public mutating func distributeLayers(_ alignment: LayerAlignment, bounds: [UUID: Rect], at time: MediaTime = .zero) {
        let ordered = layers.compactMap { layer in bounds[layer.id].map { (layer.id, alignment.coordinate($0)) } }
            .sorted { $0.1 < $1.1 }
        guard ordered.count > 2, let first = ordered.first, let last = ordered.last else { return }
        let step = (last.1 - first.1) / Double(ordered.count - 1)
        var deltas: [UUID: Vec2] = [:]
        for (i, item) in ordered.enumerated() {
            let delta = first.1 + step * Double(i) - item.1
            deltas[item.0] = alignment.horizontal ? Vec2(delta, 0) : Vec2(0, delta)
        }
        translateLayers(deltas, at: time)
    }

    private mutating func translateLayers(_ deltas: [UUID: Vec2], at time: MediaTime) {
        let time = frameRate.round(time)
        let original = self
        for i in layers.indices {
            let layer = layers[i]
            guard var desired = deltas[layer.id], desired.x.isFinite, desired.y.isFinite else { continue }
            var ancestor = layer.parentID, remaining = layers.count
            while let id = ancestor, remaining > 0 {
                if let inherited = deltas[id] { desired -= inherited; break }
                ancestor = original.layer(id)?.parentID
                remaining -= 1
            }
            if desired == .zero { continue }
            let parent = layer.parentID.map { original.worldMatrix(of: $0, at: time) } ?? .identity
            guard parent.isInvertible else { continue }
            let inverse = parent.inverse
            let delta = inverse.apply(Vec3(desired.x, desired.y, 0)) - inverse.apply(Vec3.zero)
            let local = layer.layerTime(at: time)
            let position = layer.transform.positionValue(at: local).vec3 ?? .zero
            let place = position + delta
            layers[i].transform.setPositionValue(layer.switches.is3D ? .vec3(place) : .vec2(Vec2(place.x, place.y)), at: local)
        }
    }
}

extension AnimatedProperty {
    mutating func translate(by delta: Vec3) {
        func translated(_ value: PropertyValue) -> PropertyValue {
            switch value {
            case .vec2(let p): .vec2(p + Vec2(delta.x, delta.y))
            case .vec3(let p): .vec3(p + delta)
            default: value
            }
        }
        base = translated(base)
        keyframes = keyframes.map { key in
            var key = key
            key.value = translated(key.value)
            return key
        }
    }
}

private extension Array where Element == Marker {
    mutating func setMarker(_ marker: Marker) {
        removeAll { $0.id == marker.id }
        insert(marker, at: firstIndex { $0.time > marker.time } ?? count)
    }
}
