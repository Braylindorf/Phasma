// OWNER: Interface workstream (O2, Round 5). Text animation in the timeline: the stored-choice rows of
// selectors and animators (`TextSettings`: menus, switches and frame fields that edit stored values,
// one undo step each), the sequence selector's window drawn on its row in the time area (dragged to
// change Offset, at its ends Duration), the selector and animator context menus (kind, mode, unit,
// order, response, direction, anchor, Convert Timing to Progress Keys, grouping, clip, delete), and
// a selector made by a newer version shown dimmed and inert, saying why.
import AppKit
import PhasmaCore

extension TimelinePanelView {
    // MARK: Rows that hold stored values (Path Options, text settings)

    /// True for rows whose value isn't an animated property.
    func isStoredRow(_ path: PropertyPath) -> Bool { TextPathRows.isOption(path) || TextSettingID.isSetting(path) }

    /// The value a stored row shows, or nil.
    func storedValue(_ path: PropertyPath, in layer: Layer) -> PropertyValue? {
        if TextPathRows.isOption(path) { return TextPathRows.value(of: path, in: layer) }
        if TextSettingID.isSetting(path) { return TextSettings.value(of: path, in: layer, rate: rate) }
        return nil
    }

    /// The layers a change of a text setting row goes to: the row's layer, then the other selected
    /// text layers that have the same row (unlocked).
    func settingTargets(_ row: TimelineRow) -> [UUID] {
        guard let composition = shownComposition else { return [] }
        var ids = [row.layerID]
        if shownSelection.layerIDs.contains(row.layerID) {
            ids += composition.layers.map(\.id).filter { $0 != row.layerID && shownSelection.layerIDs.contains($0) }
        }
        return ids.filter { id in
            guard let layer = composition.layer(id), !layer.switches.isLocked else { return false }
            return TextSettings.value(of: row.path, in: layer, rate: rate) != nil
        }
    }

    /// A click (or Return) on a text setting row's control: its menu or its switch. True when it was one.
    func handleTextSettingClick(row index: Int, at point: CGPoint) -> Bool {
        let row = rows[index]
        guard TextSettingID.isSetting(row.path), let layer = layer(of: row), let spec = TextSettings.spec(for: row.path),
              let current = TextSettings.value(of: row.path, in: layer, rate: rate) else { return false }
        if let problem = TextSettings.problem(setting: row.path, in: layer) {
            session.statusMessage = problem
            return true
        }
        let targets = settingTargets(row)
        switch spec.kind {
        case .choice:
            let menu = NSMenu()
            for (i, choice) in spec.choices.enumerated() {
                let item = MenuAction.item(choice) { [weak self] in self?.session.setTextSetting(.choice(i), of: row.path, layers: targets) }
                item.state = current.choice == i ? .on : .off
                menu.addItem(item)
            }
            popUp(menu, at: point)
        case .bool:
            session.setTextSetting(.bool(!(current.bool ?? false)), of: row.path, layers: targets)
        default:
            return false
        }
        return true
    }

    // MARK: Selector rows

    /// The selector a group row shows, when it is one.
    func selector(of row: TimelineRow, layer: Layer) -> (animator: TextAnimator, selector: TextRangeSelector)? {
        guard row.kind == .group, row.path.components.count == 5, let ids = EditorSession.selectorIDs(in: row.path),
              case .text(let data) = layer.source, let animator = data.animators.first(where: { $0.id == ids.animator }),
              let selector = animator.selectors.first(where: { $0.id == ids.selector }) else { return nil }
        return (animator, selector)
    }

    /// What a selector row says it is: "Sequence Selector 1"'s kind, for the accessibility label.
    static func kindName(_ kindID: String) -> String {
        switch kindID {
        case TextSelectorKind.range: "Range Selector"
        case TextSelectorKind.sequence: "Sequence Selector"
        case TextSelectorKind.wiggly: "Wiggly Selector"
        default: "Selector"
        }
    }

    /// The help a hovered row gives: a selector made by a newer version, or a switch that can't be used.
    func help(forRow index: Int) -> String? {
        guard rows.indices.contains(index), let layer = layer(of: rows[index]) else { return nil }
        let row = rows[index]
        if let found = selector(of: row, layer: layer), !found.selector.isSupported { return TextAnimationReason.unsupportedSelector }
        if row.path.last == TextSettingID.clip, layer.source.text?.pathOptions != nil { return TextAnimationReason.pathClip }
        return nil
    }

