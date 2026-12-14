// OWNER: Timeline workstream. The timeline's own keys and commands. After Effects' single-key shortcuts
// that belong to the whole app (P S R T A U UU E M MM L F, J K, B N, [ ] ⌥[ ⌥], F9, ⇧F3, F4, = - ;, Delete,
// Home/End, *) are menu items (`Command`): the menu bar takes them before any view, and they reach the
// timeline through the responder chain or the session. What stays here is what only the timeline can
// do: show what a reveal asked for (`SessionExtras.revealRequest`), the graph editor, the column sets,
// time zoom, row focus with the arrows, Return to rename or type, ⇧1…9 / 1…9 for numbered composition
// markers, Page Up / Page Down a frame (⌥ nudges keys or layers), roving keys and selecting equal keys.
import AppKit
import PhasmaCore

extension TimelinePanelView {
    /// Handles a key for the timeline. Returns false for keys it doesn't use (they go up the chain).
    func handleKey(_ event: NSEvent) -> Bool {
        guard shownComposition != nil else { return false }
        let flags = event.modifierFlags.intersection([.shift, .control, .option, .command])
        let shift = flags.contains(.shift), option = flags.contains(.option), command = flags.contains(.command)
        switch event.keyCode {
        case 116 where !command, 121 where !command: // Page Up, Page Down
            let direction = event.keyCode == 116 ? -1 : 1
            if option { nudge(by: direction * (shift ? 10 : 1)) } else { session.step(frames: direction * (shift ? 10 : 1)) }
            return true
        case 126 where !command && !option, 125 where !command && !option: // ↑ ↓
            moveFocus(by: event.keyCode == 126 ? -1 : 1, extend: shift)
            return true
        case 123 where !command && !option, 124 where !command && !option: // ← →
            if let focusedRow, rows.indices.contains(focusedRow), rows[focusedRow].kind == .layer || rows[focusedRow].kind == .group {
                let open = event.keyCode == 124
                if rows[focusedRow].isExpanded != open { toggleTwirl(row: focusedRow, recursive: false) }
            }
            return true
        case 36, 76: // Return, Enter
            guard let focusedRow, rows.indices.contains(focusedRow) else { return false }
            if rows[focusedRow].kind == .layer { beginRename(row: focusedRow) }
            else if rows[focusedRow].kind == .property { activateValue(row: focusedRow) }
            else if rows[focusedRow].kind == .expression { beginExpressionEdit(row: focusedRow) }
            return true
        default:
            break
        }
        if let digit = Self.digitKeyCodes[event.keyCode], !command, !option {
            if shift { setNumberedMarker(digit) } else { goToNumberedMarker(digit) }
            return true
        }
        return false
    }

    /// The main keyboard's digit keys (key codes), for markers.
    static let digitKeyCodes: [UInt16: Int] = [29: 0, 18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]

    // MARK: Reveal

    /// Shows what the session's reveal request asks for (P S R T A U UU E M MM L F from any panel, the
    /// Animation menu, Effect Controls' Reveal in Timeline). Each request is applied once.
    func followRevealRequest() {
        guard let request = session.extras.revealRequest, request.serial != appliedRevealSerial else { return }
        appliedRevealSerial = request.serial
        guard shownComposition != nil else { return }
        switch request.kind {
        case .position: reveal(.position, additive: request.adding, layers: request.layerIDs)
        case .scale: reveal(.scale, additive: request.adding, layers: request.layerIDs)
        case .rotation: reveal(.rotation, additive: request.adding, layers: request.layerIDs)
        case .opacity: reveal(.opacity, additive: request.adding, layers: request.layerIDs)
        case .anchorPoint: reveal(.anchorPoint, additive: request.adding, layers: request.layerIDs)
        case .animated: reveal(.animated, additive: request.adding, layers: request.layerIDs)
        case .modified: reveal(.changed, additive: request.adding, layers: request.layerIDs)
        case .effects: reveal(.effects, additive: request.adding, layers: request.layerIDs)
        case .masks: reveal(.masks, additive: request.adding, layers: request.layerIDs)
        case .maskPaths: reveal(.maskPaths, additive: request.adding, layers: request.layerIDs)
        case .audioLevels:
            // LL (two within half a second): the waveform, as After Effects shows it.
            let now = ProcessInfo.processInfo.systemUptime
            if let last = lastAudioLevelsReveal, now - last < 0.5 {
                lastAudioLevelsReveal = nil
                revealWaveforms(layers: request.layerIDs)
            } else {
                lastAudioLevelsReveal = now
                reveal(.audioLevels, additive: request.adding, layers: request.layerIDs)
            }
        case .maskFeather: reveal(.maskFeather, additive: request.adding, layers: request.layerIDs)
        case .paths: revealPaths(request.paths, layers: request.layerIDs)
        }
    }

