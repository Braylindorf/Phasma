// OWNER: Timeline workstream. Mouse and trackpad gestures. Every drag that edits is
// `beginInteractiveEdit` → the drag's *total* change applied to the base composition on every mouse move
// → `previewInteractiveEdit` → `commitInteractiveEdit` (one undo step) — or Escape, which cancels and
// restores. A press waits for the pointer to travel `dragThreshold` before it becomes a drag, so a click
// stays a click. ⇧ while dragging in time snaps to the playhead, in and out points, keys and markers.
import AppKit
import PhasmaCore
import PhasmaEngine

enum PickWhipKind: Hashable { case parent, matte, expression }

/// A value scrub in progress.
struct ValueScrub {
    var row: TimelineRow
    var spec: PropertySpec
    var dimension: Int
    var base: Composition
    var startX: CGFloat
    /// Each layer the scrub changes, with its keyframed value at the playhead when the drag began.
    var targets: [(layerID: UUID, value: PropertyValue)]
    var linked: Bool
}

enum TimelineGesture {
    /// Pressed, not yet dragged far enough to be a drag.
    case pending(start: CGPoint, hit: TimelineHit, modifiers: NSEvent.ModifierFlags)
    case scrubPlayhead
    case workArea(WorkAreaPart, base: Composition, grab: MediaTime)
    case compMarker(UUID, base: Composition, grab: MediaTime)
    case layerMarker(layerID: UUID, markerID: UUID, base: Composition, grab: MediaTime)
    case moveLayers(Set<UUID>, base: Composition, grab: MediaTime)
    case trim(Set<UUID>, BarPart, base: Composition, grab: MediaTime, anchor: UUID)
    case slip(UUID, base: Composition, grab: MediaTime)
    case moveKeys([KeyframeLocator], base: Composition, grab: MediaTime, anchor: MediaTime)
    case scaleKeys([KeyframeLocator], base: Composition, pivot: MediaTime, anchor: MediaTime)
    case marquee(start: CGPoint, additive: Bool, base: Set<KeyframeRef>)
    case scrubValue(ValueScrub)
    case reorder(Set<UUID>)
    case reorderEffect(layerID: UUID, effectID: UUID)
    case paintSwitch(TimelineSwitch, on: Bool, touched: Set<UUID>, base: Composition)
    case pickWhip(PickWhipKind, row: Int, from: CGPoint)
    case divider(startX: CGFloat, startWidth: CGFloat)
    case columnEdge(ColumnEdge, startX: CGFloat, startWidth: CGFloat)
    case zoomBar(ZoomPart, startX: CGFloat, start: MediaTime, pointsPerSecond: Double)
    case graphHandle(GraphHandle, base: Composition, item: GraphProperty)
    case graphKeys([KeyframeLocator], base: Composition, start: CGPoint, point: GraphPoint, item: GraphProperty)
    case graphBox(TimelinePanelView.TransformEdge, base: Composition, box: CGRect, keys: [KeyframeLocator])
    case graphMarquee(start: CGPoint, additive: Bool, base: Set<KeyframeRef>)
    /// Dragging a sequence selector's window (Offset) or one of its ends (Duration).
    case sequenceWindow(TextSelectorRef, SequenceWindowPart, base: Composition, grab: MediaTime, timing: TextSequenceTiming)
}

extension TimelinePanelView {
    // MARK: Press

    func inputMouseDown(at point: CGPoint, event: NSEvent) {
        if fieldEditor.isActive { fieldEditor.commit() }
        window?.makeFirstResponder(inputView)
        lastPointer = point
        let hit = self.hit(point)
        let flags = event.modifierFlags
        if let row = hit.row, !showsGraphEditor || region(point).isOutline { focusedRow = row }
        if event.clickCount >= 2, handleDoubleClick(hit, at: point) { return }
        switch hit {
        case .divider:
            gesture = .divider(startX: point.x, startWidth: effectiveOutlineWidth)
        case .columnEdge(let edge):
            let width: CGFloat = switch edge {
            case .name: columns.nameWidth
            case .mode: columns.modeWidth
            case .parent: columns.parentWidth
            }
            gesture = .columnEdge(edge, startX: point.x, startWidth: width)
        case .layerSwitch(let index, let kind):
            beginSwitchPaint(kind, row: index)
        case .twirl(let index):
            toggleTwirl(row: index, recursive: flags.contains(.command))
        case .label(let index):
            showLabelMenu(row: index, at: point)
        case .blendMode(let index):
            showBlendModeMenu(row: index, at: point)
        case .preserveTransparency(let index):
            togglePreserveTransparency(row: index)
        case .matteMenu(let index):
            showMatteMenu(row: index, at: point)
        case .parentMenu(let index):
            showParentMenu(row: index, at: point)
        case .matteWhip(let index):
            gesture = .pickWhip(.matte, row: index, from: point)
        case .parentWhip(let index):
            gesture = .pickWhip(.parent, row: index, from: point)
        case .expressionWhip(let index):
            gesture = .pickWhip(.expression, row: index, from: point)
        case .timing(let index, let column):
            beginTimingEdit(row: index, column: column)
        case .groupControl(let index):
            toggleGroupEnabled(row: index)
        case .maskMode(let index):
            showMaskModeMenu(row: index, at: point)
        case .maskInvert(let index):
            toggleMaskInverted(row: index)
        case .stopwatch(let index):
            if flags.contains(.option) { addExpression(row: index) } else { toggleStopwatch(row: index) }
        case .navigator(let index, let step):
            navigate(row: index, step: step)
        case .value(let index, let field):
            pressValue(row: index, field: field, at: point, flags: flags)
        case .expressionSwitch(let index):
            toggleExpressionEnabled(row: index)
        case .layerName(let index), .outlineRow(let index):
            selectRow(index, flags: flags)
            if rows[index].kind == .layer || effectID(of: rows[index]) != nil { gesture = .pending(start: point, hit: hit, modifiers: flags) }
        case .outlineEmpty:
            setSelection(Selection())
        case .ruler where flags.contains(.command):
            // ⌘-click the ruler: timecode ⇄ frames.
            showsFrames.toggle()
        case .ruler:
            beginPlayheadScrub(at: point)
        case .workArea(let part):
            beginWorkAreaDrag(part, at: point)
        case .compMarker:
            gesture = .pending(start: point, hit: hit, modifiers: flags)
        case .zoomBar(let part):
            pressZoomBar(part, at: point)
        case .key(let index, let ref):
            pressKey(ref, row: index, at: point, flags: flags, hit: hit)
        case .summaryKey(let index, let time):
            pressSummaryKey(row: index, time: time, at: point, flags: flags, hit: hit)
        case .bar(let index, _):
            let row = rows[index]
            if !shownSelection.layerIDs.contains(row.layerID) || flags.contains(.command) || flags.contains(.shift) { selectRow(index, flags: flags) }
            gesture = .pending(start: point, hit: hit, modifiers: flags)
        case .layerMarker:
            gesture = .pending(start: point, hit: hit, modifiers: flags)
        case .expressionText(let index):
            beginExpressionEdit(row: index)
        case .timeRow, .timeEmpty:
            gesture = .pending(start: point, hit: hit, modifiers: flags)
        case .sequenceWindow(let index, _):
            selectRow(index, flags: flags)
            gesture = .pending(start: point, hit: hit, modifiers: flags)
        case .graphHandle, .graphBox:
            gesture = .pending(start: point, hit: hit, modifiers: flags)
        case .graphPoint(let graphPoint):
            pressGraphPoint(graphPoint, at: point, flags: flags, hit: hit)
        case .graphEmpty:
            gesture = .pending(start: point, hit: hit, modifiers: flags)
        case .columnHeader, .nothing:
            break
        }
    }