    /// The context menu of a selector row.
    func addSelectorItems(to menu: NSMenu, row index: Int) -> Bool {
        let row = rows[index]
        guard let layer = layer(of: row), let (animator, selector) = selector(of: row, layer: layer) else { return false }
        let ref = TextSelectorRef(layerID: layer.id, animatorID: animator.id, selectorID: selector.id)
        guard selector.isSupported else {
            let note = NSMenuItem(title: TextAnimationReason.unsupportedSelector, action: nil, keyEquivalent: "")
            note.isEnabled = false
            menu.addItem(note)
            return true
        }
        func choices(_ title: String, _ id: String) {
            guard let spec = TextSettings.spec(for: PropertyPath([id])), let current = TextSettings.value(of: row.path.appending(id), in: layer, rate: rate) else { return }
            let sub = NSMenu()
            for (i, name) in spec.choices.enumerated() {
                let item = MenuAction.item(name) { [weak self] in
                    self?.session.setTextSetting(.choice(i), of: row.path.appending(id), layers: [layer.id])
                }
                item.state = current.choice == i ? .on : .off
                sub.addItem(item)
            }
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = sub
            menu.addItem(item)
        }
        choices("Based On", TextSettingID.basedOn)
        choices("Mode", TextSettingID.mode)
        if selector.kindID == TextSelectorKind.sequence {
            choices("Anchor", TextSettingID.anchor)
            choices("Order", TextSettingID.order)
            choices("Response", TextSettingID.response)
            choices("Direction", TextSettingID.direction)
            menu.addItem(.separator())
            let convert = MenuAction.item("Convert Timing to Progress Keys") { [weak self] in self?.session.convertSequenceTiming([ref]) }
            if selector.timing?.anchorID == TextSequenceAnchor.manual {
                convert.isEnabled = false
                convert.toolTip = "“\(selector.name)” already takes its timing from Progress."
            }
            menu.autoenablesItems = false
            menu.addItem(convert)
        }
        menu.addItem(.separator())
        menu.addItem(MenuAction.item("Delete Selector") { [weak self] in
            self?.session.editComposition("Delete Selector") { c in
                c.updateLayer(layer.id) { l in
                    guard case .text(var data) = l.source, let a = data.animators.firstIndex(where: { $0.id == animator.id }) else { return }
                    data.animators[a].selectors.removeAll { $0.id == selector.id }
                    l.source = .text(data)
                }
            }
        })
        return true
    }

    /// Grouping and Clip to Line in an animator's context menu.
    func addAnimatorSettingItems(to menu: NSMenu, animator id: UUID, layer: Layer) {
        guard case .text(let data) = layer.source, let animator = data.animators.first(where: { $0.id == id }) else { return }
        let base = PropertyPath(["text", "animators", id.uuidString])
        let grouping = NSMenu()
        for (i, choice) in TextSettings.groupings.enumerated() {
            let item = MenuAction.item(choice.name) { [weak self] in
                self?.session.setTextSetting(.choice(i), of: base.appending(TextSettingID.grouping), layers: [layer.id])
            }
            item.state = animator.groupingID == choice.id ? .on : .off
            grouping.addItem(item)
        }
        let groupingItem = NSMenuItem(title: "Grouping", action: nil, keyEquivalent: "")
        groupingItem.submenu = grouping
        menu.addItem(groupingItem)
        let clips = animator.clipID == TextAnimatorClip.originalLine
        let clip = MenuAction.item("Clip to Line") { [weak self] in
            self?.session.setTextSetting(.bool(!clips), of: base.appending(TextSettingID.clip), layers: [layer.id])
        }
        clip.state = clips ? .on : .off
        if data.pathOptions != nil {
            menu.autoenablesItems = false
            clip.isEnabled = false
            clip.toolTip = TextAnimationReason.pathClip
        }
        menu.addItem(clip)
    }

    // MARK: The sequence window

    /// The window of the sequence selector a row shows, in composition time.
    func sequenceWindow(of row: TimelineRow, layer: Layer) -> TimeRange? {
        guard let (_, selector) = selector(of: row, layer: layer) else { return nil }
        return TextSettings.window(of: selector, on: layer, rate: rate)
    }

    /// The window's rect on its row (time-canvas coordinates).
    func sequenceWindowRect(_ window: TimeRange, in rect: CGRect) -> CGRect {
        let x0 = metrics.x(for: window.start), x1 = metrics.x(for: window.end)
        let inset = Theme.Timeline.barInset + 3
        return CGRect(x: x0, y: rect.minY + inset, width: max(x1 - x0, 3), height: rect.height - 2 * inset)
    }