    /// Shows only the waveform under `layers` that make sound (every such layer when none is given).
    func revealWaveforms(layers: Set<UUID>) {
        guard let composition = shownComposition else { return }
        let targets = composition.layers.filter { (layers.isEmpty || layers.contains($0.id)) && $0.hasAudioProperties }
        guard !targets.isEmpty else { return }
        var state = outline
        for layer in targets {
            state.expandedLayers.insert(layer.id)
            state.reveal[layer.id] = RevealFilter(paths: [WaveformRows.picture], flat: false)
            state.expandedGroups.insert(GroupKey(layerID: layer.id, path: PropertyPath(["audio"])))
            state.expandedGroups.insert(GroupKey(layerID: layer.id, path: WaveformRows.group))
        }
        outline = state
        outlineDidChange()
        if let index = rows.firstIndex(where: { $0.path == WaveformRows.picture }) { scrollToReveal(row: index) }
    }

    /// Opens the groups above exactly `paths` on `layers` (Reveal in Timeline) and scrolls to the first.
    func revealPaths(_ paths: Set<PropertyPath>, layers: Set<UUID>) {
        guard let composition = shownComposition else { return }
        var state = outline
        for id in layers where composition.layer(id) != nil {
            state.expandedLayers.insert(id)
            for path in paths {
                var prefix: [String] = []
                for component in path.components.dropLast() {
                    prefix.append(component)
                    state.expandedGroups.insert(GroupKey(layerID: id, path: PropertyPath(prefix)))
                }
            }
        }
        outline = state
        outlineDidChange()
        if let index = rows.firstIndex(where: { $0.kind == .property && layers.contains($0.layerID) && paths.contains($0.path) }) { scrollToReveal(row: index) }
    }

    /// Shows only `kind`'s properties under the selected layers (every layer when none is selected).
    /// ⇧ adds to what is shown; pressing the same key again on a layer showing just that closes it.
    func reveal(_ kind: RevealKind, additive: Bool, layers: Set<UUID>? = nil) {
        guard let composition = shownComposition else { return }
        let chosen = layers ?? shownSelection.layerIDs
        let targets = chosen.isEmpty ? composition.layers.map(\.id) : composition.layers.map(\.id).filter { chosen.contains($0) }
        var state = outline
        state.search = ""
        for id in targets {
            guard let layer = composition.layer(id) else { continue }
            let paths = kind.paths(on: layer, tree: trees.tree(for: layer))
            if additive, let existing = state.reveal[id] {
                let union = existing.paths.union(paths)
                state.reveal[id] = RevealFilter(paths: union, flat: existing.flat && kind.isFlat)
                state.expandedLayers.insert(id)
                continue
            }
            let filter = RevealFilter(paths: paths, flat: kind.isFlat)
            if paths.isEmpty || state.reveal[id] == filter {
                state.reveal[id] = nil
                state.expandedLayers.remove(id)
            } else {
                state.reveal[id] = filter
                state.expandedLayers.insert(id)
            }
        }
        outline = state
        toolbar.search.stringValue = ""
        outlineDidChange()
        if let first = targets.first, let index = rows.firstIndex(where: { $0.kind == .layer && $0.layerID == first }) { scrollToReveal(row: index) }
    }

    // MARK: Focus and frames

    private func moveFocus(by step: Int, extend: Bool) {
        guard !rows.isEmpty else { return }
        let next = min(max((focusedRow ?? (step > 0 ? -1 : rows.count)) + step, 0), rows.count - 1)
        selectRow(next, flags: extend ? [.shift] : [])
        focusedRow = next
        scrollToReveal(row: next)
    }

    /// ⌥PageUp / ⌥PageDown: the selected keys (or layers) one frame earlier or later.
    func nudge(by frames: Int) {
        let delta = rate.time(ofFrame: abs(frames)) * (frames < 0 ? -1 : 1)
        if !shownSelection.keyframes.isEmpty {
            let keys = selectedLocators
            session.editComposition("Move Keyframes") { $0.moveKeyframes(keys, by: delta) }
        } else if !shownSelection.layerIDs.isEmpty {
            let ids = editableLayers(shownSelection.layerIDs)
            session.editComposition("Move Layers") { c in for id in ids { c.shiftLayer(id, by: delta) } }
        }
    }

    var selectedLocators: [KeyframeLocator] {
        shownSelection.keyframes.map { KeyframeLocator(layerID: $0.address.layerID, path: $0.address.path, keyframeID: $0.keyframeID) }
    }

    // MARK: Responder-chain commands (the timeline's own; the menu bar sends them while it has focus)

    /// The interpolation commands of the timeline's buttons and context menu, run by the session.
    func applyEaseCommand(_ kind: EaseKind) {
        guard !shownSelection.keyframes.isEmpty else { session.statusMessage = "Select keyframes first."; return }
        session.applyEase(kind)
    }

    @objc func toggleGraphEditor(_ sender: Any?) { showsGraphEditor.toggle() }

    @objc func toggleSwitchesModes(_ sender: Any?) {
        var next = columns
        if next.showsSwitches && next.showsModes { next.showsModes = false }
        else { next.showsSwitches.toggle(); next.showsModes = !next.showsSwitches }
        columns = next
    }

