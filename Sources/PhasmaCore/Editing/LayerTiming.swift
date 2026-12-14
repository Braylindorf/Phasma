import Foundation

/// The composition time that stays fixed during Time Stretch.
public enum StretchPivot: Sendable { case inPoint, currentTime(MediaTime), outPoint }

extension Composition {
    /// Splits strictly inside active spans. Both halves keep their full animation and source clock.
    @discardableResult
    public mutating func splitLayers(_ ids: Set<UUID>, at time: MediaTime) -> [UUID] {
        guard time.isDocumentTime else { return [] }
        let cut = frameRate.round(time)
        var upperIDs: [UUID: UUID] = [:]
        for layer in layers where ids.contains(layer.id) && layer.inPoint < cut && cut < layer.outPoint {
            upperIDs[layer.id] = UUID()
        }
        var result: [Layer] = [], created: [UUID] = []
        for var lower in layers {
            if let id = upperIDs[lower.id] {
                var upper = lower
                upper.id = id
                upper.inPoint = cut
                upper.refreshElementIDs()
                if let parent = upper.parentID, let mapped = upperIDs[parent] { upper.parentID = mapped }
                if let matte = upper.matte, let mapped = upperIDs[matte.layerID] { upper.matte?.layerID = mapped }
                upper.remapLayerInputs { upperIDs[$0] ?? $0 }
                lower.outPoint = cut
                result.append(upper)
                created.append(id)
            }
            result.append(lower)
        }
        layers = result
        return created
    }

    /// Moves selected in points to the playhead, or trims the leading edges independently.
    public mutating func setInPoint(_ time: MediaTime, of ids: Set<UUID>, trimming: Bool) {
        setEdge(time, of: ids, trimming: trimming, leading: true)
    }

    /// Moves selected out points to the playhead, or trims the trailing edges independently.
    public mutating func setOutPoint(_ time: MediaTime, of ids: Set<UUID>, trimming: Bool) {
        setEdge(time, of: ids, trimming: trimming, leading: false)
    }

    private mutating func setEdge(_ time: MediaTime, of ids: Set<UUID>, trimming: Bool, leading: Bool) {
        guard time.isDocumentTime else { return }
        let snapped = frameRate.round(time)
        let frame = frameRate.frameDuration
        for i in layers.indices where ids.contains(layers[i].id) {
            if trimming {
                if leading { layers[i].inPoint = min(snapped, layers[i].outPoint - frame) }
                else { layers[i].outPoint = max(snapped, layers[i].inPoint + frame) }
            } else {
                let old = leading ? layers[i].inPoint : layers[i].outPoint
                layers[i].shift(by: snapped - old)
            }
        }
    }

    /// Scales time about the selected pivot, including source playback, keys and marker spans.
    public mutating func timeStretch(_ ids: Set<UUID>, factor: Double, holding pivot: StretchPivot) {
        guard factor.isFinite, factor > 0, factor != 1 else { return }
        let rate = frameRate
        for i in layers.indices where ids.contains(layers[i].id) {
            var candidate = layers[i]
            let newStretch = candidate.stretch * factor
            guard newStretch.isFinite, newStretch != 0, (100 / abs(newStretch)).isFinite else { continue }
            let fixed: MediaTime
            switch pivot {
            case .inPoint: fixed = candidate.inPoint
            case .outPoint: fixed = candidate.outPoint
            case .currentTime(let time): fixed = rate.round(time)
            }
            func map(_ time: MediaTime) -> MediaTime {
                rate.round(fixed + (time - fixed).scaled(by: factor))
            }
            let oldStart = candidate.startTime, start = map(candidate.startTime)
            candidate.startTime = start
            candidate.inPoint = map(candidate.inPoint)
            candidate.outPoint = max(candidate.inPoint + rate.frameDuration, map(candidate.outPoint))
            candidate.stretch = newStretch
            candidate.mapStoredProperties { property in
                property.keyframes = AnimatedProperty.sortedUnique(property.keyframes.map { key in
                    var key = key
                    key.time = map(oldStart + key.time) - start
                    key.easeIn = key.easeIn.map { TemporalEase(influence: $0.influence, speed: $0.speed / factor) }
                    key.easeOut = key.easeOut.map { TemporalEase(influence: $0.influence, speed: $0.speed / factor) }
                    return key
                })
            }
            // A sequence selector's clock stretches with the layer: its duration scales, and its offset
            // scales (edge anchors) or moves as the layer time it names does.
            if case .text(var data) = candidate.source {
                for a in data.animators.indices {
                    for s in data.animators[a].selectors.indices {
                        guard var timing = data.animators[a].selectors[s].timing else { continue }
                        timing.duration = MediaTime(ticks: max(1, timing.duration.scaled(by: factor).ticks))
                        switch timing.anchorID {
                        case TextSequenceAnchor.layerTime, TextSequenceAnchor.repeat:
                            timing.offset = fixed + (oldStart + timing.offset - fixed).scaled(by: factor) - start
                        default:
                            timing.offset = timing.offset.scaled(by: factor)
                        }
                        data.animators[a].selectors[s].timing = timing
                    }
                }
                candidate.source = .text(data)
            }
            candidate.markers = candidate.markers.map { marker in
                var marker = marker
                let first = map(oldStart + marker.time)
                marker.duration = map(oldStart + marker.time + marker.duration) - first
                marker.time = first - start
                return marker
            }
            if candidate.startTime.isDocumentTime && candidate.inPoint.isDocumentTime && candidate.outPoint.isDocumentTime {
                layers[i] = candidate
            }
        }
    }