    func drawSequenceWindow(_ w: inout SceneWriter, row: TimelineRow, layer: Layer, rect: CGRect, palette p: TimelinePalette) {
        guard let (_, selector) = selector(of: row, layer: layer), let window = TextSettings.window(of: selector, on: layer, rate: rate) else { return }
        let bar = sequenceWindowRect(window, in: rect)
        // Repeat: the gesture's later passes, fainter, while the layer shows.
        if selector.timing?.anchorID == TextSequenceAnchor.repeat, window.duration > .zero {
            var start = window.end
            var pass = 0
            while start < layer.outPoint, pass < 400 {
                let next = sequenceWindowRect(TimeRange(start: start, duration: window.duration), in: rect)
                if next.minX > timeWidth { break }
                if next.maxX >= 0 { w.rect(next.insetBy(dx: 0.5, dy: 0), fill: p.accent, radius: Theme.Timeline.barRadius, alpha: 0.12) }
                start = start + window.duration
                pass += 1
            }
        }
        w.rect(bar, fill: p.accent, radius: Theme.Timeline.barRadius, alpha: 0.32)
        // Its ends are handles (Duration); a direction mark says which way the units go.
        let handle: CGFloat = 4
        w.rect(CGRect(x: bar.minX, y: bar.minY, width: min(handle, bar.width / 2), height: bar.height), fill: p.accent, radius: 1.5)
        w.rect(CGRect(x: bar.maxX - min(handle, bar.width / 2), y: bar.minY, width: min(handle, bar.width / 2), height: bar.height), fill: p.accent, radius: 1.5)
        if bar.width > 40 {
            let arrive = selector.polarityID != TextSequencePolarity.apply
            w.symbol(arrive ? "arrow.down.to.line" : "arrow.up.to.line", size: 9, center: CGPoint(x: bar.midX, y: bar.midY), color: p.fg, alpha: 0.8)
        }
    }

    /// What of a sequence window is at `x` on row `index`, if anything.
    func sequenceWindowHit(row index: Int, layer: Layer, at p: CGPoint) -> SequenceWindowPart? {
        let row = rows[index]
        guard !layer.switches.isLocked, let window = sequenceWindow(of: row, layer: layer) else { return nil }
        let bar = sequenceWindowRect(window, in: metrics.rowRect(index, width: timeWidth))
        guard p.y >= bar.minY - 2, p.y <= bar.maxY + 2 else { return nil }
        let tolerance = min(Theme.Timeline.edgeTolerance, max(bar.width / 4, 1))
        if abs(p.x - bar.minX) <= tolerance { return .start }
        if abs(p.x - bar.maxX) <= tolerance { return .end }
        return p.x > bar.minX && p.x < bar.maxX ? .body : nil
    }

    /// Starts dragging a sequence window.
    func beginSequenceWindowDrag(row index: Int, part: SequenceWindowPart, at start: CGPoint) -> TimelineGesture? {
        let row = rows[index]
        guard let layer = layer(of: row), let (animator, selector) = selector(of: row, layer: layer),
              let base = session.beginInteractiveEdit() else { return nil }
        let grab = rate.round(metrics.time(atX: start.x - timeFrame.minX))
        return .sequenceWindow(TextSelectorRef(layerID: layer.id, animatorID: animator.id, selectorID: selector.id), part,
                               base: base, grab: grab, timing: selector.timing ?? TextSequenceTiming())
    }

    /// Applies the drag's total change (whole frames) to the selector's timing in a copy of `base`.
    func dragSequenceWindow(_ ref: TextSelectorRef, _ part: SequenceWindowPart, base: Composition, grab: MediaTime, timing: TextSequenceTiming, to point: CGPoint) {
        let now = rate.round(metrics.time(atX: point.x - timeFrame.minX))
        let frames = rate.frameIndex(at: now) - rate.frameIndex(at: grab)
        let next = TextSettings.dragWindow(part, by: frames, timing: timing, rate: rate)
        var composition = base
        composition.updateLayer(ref.layerID) { layer in
            guard case .text(var data) = layer.source, let a = data.animators.firstIndex(where: { $0.id == ref.animatorID }),
                  let s = data.animators[a].selectors.firstIndex(where: { $0.id == ref.selectorID }) else { return }
            data.animators[a].selectors[s].timing = next
            layer.source = .text(data)
        }
        previewEdit(composition, touching: [ref.layerID])
    }
}