    private func handleDoubleClick(_ hit: TimelineHit, at point: CGPoint) -> Bool {
        switch hit {
        case .layerName(let index):
            beginRename(row: index)
            return true
        case .compMarker(let id):
            beginMarkerRename(id)
            return true
        case .workArea:
            // Double-clicking the work area makes it the whole composition.
            guard let composition = shownComposition else { return false }
            session.editComposition("Work Area") { $0.workArea = TimeRange(start: .zero, duration: composition.duration) }
            return true
        case .bar(let index, _):
            // A nested composition opens, as After Effects does.
            if let layer = layer(of: rows[index]), case .precomp(let id) = layer.source {
                session.activateComposition(id)
                return true
            }
            return false
        default:
            return false
        }
    }

    // MARK: Drag

    func inputMouseDragged(to point: CGPoint, event: NSEvent) {
        lastPointer = point
        guard let current = gesture else { return }
        let shift = event.modifierFlags.contains(.shift)
        let option = event.modifierFlags.contains(.option)
        switch current {
        case .pending(let start, let hit, let modifiers):
            guard hypot(point.x - start.x, point.y - start.y) >= Theme.Timeline.dragThreshold else { return }
            beginDrag(from: start, hit: hit, modifiers: modifiers)
            if gesture != nil, case .pending = gesture! { gesture = nil; return }
            inputMouseDragged(to: point, event: event)
        case .scrubPlayhead:
            let time = snappedTime(metrics.time(atX: point.x - timeFrame.minX), shift: shift, excluding: [])
            session.preview.seek(to: time, intent: .interactive)
        case .workArea(let part, let base, let grab):
            dragWorkArea(part, base: base, grab: grab, to: point, shift: shift)
        case .compMarker(let id, let base, let grab):
            var composition = base
            let delta = frameDelta(from: grab, toX: point.x - timeFrame.minX, shift: shift, anchor: base.markers.first { $0.id == id }?.time)
            if let i = composition.markers.firstIndex(where: { $0.id == id }) {
                composition.markers[i].time = min(max(composition.markers[i].time + delta, .zero), composition.duration - rate.frameDuration)
            }
            showReadout(delta, at: point)
            previewEdit(composition, touching: [])
        case .layerMarker(let layerID, let markerID, let base, let grab):
            var composition = base
            let delta = frameDelta(from: grab, toX: point.x - timeFrame.minX, shift: shift, anchor: nil)
            composition.updateLayer(layerID) { layer in
                if let i = layer.markers.firstIndex(where: { $0.id == markerID }) { layer.markers[i].time += delta }
            }
            showReadout(delta, at: point)
            previewEdit(composition, touching: [layerID])
        case .moveLayers(let ids, let base, let grab):
            dragLayers(ids, base: base, grab: grab, to: point, shift: shift)
        case .trim(let ids, let part, let base, let grab, let anchor):
            dragTrim(ids, part: part, base: base, grab: grab, anchor: anchor, to: point, shift: shift)
        case .slip(let id, let base, let grab):
            dragSlip(id, base: base, grab: grab, to: point)
        case .moveKeys(let keys, let base, let grab, let anchor):
            var composition = base
            let delta = frameDelta(from: grab, toX: point.x - timeFrame.minX, shift: shift, anchor: anchor,
                                   excluding: Set(keys.map(\.layerID)), excludingKeys: Set(keys.map(\.keyframeID)))
            composition.moveKeyframes(keys, by: delta)
            showReadout(delta, at: point)
            previewEdit(composition, touching: Set(keys.map(\.layerID)))
        case .scaleKeys(let keys, let base, let pivot, let anchor):
            var composition = base
            let delta = frameDelta(from: anchor, toX: point.x - timeFrame.minX, shift: shift, anchor: anchor)
            let span = (anchor - pivot).seconds
            if span != 0 {
                let factor = (anchor + delta - pivot).seconds / span
                composition.scaleKeyframes(keys, about: pivot, factor: factor == 0 ? 1e-3 : factor)
                overlay.readout = .init(text: "\(ValueFormat.fixed(factor * 100, 1))%", point: CGPoint(x: point.x - timeFrame.minX, y: point.y))
            }
            previewEdit(composition, touching: Set(keys.map(\.layerID)))
        case .marquee(let start, let additive, let base):
            let a = CGPoint(x: start.x - timeFrame.minX, y: start.y), b = CGPoint(x: point.x - timeFrame.minX, y: point.y)
            let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            overlay.marquee = rect
            let inside = keys(in: rect)
            liveKeySelection = additive ? base.symmetricDifference(inside) : inside
        case .scrubValue(let scrub):
            dragValue(scrub, to: point, flags: event.modifierFlags)
        case .reorder:
            overlay.insertionY = insertionY(at: point.y)
        case .reorderEffect(let layerID, _):
            overlay.insertionY = effectInsertion(layerID: layerID, atY: point.y)?.y
        case .paintSwitch(let kind, let on, var touched, let base):
            guard let index = metrics.row(atY: point.y), rows[index].kind == .layer else { return }
            touched.insert(rows[index].layerID)
            gesture = .paintSwitch(kind, on: on, touched: touched, base: base)
            var composition = base
            for id in touched { composition.updateLayer(id) { kind.set(on, on: &$0) } }
            previewEdit(composition, touching: touched)
        case .pickWhip(let kind, let row, let from):
            updatePickWhip(kind, row: row, from: from, to: point)
        case .divider(let startX, let startWidth):
            outlineWidth = min(max(startWidth + point.x - startX, Theme.Timeline.outlineMinWidth), max(bounds.width - 160, Theme.Timeline.outlineMinWidth))
            needsLayout = true
            toolbar.needsLayout = true
        case .columnEdge(let edge, let startX, let startWidth):
            let width = startWidth + point.x - startX
            switch edge {
            case .name: columns.nameWidth = min(max(width, OutlineColumns.nameMinWidth), OutlineColumns.nameMaxWidth)
            // The edge closes both menus (mode and track matte), so it moves twice as fast as each.
            case .mode: columns.modeWidth = min(max(startWidth + (point.x - startX) / 2, 64), 200)
            case .parent: columns.parentWidth = min(max(width, 72), 240)
            }
        case .zoomBar(let part, let startX, let start, let pps):
            dragZoomBar(part, startX: startX, start: start, pointsPerSecond: pps, to: point)
        case .graphHandle(let handle, let base, let item):
            dragGraphHandle(handle, base: base, item: item, to: point, flags: event.modifierFlags)
        case .graphKeys(let keys, let base, let start, let graphPoint, let item):
            dragGraphKeys(keys, base: base, start: start, point: graphPoint, item: item, to: point, shift: shift)
        case .graphBox(let edge, let base, let box, let keys):
            dragGraphBox(edge, base: base, box: box, keys: keys, to: point)
        case .sequenceWindow(let ref, let part, let base, let grab, let timing):
            dragSequenceWindow(ref, part, base: base, grab: grab, timing: timing, to: point)
        case .graphMarquee(let start, let additive, let base):
            let a = CGPoint(x: start.x - timeFrame.minX, y: start.y), b = CGPoint(x: point.x - timeFrame.minX, y: point.y)
            let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
            overlay.marquee = rect
            let inside = graphKeys(in: rect)
            liveKeySelection = additive ? base.symmetricDifference(inside) : inside
        }
        _ = option
    }