    /// What J and K visit: keys of the properties showing, layer markers of the layers showing,
    /// composition markers and the work area's ends. The session's J and K ask for these.
    func visibleItemTimes() -> [MediaTime] {
        guard let composition = shownComposition else { return [] }
        var times = Set<MediaTime>([composition.workArea.start, composition.workArea.end - rate.frameDuration])
        for marker in composition.markers { times.insert(marker.time) }
        var paths: [UUID: Set<PropertyPath>] = [:]
        for row in rows {
            if row.kind == .property { paths[row.layerID, default: []].insert(row.path) }
            if row.kind == .layer, let layer = layer(of: row) { for marker in layer.markers { times.insert(layer.startTime + marker.time) } }
        }
        for (layerID, set) in paths { times.formUnion(composition.keyframeTimes(of: layerID, visibleOnly: set)) }
        return times.sorted()
    }

    /// Paste with the timeline focused: copied keys of one property go onto the one selected property
    /// when it is another of the same kind (X Position's keys onto Y Position); otherwise Paste as usual.
    @objc func paste(_ sender: Any?) {
        if session.pasteKeyframesOntoSelectedProperty() { return }
        session.perform(.paste)
    }

    @objc func zoomTimeIn(_ sender: Any?) { zoomIn() }
    @objc func zoomTimeOut(_ sender: Any?) { zoomOut() }
    @objc func toggleTimeFit(_ sender: Any?) { toggleFit() }

    /// Adds to the selection every key of the same properties whose value equals a selected key's.
    @objc func selectEqualKeyframes(_ sender: Any?) {
        guard let composition = shownComposition else { return }
        var selection = shownSelection
        for ref in shownSelection.keyframes {
            guard let property = composition.layer(ref.address.layerID)?.property(at: ref.address.path), let key = property.keyframe(id: ref.keyframeID) else { continue }
            for other in property.keyframes where other.value == key.value { selection.keyframes.insert(KeyframeRef(address: ref.address, keyframeID: other.id)) }
        }
        setSelection(selection)
    }

    /// Rove Across Time: the selected keys (never a property's first or last) lose their own times
    /// and are spaced so the speed between their neighbours is constant (`resolveRovingKeyframes`).
    @objc func toggleRovingKeyframes(_ sender: Any?) {
        let keys = selectedLocators
        guard let composition = shownComposition, let first = keys.first,
              let key = composition.layer(first.layerID)?.property(at: first.path)?.keyframe(id: first.keyframeID) else { return }
        let roving = !key.isRoving
        session.editComposition(roving ? "Rove Across Time" : "Lock to Time") { c in
            for (layerID, paths) in Composition.grouped(keys) {
                c.updateLayer(layerID) { layer in
                    for (path, ids) in paths {
                        layer.updateProperty(at: path) { property in
                            for i in property.keyframes.indices where ids.contains(property.keyframes[i].id) {
                                // The first and last key of a property never rove.
                                property.keyframes[i].isRoving = roving && i > 0 && i < property.keyframes.count - 1
                            }
                            property.resolveRovingKeyframes()
                        }
                    }
                }
            }
        }
    }

    // MARK: Markers

    /// ⇧1…⇧9: composition marker "n" at the playhead (moving it if it exists).
    func setNumberedMarker(_ number: Int) {
        let time = rate.floor(currentTime)
        session.editComposition("Composition Marker \(number)") { c in
            if let i = c.markers.firstIndex(where: { $0.comment == "\(number)" }) { c.markers[i].time = time }
            else { c.markers.append(Marker(time: time, comment: "\(number)")) }
        }
    }

    func goToNumberedMarker(_ number: Int) {
        if let marker = shownComposition?.markers.first(where: { $0.comment == "\(number)" }) { session.preview.seek(to: marker.time) }
    }

    // MARK: Validation

    /// Why a command can't run now (nil = it can). Menus show it as the disabled item's help.
    func reasonUnavailable(_ action: Selector) -> String? {
        guard shownComposition != nil else { return CommandReason.noComposition }
        if action == #selector(selectEqualKeyframes(_:)) || action == #selector(toggleRovingKeyframes(_:)) {
            return shownSelection.keyframes.isEmpty ? "Select keyframes first." : nil
        }
        if action == #selector(paste(_:)) {
            return session.keyframePasteTarget != nil ? nil : session.problem(for: .paste)
        }
        return nil
    }
}

extension TimelinePanelView: NSMenuItemValidation {
    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let action = item.action else { return true }
        if action == #selector(toggleGraphEditor(_:)) { item.state = showsGraphEditor ? .on : .off }
        let reason = reasonUnavailable(action)
        item.toolTip = reason
        return reason == nil
    }
}

extension MediaTime {
    static func * (time: MediaTime, factor: Int) -> MediaTime { MediaTime(ticks: time.ticks * Int64(factor)) }
}
