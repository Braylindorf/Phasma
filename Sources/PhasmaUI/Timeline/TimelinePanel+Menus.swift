// OWNER: Timeline workstream. Context menus: on keys (interpolation, ease, velocity, roving, select equal,
// time-reverse, copy, delete), on layers and their bars (rename, label, blend mode, switches, reveal), on
// properties (stopwatch, keyframes, expressions), on markers and on the empty time area.
import AppKit
import PhasmaCore

extension TimelinePanelView {
    func contextMenu(at point: CGPoint) -> NSMenu? {
        let hit = self.hit(point)
        let menu = NSMenu()
        // Command items (`MainMenu.item`) travel the responder chain and validate like the menu bar's.
        menu.autoenablesItems = true
        switch hit {
        case .key(let index, let ref):
            if !shownSelection.keyframes.contains(ref) { var s = shownSelection; s.keyframes = [ref]; setSelection(s) }
            _ = index
            addKeyItems(to: menu)
        case .summaryKey, .graphPoint, .graphHandle:
            addKeyItems(to: menu)
        case .layerName(let index), .outlineRow(let index), .bar(let index, _), .twirl(let index), .timeRow(let index):
            let row = rows[index]
            if row.kind == .layer {
                if !shownSelection.layerIDs.contains(row.layerID) { selectRow(index, flags: []) }
                addLayerItems(to: menu, row: index, at: point)
            } else if row.kind == .property || row.kind == .expression {
                addPropertyItems(to: menu, row: index)
            } else if row.kind == .group {
                addGroupItems(to: menu, row: index)
            } else {
                return nil
            }
        case .compMarker(let id):
            menu.addItem(MenuAction.item("Rename Marker…") { [weak self] in self?.beginMarkerRename(id) })
            menu.addItem(MenuAction.item("Delete Marker") { [weak self] in
                self?.session.editComposition("Delete Marker") { $0.markers.removeAll { $0.id == id } }
            })
        case .layerMarker(let index, let id):
            let layerID = rows[index].layerID
            menu.addItem(MenuAction.item("Delete Layer Marker") { [weak self] in
                self?.session.editComposition("Delete Layer Marker") { $0.updateLayer(layerID) { $0.markers.removeAll { $0.id == id } } }
            })
        case .timeEmpty, .graphEmpty, .ruler:
            menu.addItem(MainMenu.item(.paste, shortcut: .some(nil)))
            menu.addItem(MenuAction.item("Add Composition Marker") { [weak self] in
                guard let self else { return }
                let time = self.rate.floor(self.currentTime)
                self.session.editComposition("Add Marker") { $0.markers.append(Marker(time: time)) }
            })
            menu.addItem(.separator())
            menu.addItem(MainMenu.item(.toggleGraphEditor, shortcut: .some(nil)))
        default:
            return nil
        }
        return menu.items.isEmpty ? nil : menu
    }

    private func addKeyItems(to menu: NSMenu) {
        let interpolation = NSMenu()
        interpolation.addItem(MainMenu.item(.linearKeyframes, shortcut: .some(nil)))
        interpolation.addItem(MainMenu.item(.easyEase, "Bézier (Easy Ease)", shortcut: .some(nil)))
        interpolation.addItem(MenuAction.item("Auto Bézier") { [weak self] in self?.applyEaseCommand(.autoBezier) })
        interpolation.addItem(MainMenu.item(.toggleHoldKeyframe, "Hold", shortcut: .some(nil)))
        interpolation.addItem(.separator())
        interpolation.addItem(MainMenu.item(.keyframeInterpolation, shortcut: .some(nil)))
        let interpolationItem = NSMenuItem(title: "Keyframe Interpolation", action: nil, keyEquivalent: "")
        interpolationItem.submenu = interpolation
        menu.addItem(interpolationItem)
        let assistant = NSMenu()
        for command in [Command.easyEase, .easyEaseIn, .easyEaseOut, .timeReverseKeyframes] { assistant.addItem(MainMenu.item(command, shortcut: .some(nil))) }
        let assistantItem = NSMenuItem(title: "Keyframe Assistant", action: nil, keyEquivalent: "")
        assistantItem.submenu = assistant
        menu.addItem(assistantItem)
        menu.addItem(MainMenu.item(.keyframeVelocity, shortcut: .some(nil)))
        menu.addItem(MenuAction.item("Rove Across Time") { [weak self] in self?.toggleRovingKeyframes(nil) })
        menu.addItem(.separator())
        menu.addItem(MenuAction.item("Select Equal Keyframes") { [weak self] in self?.selectEqualKeyframes(nil) })
        menu.addItem(MainMenu.item(.copy, shortcut: .some(nil)))
        menu.addItem(MainMenu.item(.delete, shortcut: .some(nil)))
    }