    /// Turns a press into the drag it starts.
    private func beginDrag(from start: CGPoint, hit: TimelineHit, modifiers: NSEvent.ModifierFlags) {
        let time = rate.round(metrics.time(atX: start.x - timeFrame.minX))
        gestureSnapTargets = nil
        switch hit {
        case .outlineRow(let index) where effectID(of: rows[index]) != nil:
            let row = rows[index]
            guard let effect = effectID(of: row), !(layer(of: row)?.switches.isLocked ?? true) else { gesture = nil; return }
            gesture = .reorderEffect(layerID: row.layerID, effectID: effect)
        case .layerName(let index), .outlineRow(let index):
            let row = rows[index]
            guard row.kind == .layer, !(layer(of: row)?.switches.isLocked ?? false) else { gesture = nil; return }
            let ids = shownSelection.layerIDs.contains(row.layerID) ? shownSelection.layerIDs : [row.layerID]
            gesture = .reorder(ids)
        case .sequenceWindow(let index, let part):
            gesture = beginSequenceWindowDrag(row: index, part: part, at: start)
        case .compMarker(let id):
            guard let base = session.beginInteractiveEdit() else { gesture = nil; return }
            gesture = .compMarker(id, base: base, grab: time)
        case .layerMarker(let index, let markerID):
            guard let base = session.beginInteractiveEdit() else { gesture = nil; return }
            gesture = .layerMarker(layerID: rows[index].layerID, markerID: markerID, base: base, grab: time)
        case .bar(let index, let part):
            let row = rows[index]
            let ids = editableLayers(shownSelection.layerIDs.contains(row.layerID) ? shownSelection.layerIDs : [row.layerID])
            guard !ids.isEmpty, let base = session.beginInteractiveEdit() else { gesture = nil; refuseLocked(row); return }
            switch part {
            case .body: gesture = .moveLayers(ids, base: base, grab: time)
            case .start, .end: gesture = .trim(ids, part, base: base, grab: time, anchor: row.layerID)
            case .slip: gesture = .slip(row.layerID, base: base, grab: time)
            }
        case .key, .summaryKey:
            let selected = shownSelection.keyframes.filter { editableLayers([$0.address.layerID]).isEmpty == false }
            let keys = selected.map { KeyframeLocator(layerID: $0.address.layerID, path: $0.address.path, keyframeID: $0.keyframeID) }
            guard !keys.isEmpty, let composition = shownComposition, let base = session.beginInteractiveEdit() else { gesture = nil; return }
            let grabbed = keyTime(under: hit, in: composition) ?? time
            if modifiers.contains(.option) {
                // ⌥-drag the first or last selected key scales the selection about the other end.
                let times = keys.compactMap { key in composition.layer(key.layerID).flatMap { layer in
                    layer.property(at: key.path)?.keyframe(id: key.keyframeID).map { layer.startTime + $0.time } } }
                guard let low = times.min(), let high = times.max(), low < high else { gesture = .moveKeys(keys, base: base, grab: time, anchor: grabbed); return }
                let pivot = abs((grabbed - low).seconds) < abs((high - grabbed).seconds) ? high : low
                gesture = .scaleKeys(keys, base: base, pivot: pivot, anchor: grabbed)
            } else {
                gesture = .moveKeys(keys, base: base, grab: time, anchor: grabbed)
            }
        case .timeRow, .timeEmpty:
            let additive = modifiers.contains(.shift) || modifiers.contains(.command)
            gesture = .marquee(start: start, additive: additive, base: additive ? shownSelection.keyframes : [])
        case .graphEmpty:
            let additive = modifiers.contains(.shift) || modifiers.contains(.command)
            graphRanges = graphContent()?.geometry.ranges
            gesture = .graphMarquee(start: start, additive: additive, base: additive ? shownSelection.keyframes : [])
        case .graphHandle(let handle):
            // Resolved by the handle's layer, property path and key, never by a list index: the hit
            // indexes only the graphable items, and a static row before it would shift any index.
            guard let content = graphContent(), let item = content.item(handle.key), let base = session.beginInteractiveEdit() else { gesture = nil; return }
            graphRanges = content.geometry.ranges
            gesture = .graphHandle(handle, base: base, item: item)
        case .graphPoint(let graphPoint):
            guard let content = graphContent(), let item = content.item(graphPoint.key), let base = session.beginInteractiveEdit() else { gesture = nil; return }
            graphRanges = content.geometry.ranges
            let keys = shownSelection.keyframes.map { KeyframeLocator(layerID: $0.address.layerID, path: $0.address.path, keyframeID: $0.keyframeID) }
            gesture = .graphKeys(keys.isEmpty ? [graphPoint.key] : keys, base: base, start: start, point: graphPoint, item: item)
        case .graphBox(let edge):
            guard let content = graphContent(), let base = session.beginInteractiveEdit() else { gesture = nil; return }
            let keys = shownSelection.keyframes.map { KeyframeLocator(layerID: $0.address.layerID, path: $0.address.path, keyframeID: $0.keyframeID) }
            guard let box = graphTransformBox(content: content, selection: Set(keys)) else { gesture = nil; session.cancelInteractiveEdit(); return }
            graphRanges = content.geometry.ranges
            gesture = .graphBox(edge, base: base, box: box, keys: keys)
        default:
            gesture = nil
        }
    }

