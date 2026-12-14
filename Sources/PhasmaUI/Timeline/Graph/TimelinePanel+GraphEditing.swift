// OWNER: Timeline workstream. Graph editor gestures: select and drag keys in time and value (⇧ keeps one
// axis), drag a Bézier handle (its reach is the influence; in the value graph its slope is the speed, in
// the speed graph its height; ⇧ keeps the speed; a key whose sides share a speed moves both, ⌥ breaks or
// joins them), scale a selection with the transform box, marquee, pan and zoom values, fit to the view.
// While a drag is in progress the value ranges hold still.
import AppKit
import PhasmaCore

extension TimelinePanelView {
    func pressGraphPoint(_ graphPoint: GraphPoint, at point: CGPoint, flags: NSEvent.ModifierFlags, hit: TimelineHit) {
        guard let composition = shownComposition else { return }
        let ref = KeyframeRef(address: PropertyAddress(compositionID: composition.id, layerID: graphPoint.key.layerID, path: graphPoint.key.path),
                              keyframeID: graphPoint.key.keyframeID)
        if flags.contains(.command) && !flags.contains(.shift) {
            cycleInterpolation(ref)
            return
        }
        var selection = shownSelection
        if flags.contains(.shift) {
            if selection.keyframes.contains(ref) { selection.keyframes.remove(ref) } else { selection.keyframes.insert(ref) }
        } else if !selection.keyframes.contains(ref) {
            selection.keyframes = [ref]
        }
        if selection != shownSelection { setSelection(selection) }
        gesture = .pending(start: point, hit: hit, modifiers: flags)
    }

    /// The keys whose graph points lie in `rect` (time-canvas coordinates).
    func graphKeys(in rect: CGRect) -> Set<KeyframeRef> {
        guard let composition = shownComposition, let content = graphContent() else { return [] }
        let points = GraphModel.points(content.items.filter(\.isGraphable), geometry: content.geometry).filter { rect.insetBy(dx: -2, dy: -2).contains($0.point) }
        return Set(points.map { KeyframeRef(address: PropertyAddress(compositionID: composition.id, layerID: $0.key.layerID, path: $0.key.path), keyframeID: $0.key.keyframeID) })
    }

    private func graphGeometry() -> GraphGeometry? { graphContent()?.geometry }

    // MARK: Handles

    func dragGraphHandle(_ handle: GraphHandle, base: Composition, item: GraphProperty, to point: CGPoint, flags: NSEvent.ModifierFlags) {
        guard let geometry = graphGeometry(), let layer = base.layer(item.layerID), let property = layer.property(at: item.path),
              let index = property.keyframes.firstIndex(where: { $0.id == handle.key.keyframeID }) else { return }
        let p = CGPoint(x: point.x - timeFrame.minX, y: point.y)
        let key = property.keyframes[index]
        let neighbour = handle.side == .incoming ? index - 1 : index + 1
        guard property.keyframes.indices.contains(neighbour) else { return }
        let span = abs((property.keyframes[neighbour].time - key.time).seconds)
        let keyTime = key.time.seconds
        let time = (metrics.time(atX: p.x) - layer.startTime).seconds
        let count = property.easeEntryCount
        let ownList = handle.side == .incoming ? key.easeIn : key.easeOut
        let previous = ownList.isEmpty ? TemporalEase() : ownList[min(handle.dimension ?? 0, ownList.count - 1)]
        var ease: TemporalEase
        if item.showsSpeed {
            ease = GraphModel.easeFromSpeedHandle(keyTime: keyTime, span: span, side: handle.side, time: time,
                                                  speed: geometry.value(atY: p.y, item.scaleKey))
        } else {
            let v0 = key.value.components.map { $0[min(handle.dimension ?? 0, $0.count - 1)] } ?? 0
            ease = GraphModel.easeFromValueHandle(keyTime: keyTime, keyValue: v0, span: span, side: handle.side, time: time,
                                                  value: geometry.value(atY: p.y, item.scaleKey), previousSpeed: previous.speed)
        }
        if flags.contains(.shift) { ease.speed = previous.speed }
        let joined = GraphModel.sidesAreJoined(key) != flags.contains(.option)
        var composition = base
        composition.updateLayer(item.layerID) { layer in
            layer.updateProperty(at: item.path) { property in
                var k = property.keyframes[index]
                if handle.side == .incoming {
                    k.easeIn = GraphModel.replacing(k.easeIn, dimension: handle.dimension, count: count, with: ease)
                    k.interpolationIn = .bezier
                    if joined && k.interpolationOut == .bezier { k.easeOut = GraphModel.withSpeed(k.easeOut, dimension: handle.dimension, count: count, speed: ease.speed) }
                } else {
                    k.easeOut = GraphModel.replacing(k.easeOut, dimension: handle.dimension, count: count, with: ease)
                    k.interpolationOut = .bezier
                    if joined && k.interpolationIn == .bezier { k.easeIn = GraphModel.withSpeed(k.easeIn, dimension: handle.dimension, count: count, speed: ease.speed) }
                }
                property.keyframes[index] = k
            }
        }
        overlay.readout = .init(text: "\(ValueFormat.fixed(ease.influence * 100, 1))%  \(ValueFormat.fixed(ease.speed, 2))\(GraphScaleKey(unit: item.spec.unit, speed: true).suffix)",
                                point: p)
        previewEdit(composition, touching: [item.layerID])
    }