    /// Reverses the visible frames, animation and markers inside each selected layer's span.
    /// The overload with source lengths preserves reverse playback of already-reversed footage.
    public mutating func reverseLayers(_ ids: Set<UUID>) {
        reverseLayers(ids, sourceDurations: [:])
    }

    /// Uses source lengths keyed by layer id when reversing layers whose source clock starts at the end.
    public mutating func reverseLayers(_ ids: Set<UUID>, sourceDurations: [UUID: MediaTime]) {
        for i in layers.indices where ids.contains(layers[i].id) {
            var layer = layers[i]
            let first = layer.layerTime(at: layer.inPoint)
            let last = layer.layerTime(at: previousFrame(before: layer.outPoint))
            func reverse(_ time: MediaTime) -> MediaTime { first + (last - time) }
            if !layer.isTimeRemapEnabled {
                let duration = sourceDurations[layer.id] ?? layer.range.duration.scaled(by: 100 / abs(layer.stretch))
                layer.timeRemap = sourceClock(for: layer, duration: duration)
                layer.isTimeRemapEnabled = true
            }
            let start = layer.startTime, rate = frameRate
            layer.mapStoredProperties { $0.reverseKeys(startTime: start, frameRate: rate, mapping: reverse) }
            layer.markers = layer.markers.map { marker in
                var marker = marker
                marker.time = reverse(marker.time + marker.duration)
                return marker
            }.sorted { $0.time < $1.time }
            layers[i] = layer
        }
    }

    /// Places layers in the given order beginning at the earliest selected in point.
    public mutating func sequenceLayers(_ ids: [UUID], overlap: MediaTime) {
        guard overlap.isDocumentTime else { return }
        let selected = Set(ids)
        guard var cursor = layers.lazy.filter({ selected.contains($0.id) }).map(\.inPoint).min() else { return }
        let overlap = max(.zero, frameRate.round(overlap))
        var visited: Set<UUID> = []
        for id in ids where visited.insert(id).inserted {
            guard let index = layerIndex(id) else { continue }
            layers[index].shift(by: cursor - layers[index].inPoint)
            cursor = max(cursor + frameRate.frameDuration, layers[index].outPoint - overlap)
        }
    }

    /// Enables a remap initialized from the current source clock, or restores stretch-based playback.
    public mutating func enableTimeRemap(_ enabled: Bool, of layerID: UUID) {
        enableTimeRemap(enabled, of: layerID, sourceDuration: nil)
    }

    /// Supplies the footage or nested composition's length for negative stretch.
    public mutating func enableTimeRemap(_ enabled: Bool, of layerID: UUID, sourceDuration: MediaTime?) {
        guard let i = layerIndex(layerID), layers[i].isTimeRemapEnabled != enabled else { return }
        let layer = layers[i]
        if enabled, !layer.timeRemap.isAnimated, layer.timeRemap.expression == nil, layer.timeRemap.base == .number(0) {
            let duration = sourceDuration ?? layer.range.duration.scaled(by: 100 / abs(layer.stretch))
            layers[i].timeRemap = sourceClock(for: layer, duration: duration)
        }
        layers[i].isTimeRemapEnabled = enabled
    }

    /// Holds the source frame sampled at the playhead throughout the layer.
    public mutating func freezeFrame(_ layerID: UUID, at time: MediaTime) {
        freezeFrame(layerID, at: time, sourceDuration: nil)
    }

    /// Supplies the source's length for a layer with negative stretch.
    public mutating func freezeFrame(_ layerID: UUID, at time: MediaTime, sourceDuration: MediaTime?) {
        guard time.isDocumentTime, let index = layerIndex(layerID) else { return }
        let layer = layers[index], time = frameRate.round(time)
        let duration = sourceDuration ?? layer.range.duration.scaled(by: 100 / abs(layer.stretch))
        let sampled = layer.isTimeRemapEnabled
            ? layer.timeRemap.value(at: layer.layerTime(at: time)).number
            : layer.sourceTime(at: time, sourceDuration: duration).seconds
        guard let sampled, sampled.isFinite else { return }
        let value = PropertyValue.number(sampled)
        let key = Keyframe(time: layer.layerTime(at: time), value: value, interpolationOut: .hold)
        layers[index].timeRemap = AnimatedProperty(value, keyframes: [key])
        layers[index].isTimeRemapEnabled = true
    }

    private func sourceClock(for layer: Layer, duration: MediaTime) -> AnimatedProperty {
        let first = layer.inPoint
        let last = previousFrame(before: layer.outPoint)
        let a = Keyframe(time: layer.layerTime(at: first), value: .number(layer.sourceTime(at: first, sourceDuration: duration).seconds))
        let b = Keyframe(time: layer.layerTime(at: max(first, last)), value: .number(layer.sourceTime(at: max(first, last), sourceDuration: duration).seconds))
        return AnimatedProperty(a.value, keyframes: a.time == b.time ? [a] : [a, b])
    }

    private func previousFrame(before time: MediaTime) -> MediaTime {
        frameRate.time(ofFrame: frameRate.frameIndex(at: time) - 1)
    }
}

extension Layer {
    mutating func shift(by delta: MediaTime) {
        let start = startTime + delta, first = inPoint + delta, last = outPoint + delta
        guard start.isDocumentTime, first.isDocumentTime, last.isDocumentTime else { return }
        startTime = start
        inPoint = first
        outPoint = last
    }
}

extension MediaTime {
    /// Keeps file times within a range whose ordinary differences and frame rounding are representable.
    var isDocumentTime: Bool { (Int64.min / 4...Int64.max / 4).contains(ticks) }
}