    // MARK: Release

    func inputMouseUp(at point: CGPoint, event: NSEvent) {
        guard let current = gesture else { return }
        gesture = nil
        defer {
            overlay = TimelineOverlay(hoverRow: overlay.hoverRow)
            gestureSnapTargets = nil
        }
        switch current {
        case .pending(_, let hit, let modifiers):
            click(hit, modifiers: modifiers)
        case .scrubPlayhead:
            session.preview.seek(to: session.preview.currentTime, intent: .preview)
        case .workArea:
            session.commitInteractiveEdit("Work Area")
        case .compMarker, .layerMarker:
            session.commitInteractiveEdit("Move Marker")
        case .moveLayers(let ids, _, _):
            session.commitInteractiveEdit(ids.count == 1 ? "Move Layer" : "Move Layers")
        case .trim(_, let part, _, _, _):
            session.commitInteractiveEdit(part == .start ? "Trim In Point" : "Trim Out Point")
        case .slip:
            session.commitInteractiveEdit("Slip Layer")
        case .moveKeys(let keys, _, _, _):
            session.commitInteractiveEdit(keys.count == 1 ? "Move Keyframe" : "Move Keyframes")
        case .scaleKeys:
            session.commitInteractiveEdit("Scale Keyframes")
        case .marquee(_, let additive, _):
            if let live = liveKeySelection {
                var selection = shownSelection
                selection.keyframes = live
                selectKeyProperties(&selection, additive: additive)
                liveKeySelection = nil
                setSelection(selection)
            }
        case .graphMarquee:
            // The graph's curves stay as they are: its keys' properties are already the ones shown.
            if let live = liveKeySelection {
                var selection = shownSelection
                selection.keyframes = live
                liveKeySelection = nil
                setSelection(selection)
            }
        case .scrubValue(let scrub):
            if let click = pendingValueClick {
                // A click without a drag types a value.
                pendingValueClick = nil
                session.cancelInteractiveEdit()
                beginValueEdit(row: click.row, dimension: click.dimension)
            } else {
                session.commitInteractiveEdit("Change \(scrub.spec.name)")
            }
        case .reorder(let ids):
            finishReorder(ids, at: point.y)
        case .reorderEffect(let layerID, let effectID):
            if let target = effectInsertion(layerID: layerID, atY: point.y) {
                let index = target.index
                let from = shownComposition?.layer(layerID)?.effects.firstIndex { $0.id == effectID } ?? 0
                // Removing the effect first shifts the places after it up by one.
                session.editComposition("Reorder Effects") { $0.moveEffect(effectID, to: index > from ? index - 1 : index, in: layerID) }
            }
        case .paintSwitch(let kind, let on, _, _):
            session.commitInteractiveEdit("\(on ? "Turn On" : "Turn Off") \(kind.name)")
        case .pickWhip(let kind, let row, _):
            finishPickWhip(kind, row: row, at: point)
        case .divider, .columnEdge, .zoomBar:
            break
        case .graphHandle:
            session.commitInteractiveEdit("Change Ease")
        case .graphKeys(let keys, _, _, _, _):
            session.commitInteractiveEdit(keys.count == 1 ? "Move Keyframe" : "Move Keyframes")
        case .graphBox:
            session.commitInteractiveEdit("Scale Keyframes")
        case .sequenceWindow(_, let part, _, _, _):
            session.commitInteractiveEdit(part == .body ? "Change Offset" : "Change Duration")
        }
    }

    /// Escape: a drag in progress is undone, a marquee dropped.
    func cancelGesture() {
        guard let current = gesture else { return }
        gesture = nil
        switch current {
        case .scrubPlayhead: session.preview.seek(to: session.preview.currentTime, intent: .preview)
        case .scrubValue:
            pendingValueClick = nil
            session.cancelInteractiveEdit()
        case .marquee, .graphMarquee: liveKeySelection = nil
        case .pending, .reorder, .reorderEffect, .pickWhip, .divider, .columnEdge, .zoomBar: break
        default: session.cancelInteractiveEdit()
        }
        overlay = TimelineOverlay(hoverRow: overlay.hoverRow)
        gestureSnapTargets = nil
    }

    /// A press that never became a drag.
    private func click(_ hit: TimelineHit, modifiers: NSEvent.ModifierFlags) {
        switch hit {
        case .key(_, let ref):
            // Clicking an already selected key without modifiers selects just it.
            if !modifiers.contains(.shift) && !modifiers.contains(.command) && shownSelection.keyframes.count > 1 {
                var selection = shownSelection
                selection.keyframes = [ref]
                setSelection(selection)
            }
        case .timeRow(let index):
            if !modifiers.contains(.shift) && !modifiers.contains(.command) {
                var selection = shownSelection
                selection.keyframes = []
                if rows[index].kind == .layer {
                    selection.layerIDs = [rows[index].layerID]
                    selection.properties = []
                }
                setSelection(selection)
            }
        case .timeEmpty, .graphEmpty:
            if !modifiers.contains(.shift) && !modifiers.contains(.command) {
                var selection = shownSelection
                selection.keyframes = []
                setSelection(selection)
            }
        case .bar(let index, _):
            if !modifiers.contains(.shift) && !modifiers.contains(.command) && shownSelection.layerIDs.count > 1 {
                selectRow(index, flags: [])
            }
        case .compMarker(let id):
            if let marker = shownComposition?.markers.first(where: { $0.id == id }) { session.preview.seek(to: marker.time) }
        default:
            break
        }
    }