    // MARK: Keys

    func dragGraphKeys(_ keys: [KeyframeLocator], base: Composition, start: CGPoint, point graphPoint: GraphPoint, item: GraphProperty, to point: CGPoint, shift: Bool) {
        guard let geometry = graphGeometry() else { return }
        var dx = point.x - start.x, dy = point.y - start.y
        if shift { if abs(dx) > abs(dy) { dy = 0 } else { dx = 0 } }
        let grab = rate.round(metrics.time(atX: graphPoint.point.x))
        // With snapping on (the toolbar's switch), the dragged key snaps in time to the playhead,
        // markers, layer edges and other keys, as in the layer bars; the snap line shows where.
        let delta = dx == 0 ? .zero : frameDelta(from: grab, toX: graphPoint.point.x + dx, shift: session.isSnappingEnabled, anchor: grab)
        var composition = base
        if item.showsSpeed {
            // Dragging a key up or down in the speed graph sets its speed on its Bézier sides.
            if dy != 0, let layer = base.layer(item.layerID), let property = layer.property(at: item.path),
               let index = property.keyframes.firstIndex(where: { $0.id == graphPoint.key.keyframeID }) {
                let speed = geometry.value(atY: graphPoint.point.y + dy, item.scaleKey)
                let count = property.easeEntryCount
                composition.updateLayer(item.layerID) { layer in
                    layer.updateProperty(at: item.path) { property in
                        var k = property.keyframes[index]
                        if k.interpolationIn == .bezier { k.easeIn = GraphModel.withSpeed(k.easeIn, dimension: graphPoint.dimension, count: count, speed: speed) }
                        if k.interpolationOut == .bezier { k.easeOut = GraphModel.withSpeed(k.easeOut, dimension: graphPoint.dimension, count: count, speed: speed) }
                        property.keyframes[index] = k
                    }
                }
            }
        } else if dy != 0 {
            // The value change on the dragged curve's dimension, for every selected key drawn on that scale.
            let change = geometry.value(atY: graphPoint.point.y + dy, item.scaleKey) - geometry.value(atY: graphPoint.point.y, item.scaleKey)
            let dimension = graphPoint.dimension ?? 0
            for (layerID, paths) in Composition.grouped(keys) {
                guard let layer = base.layer(layerID) else { continue }
                for (path, ids) in paths {
                    guard let spec = layer.spec(at: path), spec.unit == item.spec.unit, [.number, .vec2, .vec3].contains(spec.kind) else { continue }
                    composition.updateLayer(layerID) { layer in
                        layer.updateProperty(at: path) { property in
                            for i in property.keyframes.indices where ids.contains(property.keyframes[i].id) {
                                guard var c = property.keyframes[i].value.components, dimension < c.count else { continue }
                                c[dimension] = ValueFormat.clamp(c[dimension] + change, spec: spec)
                                if let value = PropertyValue.fromComponents(c, kind: property.keyframes[i].value.kind) { property.keyframes[i].value = value }
                            }
                        }
                    }
                }
            }
        }
        composition.moveKeyframes(keys, by: delta)
        showReadout(delta, at: CGPoint(x: point.x, y: point.y))
        previewEdit(composition, touching: Set(keys.map(\.layerID)).union([item.layerID]))
    }

    // MARK: Transform box