    private func addLayerItems(to menu: NSMenu, row index: Int, at point: CGPoint) {
        guard let layer = layer(of: rows[index]) else { return }
        menu.addItem(MenuAction.item("Rename") { [weak self] in self?.beginRename(row: index) })
        let labels = NSMenu()
        for label in LabelColor.allCases {
            let item = MenuAction.item(label.rawValue.capitalized) { [weak self] in self?.setLabel(label, row: index) }
            item.image = Self.swatch(Theme.NS.label(label))
            item.state = layer.label == label ? .on : .off
            labels.addItem(item)
        }
        let labelItem = NSMenuItem(title: "Label", action: nil, keyEquivalent: "")
        labelItem.submenu = labels
        menu.addItem(labelItem)
        let switches = NSMenu()
        for kind in TimelineSwitch.allCases where kind.applies(to: layer) {
            let ids = targetLayers(for: rows[index])
            let item = MenuAction.item(kind.name) { [weak self] in
                let on = !kind.isOn(layer)
                self?.session.editComposition("\(on ? "Turn On" : "Turn Off") \(kind.name)") { c in for id in ids { c.updateLayer(id) { kind.set(on, on: &$0) } } }
            }
            item.state = kind.isOn(layer) ? .on : .off
            switches.addItem(item)
        }
        let switchesItem = NSMenuItem(title: "Switches", action: nil, keyEquivalent: "")
        switchesItem.submenu = switches
        menu.addItem(switchesItem)
        addAnimateMenu(to: menu, layer: layer)
        menu.addItem(.separator())
        menu.addItem(MainMenu.item(.revealAnimated, "Reveal Properties with Keyframes", shortcut: .some(nil)))
        menu.addItem(MainMenu.item(.revealModified, "Reveal Modified Properties", shortcut: .some(nil)))
        if !layer.effects.isEmpty { menu.addItem(MainMenu.item(.revealEffects, "Reveal Effects", shortcut: .some(nil))) }
        menu.addItem(.separator())
        menu.addItem(MainMenu.item(.addMarker, "Add Layer Marker", shortcut: .some(nil)))
        if case .precomp(let id) = layer.source {
            menu.addItem(MenuAction.item("Open Composition") { [weak self] in self?.session.activateComposition(id) })
        }
    }

    private func addPropertyItems(to menu: NSMenu, row index: Int) {
        let row = rows[index]
        guard let layer = layer(of: row), let property = layer.property(at: row.path), let spec = row.spec else { return }
        if spec.isAnimatable {
            menu.addItem(MenuAction.item(property.isAnimated ? "Remove Animation" : "Animate \(spec.name)") { [weak self] in self?.toggleStopwatch(row: index) })
            if property.isAnimated {
                menu.addItem(MenuAction.item("Add or Remove Keyframe at the Playhead") { [weak self] in self?.navigate(row: index, step: 0) })
                menu.addItem(MenuAction.item("Select All Keyframes") { [weak self] in self?.selectRow(index, flags: []) })
            }
        }
        menu.addItem(MenuAction.item(property.expression == nil ? "Add Expression" : "Remove Expression") { [weak self] in self?.addExpression(row: index) })
        if property.expression != nil {
            let key = GroupKey(layerID: row.layerID, path: row.path)
            let collapsed = outline.collapsedExpressions.contains(key)
            menu.addItem(MenuAction.item(collapsed ? "Show Expression" : "Hide Expression") { [weak self] in
                guard let self else { return }
                if collapsed { self.outline.collapsedExpressions.remove(key) } else { self.outline.collapsedExpressions.insert(key) }
                self.outlineDidChange()
            })
        }
        addSeparateDimensionsItem(to: menu, row: row, layer: layer)
        if !property.isAnimated && property.expression == nil && property.base != spec.defaultValue {
            menu.addItem(.separator())
            menu.addItem(MenuAction.item("Reset") { [weak self] in
                self?.session.editComposition("Reset \(spec.name)") { $0.setValue(spec.defaultValue, of: row.path, layer: layer.id, at: .zero) }
            })
        }
    }
}

extension TimelinePanelView {
    /// Separate Dimensions (After Effects' name) on a Position row, and checked on an X, Y or Z Position
    /// row, where choosing it joins them again. It applies to every selected layer when the row's layer
    /// is selected, else to that layer alone.
    fileprivate func addSeparateDimensionsItem(to menu: NSMenu, row: TimelineRow, layer: Layer) {
        let dimensions: Set<PropertyPath> = [.xPosition, .yPosition, .zPosition]
        guard row.path == .position || dimensions.contains(row.path) else { return }
        let separated = dimensions.contains(row.path)
        let ids: Set<UUID> = shownSelection.layerIDs.contains(layer.id) ? shownSelection.layerIDs : [layer.id]
        menu.addItem(.separator())
        let item = MenuAction.item("Separate Dimensions") { [weak self] in
            self?.session.setPositionSeparated(!separated, layers: ids)
        }
        item.state = separated ? .on : .off
        if layer.switches.isLocked {
            // The menu enables items by their action: with none it shows flat, and the tip says why.
            item.action = nil
            item.toolTip = "The layer is locked."
        }
        menu.addItem(item)
    }
}