    // MARK: Hover, scroll, pinch

    func inputMouseMoved(to point: CGPoint) {
        lastPointer = point
        let row = metrics.row(atY: point.y)
        if overlay.hoverRow != row {
            overlay.hoverRow = row
            // A row that can't be used says why (a newer version's selector, Clip to Line on a path).
            let rowHelp = row.flatMap { self.help(forRow: $0) }
            if inputView.toolTip != rowHelp { inputView.toolTip = rowHelp }
        }
    }

    func inputScroll(_ event: NSEvent, at point: CGPoint) {
        let flags = event.modifierFlags
        let dx = event.scrollingDeltaX * (event.hasPreciseScrollingDeltas ? 1 : 8)
        let dy = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 8)
        let timeX = point.x - timeFrame.minX
        if flags.contains(.option) {
            // ⌥-scroll zooms time about the pointer.
            zoom(to: pointsPerSecond * pow(1.01, Double(dy)), aboutX: max(timeX, 0))
            return
        }
        if showsGraphEditor, case .time = region(point), flags.contains(.command) || abs(dy) > abs(dx) && !flags.contains(.shift) {
            scrollGraphValues(by: dy, zoom: flags.contains(.command), aboutY: point.y)
            return
        }
        if abs(dx) > abs(dy) || flags.contains(.shift) {
            let amount = abs(dx) > abs(dy) ? dx : dy
            scrollTime(toStart: startTime - metrics.duration(ofWidth: amount))
        } else {
            scroll(toY: scrollY - dy)
        }
    }

    func inputMagnify(_ event: NSEvent, at point: CGPoint) {
        zoom(to: pointsPerSecond * (1 + Double(event.magnification)), aboutX: max(point.x - timeFrame.minX, 0))
    }

    // MARK: Time helpers

    /// Snap targets for the current drag (computed once per drag).
    func snapTargets(excluding ids: Set<UUID>) -> [MediaTime] {
        if let gestureSnapTargets { return gestureSnapTargets }
        var targets = shownComposition?.snapTargets(excluding: ids) ?? []
        targets.append(rate.floor(currentTime))
        targets.sort()
        gestureSnapTargets = targets
        return targets
    }

    /// `time` snapped (with ⇧) to the nearest target within `snapDistance` points; shows the snap line.
    func snappedTime(_ time: MediaTime, shift: Bool, excluding ids: Set<UUID>) -> MediaTime {
        let frame = rate.round(time)
        guard shift, let target = nearestTarget(frame, excluding: ids) else {
            overlay.snapX = nil
            return frame
        }
        overlay.snapX = metrics.x(for: target)
        return target
    }

    private func nearestTarget(_ time: MediaTime, excluding ids: Set<UUID>, ignoring: Set<MediaTime> = []) -> MediaTime? {
        let reach = metrics.duration(ofWidth: Theme.Timeline.snapDistance)
        var best: MediaTime?
        for target in snapTargets(excluding: ids) where !ignoring.contains(target) && abs((target - time).ticks) <= reach.ticks {
            if best == nil || abs((target - time).ticks) < abs((best! - time).ticks) { best = target }
        }
        return best
    }

    /// The frame-aligned change from `grab` to the time under `x`; with ⇧ the `anchor` (the time being
    /// dragged) snaps to the nearest target.
    func frameDelta(from grab: MediaTime, toX x: CGFloat, shift: Bool, anchor: MediaTime?, excluding ids: Set<UUID> = [],
                    excludingKeys: Set<UUID> = []) -> MediaTime {
        var delta = rate.round(metrics.time(atX: x)) - grab
        overlay.snapX = nil
        if shift, let anchor, let target = nearestTarget(anchor + delta, excluding: ids, ignoring: [anchor]) {
            delta = target - anchor
            overlay.snapX = metrics.x(for: target)
        }
        return delta
    }

    func showReadout(_ delta: MediaTime, at point: CGPoint) {
        let frames = Int((delta.seconds * rate.fps).rounded())
        let text = showsFrames ? "\(frames >= 0 ? "+" : "")\(frames)" : "\(delta < .zero ? "−" : "+")\(Timecode.string(for: MediaTime(ticks: abs(delta.ticks)), rate: rate))"
        overlay.readout = .init(text: text, point: CGPoint(x: point.x - timeFrame.minX, y: point.y))
    }

    private func keyTime(under hit: TimelineHit, in composition: Composition) -> MediaTime? {
        switch hit {
        case .key(_, let ref):
            guard let layer = composition.layer(ref.address.layerID), let key = layer.property(at: ref.address.path)?.keyframe(id: ref.keyframeID) else { return nil }
            return layer.startTime + key.time
        case .summaryKey(_, let time): return time
        default: return nil
        }
    }

    // MARK: Playhead and work area

    func beginPlayheadScrub(at point: CGPoint) {
        gesture = .scrubPlayhead
        gestureSnapTargets = nil
        session.preview.seek(to: rate.floor(metrics.time(atX: point.x - timeFrame.minX)), intent: .interactive)
    }

    private func beginWorkAreaDrag(_ part: WorkAreaPart, at point: CGPoint) {
        guard let base = session.beginInteractiveEdit() else { return }
        gesture = .workArea(part, base: base, grab: rate.round(metrics.time(atX: point.x - timeFrame.minX)))
    }

    private func dragWorkArea(_ part: WorkAreaPart, base: Composition, grab: MediaTime, to point: CGPoint, shift: Bool) {
        var composition = base
        let frame = rate.frameDuration
        let area = base.workArea
        let time = snappedTime(metrics.time(atX: point.x - timeFrame.minX), shift: shift, excluding: [])
        switch part {
        case .start:
            let start = min(max(time, .zero), area.end - frame)
            composition.workArea = TimeRange(start: start, end: area.end)
        case .end:
            let end = max(min(time, base.duration), area.start + frame)
            composition.workArea = TimeRange(start: area.start, end: end)
        case .body:
            var delta = rate.round(metrics.time(atX: point.x - timeFrame.minX)) - grab
            delta = min(max(delta, -area.start), base.duration - area.end)
            composition.workArea = TimeRange(start: area.start + delta, duration: area.duration)
        }
        previewEdit(composition, touching: [])
    }

    // MARK: Layers in time

    /// Layers that may be edited (locked ones are skipped).
    func editableLayers(_ ids: Set<UUID>) -> Set<UUID> {
        guard let composition = shownComposition else { return [] }
        return ids.filter { id in composition.layer(id).map { !$0.switches.isLocked } ?? false }
    }

    func refuseLocked(_ row: TimelineRow) {
        if let layer = layer(of: row), layer.switches.isLocked { session.statusMessage = "“\(layer.name)” is locked. Unlock it to change it." }
    }

    private func dragLayers(_ ids: Set<UUID>, base: Composition, grab: MediaTime, to point: CGPoint, shift: Bool) {
        var delta = rate.round(metrics.time(atX: point.x - timeFrame.minX)) - grab
        overlay.snapX = nil
        if shift {
            // Snap whichever edge of the moving layers is nearest a target.
            var best: (MediaTime, MediaTime)?
            for layer in base.layers where ids.contains(layer.id) {
                for edge in [layer.inPoint, layer.outPoint] {
                    guard let target = nearestTarget(edge + delta, excluding: ids) else { continue }
                    let shift = target - (edge + delta)
                    if best == nil || abs(shift.ticks) < abs(best!.0.ticks) { best = (shift, target) }
                }
            }
            if let best { delta += best.0; overlay.snapX = metrics.x(for: best.1) }
        }
        var composition = base
        for id in ids { composition.shiftLayer(id, by: delta) }
        showReadout(delta, at: point)
        previewEdit(composition, touching: ids)
    }

    private func dragTrim(_ ids: Set<UUID>, part: BarPart, base: Composition, grab: MediaTime, anchor: UUID, to point: CGPoint, shift: Bool) {
        guard let anchorLayer = base.layer(anchor) else { return }
        let edge = part == .start ? anchorLayer.inPoint : anchorLayer.outPoint
        let delta = frameDelta(from: grab, toX: point.x - timeFrame.minX, shift: shift, anchor: edge, excluding: ids)
        var composition = base
        for layer in base.layers where ids.contains(layer.id) {
            var inPoint: MediaTime?, outPoint: MediaTime?
            if part == .start { inPoint = layer.inPoint + delta } else { outPoint = layer.outPoint + delta }
            // A footage layer can't be trimmed past its source (After Effects stops at the source's ends).
            if let extent = sourceExtent(of: layer) {
                if let p = inPoint { inPoint = max(p, extent.start) }
                if let p = outPoint { outPoint = min(p, extent.end) }
            }
            composition.trimLayer(layer.id, inPoint: inPoint, outPoint: outPoint)
        }
        showReadout(delta, at: point)
        previewEdit(composition, touching: ids)
    }

    private func dragSlip(_ id: UUID, base: Composition, grab: MediaTime, to point: CGPoint) {
        guard let layer = base.layer(id), let extent = sourceExtent(of: layer) else { return }
        var delta = rate.round(metrics.time(atX: point.x - timeFrame.minX)) - grab
        // The source must still cover the bar: start ≤ in point and end ≥ out point.
        delta = min(max(delta, layer.outPoint - extent.end), layer.inPoint - extent.start)
        var composition = base
        composition.updateLayer(id) { $0.startTime += delta }
        showReadout(delta, at: point)
        previewEdit(composition, touching: [id])
    }

    // MARK: Keys

    private func pressKey(_ ref: KeyframeRef, row: Int, at point: CGPoint, flags: NSEvent.ModifierFlags, hit: TimelineHit) {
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
        selectKeyProperties(&selection, additive: flags.contains(.shift))
        if selection != shownSelection { setSelection(selection) }
        gesture = .pending(start: point, hit: hit, modifiers: flags)
    }

    /// A summary key stands for every key of its row at that time.
    private func pressSummaryKey(row index: Int, time: MediaTime, at point: CGPoint, flags: NSEvent.ModifierFlags, hit: TimelineHit) {
        guard let composition = shownComposition, let layer = layer(of: rows[index]) else { return }
        let row = rows[index]
        let paths = row.kind == .group ? row.descendants : layer.animatedProperties().map(\.path)
        var refs = Set<KeyframeRef>()
        for path in paths {
            guard let property = layer.property(at: path), let key = property.keyframe(at: time - layer.startTime) else { continue }
            refs.insert(KeyframeRef(address: PropertyAddress(compositionID: composition.id, layerID: layer.id, path: path), keyframeID: key.id))
        }
        var selection = shownSelection
        if flags.contains(.shift) { selection.keyframes.formSymmetricDifference(refs) }
        else if !refs.isSubset(of: selection.keyframes) { selection.keyframes = refs }
        selectKeyProperties(&selection, additive: flags.contains(.shift))
        if selection != shownSelection { setSelection(selection) }
        gesture = .pending(start: point, hit: hit, modifiers: flags)
    }

    /// Selecting keys in the layer bars selects their property rows too, as in After Effects, so the
    /// graph editor opens on the curves of the keys picked (and keeps them after the keys are deselected).
    /// `additive` (⇧, ⌘) adds the rows to those already selected; otherwise they replace them.
    func selectKeyProperties(_ selection: inout Selection, additive: Bool) {
        let addresses = Set(selection.keyframes.map(\.address))
        guard !addresses.isEmpty else { return }
        if additive { selection.properties.formUnion(addresses) } else { selection.properties = addresses }
        selection.layerIDs.formUnion(addresses.map(\.layerID))
    }

    /// The keys whose icons lie inside `rect` (time-canvas coordinates), on visible rows.
    func keys(in rect: CGRect) -> Set<KeyframeRef> {
        guard let composition = shownComposition else { return [] }
        var result = Set<KeyframeRef>()
        for index in metrics.visibleRows {
            let row = rows[index]
            let span = metrics.rowSpan(index)
            let midY = (span.top + span.bottom) / 2
            guard midY >= rect.minY - Theme.Timeline.keySize / 2, midY <= rect.maxY + Theme.Timeline.keySize / 2,
                  composition.layers.indices.contains(row.layerIndex) else { continue }
            let layer = composition.layers[row.layerIndex]
            let paths: [PropertyPath]
            switch row.kind {
            case .property: paths = [row.path]
            case .group where !row.isExpanded: paths = row.descendants
            case .layer where !row.isExpanded: paths = layer.animatedProperties().map(\.path)
            default: continue
            }
            for path in paths {
                guard let property = layer.property(at: path) else { continue }
                for key in property.keyframes {
                    let x = metrics.x(for: layer.startTime + key.time)
                    if x >= rect.minX - 2 && x <= rect.maxX + 2 {
                        result.insert(KeyframeRef(address: PropertyAddress(compositionID: composition.id, layerID: layer.id, path: path), keyframeID: key.id))
                    }
                }
            }
        }
        return result
    }

    // MARK: Values

    private func pressValue(row index: Int, field: ValueField, at point: CGPoint, flags: NSEvent.ModifierFlags) {
        let row = rows[index]
        guard let layer = layer(of: row) else { return }
        if layer.switches.isLocked { refuseLocked(row); return }
        if TextSettingID.isSetting(row.path), let problem = TextSettings.problem(setting: row.path, in: layer) {
            session.statusMessage = problem
            return
        }
        switch field.kind {
        case .number(let dimension):
            guard let spec = row.spec, let composition = shownComposition else { return }
            selectPropertyRowIfNeeded(index)
            let targets = scrubTargets(row: row, in: composition)
            guard !targets.isEmpty, let base = session.beginInteractiveEdit() else { return }
            gesture = .scrubValue(ValueScrub(row: row, spec: spec, dimension: dimension, base: base, startX: point.x, targets: targets,
                                             linked: spec.id == "scale" && !unlinkedScales.contains(GroupKey(layerID: row.layerID, path: row.path))))
            pendingValueClick = (index, dimension, point)
        case .link:
            let key = GroupKey(layerID: row.layerID, path: row.path)
            if unlinkedScales.contains(key) { unlinkedScales.remove(key) } else { unlinkedScales.insert(key) }
            requestFrames(time: false)
        case .color:
            pickColor(row: index)
        case .toggle:
            toggleBoolValue(row: index)
        case .menu:
            showValueMenu(row: index, at: point)
        case .display:
            selectRow(index, flags: flags)
        }
    }

    /// Every selected layer with this property (the one clicked first), unlocked.
    func scrubTargets(row: TimelineRow, in composition: Composition) -> [(layerID: UUID, value: PropertyValue)] {
        var ids = [row.layerID]
        if shownSelection.layerIDs.contains(row.layerID) { ids += composition.layers.map(\.id).filter { $0 != row.layerID && shownSelection.layerIDs.contains($0) } }
        let time = currentTime
        if TextSettingID.isSetting(row.path) {
            return ids.compactMap { id in
                guard let layer = composition.layer(id), !layer.switches.isLocked, let value = TextSettings.value(of: row.path, in: layer, rate: rate) else { return nil }
                return (id, value)
            }
        }
        return ids.compactMap { id in
            guard let layer = composition.layer(id), !layer.switches.isLocked, let property = layer.property(at: row.path),
                  property.kind == row.spec?.kind else { return nil }
            return (id, property.value(at: layer.layerTime(at: time)))
        }
    }

    private func dragValue(_ scrub: ValueScrub, to point: CGPoint, flags: NSEvent.ModifierFlags) {
        if let click = pendingValueClick {
            guard abs(point.x - click.point.x) >= Theme.Timeline.dragThreshold else { return }
            pendingValueClick = nil
        }
        var steps = Double((point.x - scrub.startX) / Theme.Timeline.scrubPointsPerStep)
        if flags.contains(.shift) { steps *= 10 }
        if flags.contains(.command) { steps /= 10 }
        let delta = steps * Self.scrubStep(scrub.spec)
        var composition = scrub.base
        let time = currentTime
        for target in scrub.targets {
            guard var components = target.value.components else { continue }
            let d = min(scrub.dimension, components.count - 1)
            let before = components[d]
            components[d] = ValueFormat.clamp(before + delta, spec: scrub.spec)
            if scrub.linked && before != 0 {
                let ratio = components[d] / before
                for i in components.indices where i != d { components[i] = ValueFormat.clamp(components[i] * ratio, spec: scrub.spec) }
            } else if scrub.linked {
                for i in components.indices where i != d { components[i] = ValueFormat.clamp(components[i] + delta, spec: scrub.spec) }
            }
            if let value = PropertyValue.fromComponents(components, kind: target.value.kind) {
                if TextSettingID.isSetting(scrub.row.path) {
                    let rate = self.rate
                    composition.updateLayer(target.layerID) { TextSettings.set(value, of: scrub.row.path, in: &$0, rate: rate) }
                } else {
                    composition.setValue(value, of: scrub.row.path, layer: target.layerID, at: time)
                }
            }
        }
        previewEdit(composition, touching: Set(scrub.targets.map(\.layerID)))
    }

    /// How much one point of scrubbing changes a value: one unit, or a two-hundredth of a small slider range.
    static func scrubStep(_ spec: PropertySpec) -> Double {
        guard let range = spec.sliderRange ?? spec.range, range.upperBound - range.lowerBound < 20, range.upperBound - range.lowerBound > 0 else {
            return spec.unit == .seconds ? 1.0 / 30 : 1
        }
        return GraphStep.nice((range.upperBound - range.lowerBound) / 200)
    }

    // MARK: Reordering layers

    private func insertionY(at y: CGFloat) -> CGFloat {
        let index = layerInsertionRow(atY: y)
        let top = index < rows.count ? metrics.rowSpan(index).top : metrics.rowsTop + metrics.contentHeight - scrollY
        return min(max(top, metrics.rowsTop), metrics.rowsTop + metrics.rowsHeight)
    }

    /// The row (a layer row, or the end) a drop at `y` goes before.
    func layerInsertionRow(atY y: CGFloat) -> Int {
        var index = metrics.insertionRow(atY: y)
        // Insert only between layers: skip forward past the property rows of the layer above.
        while index < rows.count, rows[index].kind != .layer { index += 1 }
        return index
    }

    /// The composition stack index (among layers not being moved) a drop before row `index` means.
    func stackIndex(beforeRow index: Int, moving ids: Set<UUID>) -> Int {
        guard let composition = shownComposition else { return 0 }
        let before = index < rows.count ? rows[index].layerIndex : composition.layers.count
        return composition.layers[..<before].filter { !ids.contains($0.id) }.count
    }

    private func finishReorder(_ ids: Set<UUID>, at y: CGFloat) {
        let target = stackIndex(beforeRow: layerInsertionRow(atY: y), moving: ids)
        session.editComposition(ids.count == 1 ? "Move Layer" : "Move Layers") { $0.moveLayers(ids, to: target) }
    }

    // MARK: Reordering effects

    /// The effect a group row is (an `effects/<id>` row), if any.
    func effectID(of row: TimelineRow) -> UUID? {
        let c = row.path.components
        guard row.kind == .group, c.count == 2, c[0] == "effects" else { return nil }
        return UUID(uuidString: c[1])
    }

    /// Where an effect dropped at `y` goes among its layer's effects (0…count) and the insertion line.
    func effectInsertion(layerID: UUID, atY y: CGFloat) -> (index: Int, y: CGFloat)? {
        let effectRows = rows.indices.filter { rows[$0].layerID == layerID && effectID(of: rows[$0]) != nil }
        guard let first = effectRows.first, let last = effectRows.last else { return nil }
        var index = 0
        var lineY = metrics.rowSpan(first).top
        for (i, row) in effectRows.enumerated() {
            let span = metrics.rowSpan(row)
            // An effect's rows run to the next effect (or the end of the Effects group).
            if y >= (span.top + span.bottom) / 2 {
                index = i + 1
                let next = i + 1 < effectRows.count ? metrics.rowSpan(effectRows[i + 1]).top : endOfGroup(after: last)
                lineY = next
            }
        }
        return (index, lineY)
    }

    private func endOfGroup(after row: Int) -> CGFloat {
        var end = row + 1
        while end < rows.count, rows[end].depth > rows[row].depth { end += 1 }
        return end < rows.count ? metrics.rowSpan(end).top : metrics.rowsTop + metrics.contentHeight - scrollY
    }

    // MARK: Switch painting (drag down a column to set the same switch on several layers)

    private func beginSwitchPaint(_ kind: TimelineSwitch, row index: Int) {
        guard let layer = layer(of: rows[index]) else { return }
        if layer.switches.isLocked && kind != .lock { refuseLocked(rows[index]); return }
        guard let base = session.beginInteractiveEdit() else { return }
        let on = !kind.isOn(layer)
        var composition = base
        composition.updateLayer(layer.id) { kind.set(on, on: &$0) }
        gesture = .paintSwitch(kind, on: on, touched: [layer.id], base: base)
        previewEdit(composition, touching: [layer.id])
    }

    // MARK: Zoom bar

    private func pressZoomBar(_ part: ZoomPart, at point: CGPoint) {
        if part == .track, let composition = shownComposition {
            // Clicking the track centres the view there.
            let track = zoomBarBand.insetBy(dx: Theme.space2, dy: 7)
            let fraction = Double((point.x - timeFrame.minX - track.minX) / max(track.width, 1))
            scrollTime(toStart: MediaTime(seconds: composition.duration.seconds * fraction) - MediaTime(seconds: visibleDuration.seconds / 2))
            return
        }
        gesture = .zoomBar(part, startX: point.x, start: startTime, pointsPerSecond: pointsPerSecond)
    }

    private func dragZoomBar(_ part: ZoomPart, startX: CGFloat, start: MediaTime, pointsPerSecond pps: Double, to point: CGPoint) {
        guard let composition = shownComposition else { return }
        let track = zoomBarBand.insetBy(dx: Theme.space2, dy: 7)
        let secondsPerPoint = composition.duration.seconds / Double(max(track.width, 1))
        let dt = Double(point.x - startX) * secondsPerPoint
        let visible = Double(timeWidth - TimelineLayout.leadingInset * 2) / pps
        switch part {
        case .body:
            scrollTime(toStart: start + MediaTime(seconds: dt))
        case .start:
            let newVisible = max(visible - dt, 1 / max(rate.fps, 1))
            pointsPerSecond = min(max(Double(timeWidth - TimelineLayout.leadingInset * 2) / newVisible, minPointsPerSecond), TimelineLayout.maxPointsPerSecond(for: rate))
            startTime = .zero
            scrollTime(toStart: start + MediaTime(seconds: visible - newVisible))
            layoutViewChanged()
        case .end:
            let newVisible = max(visible + dt, 1 / max(rate.fps, 1))
            pointsPerSecond = min(max(Double(timeWidth - TimelineLayout.leadingInset * 2) / newVisible, minPointsPerSecond), TimelineLayout.maxPointsPerSecond(for: rate))
            startTime = start
            layoutViewChanged()
        case .track:
            break
        }
    }

    /// Re-applies zoom and scroll after setting them directly.
    func layoutViewChanged() {
        startTime = min(max(startTime, .zero), maxStartTime)
        metrics.pointsPerSecond = pointsPerSecond
        metrics.start = startTime
        updatePlayhead()
        fieldEditor.reposition()
        requestFrames()
    }
}