    func dragGraphBox(_ edge: TransformEdge, base: Composition, box: CGRect, keys: [KeyframeLocator], to point: CGPoint) {
        guard let content = graphContent() else { return }
        let p = CGPoint(x: point.x - timeFrame.minX, y: point.y)
        let inner = box.insetBy(dx: 6, dy: 6)
        var composition = base
        switch edge {
        case .left, .right:
            let pivotX = edge == .left ? inner.maxX : inner.minX
            let edgeX = edge == .left ? inner.minX : inner.maxX
            guard abs(edgeX - pivotX) > 0.5 else { return }
            let factor = Double((p.x - pivotX) / (edgeX - pivotX))
            composition.scaleKeyframes(keys, about: metrics.time(atX: pivotX), factor: abs(factor) < 1e-3 ? 1e-3 : factor)
            overlay.readout = .init(text: "\(ValueFormat.fixed(factor * 100, 1))%", point: p)
        case .top, .bottom:
            let pivotY = edge == .top ? inner.maxY : inner.minY
            let edgeY = edge == .top ? inner.minY : inner.maxY
            guard abs(edgeY - pivotY) > 0.5 else { return }
            let factor = (p.y - pivotY) / (edgeY - pivotY)
            let selected = Set(keys)
            for item in content.items where item.isGraphable && !item.showsSpeed {
                composition.updateLayer(item.layerID) { layer in
                    layer.updateProperty(at: item.path) { property in
                        for i in property.keyframes.indices {
                            let locator = KeyframeLocator(layerID: item.layerID, path: item.path, keyframeID: property.keyframes[i].id)
                            guard selected.contains(locator), var c = property.keyframes[i].value.components else { continue }
                            for d in item.dimensions.compactMap({ $0 }) where d < c.count {
                                let y = content.geometry.y(c[d], item.scaleKey)
                                c[d] = ValueFormat.clamp(content.geometry.value(atY: pivotY + (y - pivotY) * factor, item.scaleKey), spec: item.spec)
                            }
                            if let value = PropertyValue.fromComponents(c, kind: property.keyframes[i].value.kind) { property.keyframes[i].value = value }
                        }
                    }
                }
            }
            overlay.readout = .init(text: "\(ValueFormat.fixed(Double(factor) * 100, 1))%", point: p)
        }
        previewEdit(composition, touching: Set(keys.map(\.layerID)))
    }

    // MARK: Pan, zoom and fit

    /// Scroll pans the graph's values; ⌘-scroll zooms them about the pointer.
    func scrollGraphValues(by dy: CGFloat, zoom: Bool, aboutY y: CGFloat) {
        guard let content = graphContent() else { return }
        var ranges = content.geometry.ranges
        for (key, range) in ranges {
            if zoom {
                let anchor = content.geometry.value(atY: y, key)
                let factor = pow(1.01, Double(-dy))
                ranges[key] = (anchor + (range.lowerBound - anchor) * factor)...(anchor + (range.upperBound - anchor) * factor)
            } else {
                let shift = Double(dy) * content.geometry.valuePerPoint(key)
                ranges[key] = (range.lowerBound + shift)...(range.upperBound + shift)
            }
        }
        graphRanges = ranges
        requestFrames(outline: false)
    }

    /// Fits the selected keys (or every curve) to the view in time and value.
    func fitGraph(selectionOnly: Bool) {
        if !showsGraphEditor { showsGraphEditor = true }
        graphRanges = nil
        guard let content = graphContent() else { return }
        let items = content.items.filter(\.isGraphable)
        let selected = Set(shownSelection.keyframes.map { KeyframeLocator(layerID: $0.address.layerID, path: $0.address.path, keyframeID: $0.keyframeID) })
        var times: [MediaTime] = []
        for item in items {
            for key in item.property.keyframes
            where !selectionOnly || selected.contains(KeyframeLocator(layerID: item.layerID, path: item.path, keyframeID: key.id)) {
                times.append(item.startTime + key.time)
            }
        }
        if selectionOnly && !selected.isEmpty { graphRanges = GraphModel.fittedRanges(items, layout: metrics, keysOnly: selected) }
        guard let low = times.min(), let high = times.max() else { requestFrames(); return }
        zoomTime(toFit: TimeRange(start: low, end: max(high, low + rate.frameDuration)))
    }

    /// Shows `range` across the time area with a little room either side.
    func zoomTime(toFit range: TimeRange) {
        let usable = max(timeWidth - TimelineLayout.leadingInset * 2 - 48, 40)
        pointsPerSecond = min(max(Double(usable) / max(range.duration.seconds, 1e-6), minPointsPerSecond), TimelineLayout.maxPointsPerSecond(for: rate))
        metrics.pointsPerSecond = pointsPerSecond
        startTime = max(range.start - metrics.duration(ofWidth: 24), .zero)
        layoutViewChanged()
    }
}