extension TimelinePanelView.Region {
    var isOutline: Bool { if case .outline = self { true } else { false } }
}

extension TimelineSwitch {
    /// Sets the switch on a layer.
    func set(_ on: Bool, on layer: inout Layer) {
        switch self {
        case .visible: layer.switches.isVisible = on
        case .audible: layer.switches.isAudible = on
        case .solo: layer.switches.isSolo = on
        case .lock: layer.switches.isLocked = on
        case .shy: layer.switches.isShy = on
        case .collapse: layer.switches.collapsesTransformations = on
        case .effects: layer.switches.effectsEnabled = on
        case .frameBlend: layer.switches.blendsFrames = on
        case .motionBlur: layer.switches.hasMotionBlur = on
        case .adjustment: layer.switches.isAdjustment = on
        case .threeD:
            guard layer.switches.is3D != on else { return }
            layer.setThreeD(on)
        }
    }
}

enum GraphStep {
    /// The nearest 1, 2 or 5 × 10ⁿ at or below `raw`.
    static func nice(_ raw: Double) -> Double {
        guard raw > 0, raw.isFinite else { return 1 }
        let power = pow(10, floor(log10(raw)))
        let fraction = raw / power
        return (fraction >= 5 ? 5 : fraction >= 2 ? 2 : 1) * power
    }
}
