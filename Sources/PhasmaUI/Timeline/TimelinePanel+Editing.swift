// OWNER: Timeline workstream. What clicks in the outline do: selection, twirls, switches and menus, the
// stopwatch and keyframe navigator, typed values and renames, pick whips, and drops. Each change to the
// document is one `EditorSession` edit (one undo step) named as After Effects names it.
import AppKit
import PhasmaCore

extension TimelinePanelView {
    // MARK: Selection

    /// Click (only this), ⇧-click (a range of layers, or add a property), ⌘-click (toggle).
    func selectRow(_ index: Int, flags: NSEvent.ModifierFlags) {
        guard rows.indices.contains(index), let composition = shownComposition else { return }
        let row = rows[index]
        var selection = shownSelection
        let toggle = flags.contains(.command), extend = flags.contains(.shift)
        switch row.kind {
        case .layer:
            if toggle {
                if selection.layerIDs.contains(row.layerID) { selection.layerIDs.remove(row.layerID) } else { selection.layerIDs.insert(row.layerID) }
            } else if extend, let anchor = selectionAnchor, let a = composition.layerIndex(anchor), let b = composition.layerIndex(row.layerID) {
                selection.layerIDs = Set(composition.layers[min(a, b)...max(a, b)].map(\.id))
            } else {
                selection = Selection()
                selection.layerIDs = [row.layerID]
            }
            if !extend { selectionAnchor = row.layerID }
            if !toggle && !extend { selection.keyframes = [] }
        case .property, .expression:
            guard let address = address(row) else { return }
            let keys = Set((layer(of: row)?.property(at: row.path)?.keyframes ?? []).map { KeyframeRef(address: address, keyframeID: $0.id) })
            if toggle || extend {
                if selection.properties.contains(address) && toggle {
                    selection.properties.remove(address)
                    selection.keyframes.subtract(keys)
                } else {
                    selection.properties.insert(address)
                    selection.keyframes.formUnion(keys)
                }
                selection.layerIDs.insert(row.layerID)
            } else {
                selection = Selection()
                selection.layerIDs = [row.layerID]
                selection.properties = [address]
                // Clicking a property's name selects its keyframes, as in After Effects.
                selection.keyframes = keys
            }
        case .group:
            let c = row.path.components
            if !(toggle || extend) {
                selection = Selection()
            }
            selection.layerIDs.insert(row.layerID)
            if c.count >= 2, let last = c.last, let id = UUID(uuidString: last) {
                switch c[0] {
                case "effects" where c.count == 2: toggleMember(id, in: &selection.effectIDs, toggle: toggle)
                case "masks" where c.count == 2: toggleMember(id, in: &selection.maskIDs, toggle: toggle)
                case "contents": toggleMember(id, in: &selection.shapeItemIDs, toggle: toggle)
                default: break
                }
            }
        }
        if selection != shownSelection { setSelection(selection) }
        focusedRow = index
        refresh()
    }

    private func toggleMember(_ id: UUID, in set: inout Set<UUID>, toggle: Bool) {
        if toggle, set.contains(id) { set.remove(id) } else { set.insert(id) }
    }

    func selectPropertyRowIfNeeded(_ index: Int) {
        guard let address = address(rows[index]), !shownSelection.properties.contains(address) else { return }
        var selection = shownSelection
        if !selection.layerIDs.contains(rows[index].layerID) { selection = Selection(); selection.layerIDs = [rows[index].layerID] }
        selection.properties = [address]
        setSelection(selection)
        refresh()
    }

    // MARK: Twirls

    /// Opens or closes a layer or group row; ⌘ opens or closes everything beneath it as well.
    func toggleTwirl(row index: Int, recursive: Bool) {
        guard rows.indices.contains(index), let layer = layer(of: rows[index]) else { return }
        let row = rows[index]
        var state = outline
        let opening = !row.isExpanded
        switch row.kind {
        case .layer:
            if opening { state.expandedLayers.insert(layer.id) }
            else {
                state.expandedLayers.remove(layer.id)
                state.reveal[layer.id] = nil
            }
            if recursive {
                let groups = TimelineRowBuilder.allNodes(trees.tree(for: layer)).filter(\.isGroup).map { GroupKey(layerID: layer.id, path: $0.path) }
                if opening { state.expandedGroups.formUnion(groups) } else { state.expandedGroups.subtract(groups) }
            }
        case .group:
            let key = GroupKey(layerID: layer.id, path: row.path)
            if opening { state.expandedGroups.insert(key) } else { state.expandedGroups.remove(key) }
            if recursive {
                let groups = TimelineRowBuilder.allNodes(trees.tree(for: layer)).filter { $0.isGroup && $0.path.hasPrefix(row.path) }
                    .map { GroupKey(layerID: layer.id, path: $0.path) }
                if opening { state.expandedGroups.formUnion(groups) } else { state.expandedGroups.subtract(groups) }
            }
            // Closing a group a reveal opened ends the reveal for that layer.
            if !opening, state.reveal[layer.id] != nil { state.reveal[layer.id] = nil; state.expandedLayers.insert(layer.id) }
        case .property, .expression:
            return
        }
        outline = state
        outlineDidChange()
    }

    // MARK: Layer switches and menus

    /// The layers a layer-row control changes: every selected layer when the row's layer is selected.
    func targetLayers(for row: TimelineRow) -> [UUID] {
        guard let composition = shownComposition else { return [] }
        guard shownSelection.layerIDs.contains(row.layerID) else { return [row.layerID] }
        return composition.layers.map(\.id).filter { shownSelection.layerIDs.contains($0) }
    }

    func togglePreserveTransparency(row index: Int) {
        guard let layer = layer(of: rows[index]) else { return }
        let on = !layer.switches.preservesTransparency
        let ids = targetLayers(for: rows[index])
        session.editComposition("Preserve Transparency") { c in for id in ids { c.updateLayer(id) { $0.switches.preservesTransparency = on } } }
    }

    func showLabelMenu(row index: Int, at point: CGPoint) {
        let menu = NSMenu()
        for label in LabelColor.allCases {
            let item = MenuAction.item(label.rawValue.capitalized) { [weak self] in self?.setLabel(label, row: index) }
            item.image = Self.swatch(Theme.NS.label(label))
            menu.addItem(item)
        }
        popUp(menu, at: point)
    }

    func setLabel(_ label: LabelColor, row index: Int) {
        let ids = targetLayers(for: rows[index])
        session.editComposition("Label") { c in for id in ids { c.updateLayer(id) { $0.label = label } } }
    }

    static func swatch(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            color.setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 2, yRadius: 2).fill()
            return true
        }
    }

    func showBlendModeMenu(row index: Int, at point: CGPoint) {
        guard let layer = layer(of: rows[index]) else { return }
        let menu = NSMenu()
        // After Effects' groups: normal, darken, lighten, contrast, inversion, colour, stencils.
        let groups: [[BlendMode]] = [[.normal], [.darken, .multiply, .colorBurn, .linearBurn, .darkerColor],
                                     [.add, .lighten, .screen, .colorDodge, .lighterColor],
                                     [.overlay, .softLight, .hardLight, .linearLight, .vividLight, .pinLight, .hardMix],
                                     [.difference, .exclusion, .subtract, .divide], [.hue, .saturation, .color, .luminosity],
                                     [.stencilAlpha, .stencilLuma, .silhouetteAlpha, .silhouetteLuma]]
        let ids = targetLayers(for: rows[index])
        for (g, group) in groups.enumerated() {
            if g > 0 { menu.addItem(.separator()) }
            for mode in group {
                let item = MenuAction.item(mode.displayName) { [weak self] in
                    self?.session.editComposition("Blend Mode") { c in for id in ids { c.updateLayer(id) { $0.blendMode = mode } } }
                }
                item.state = layer.blendMode == mode ? .on : .off
                menu.addItem(item)
            }
        }
        popUp(menu, at: point)
    }

    func showMatteMenu(row index: Int, at point: CGPoint) {
        guard let composition = shownComposition, let layer = layer(of: rows[index]) else { return }
        let menu = NSMenu()
        let none = MenuAction.item("No Track Matte") { [weak self] in
            self?.session.editComposition("Track Matte") { $0.setMatte(nil, of: layer.id) }
        }
        none.state = layer.matte == nil ? .on : .off
        menu.addItem(none)
        menu.addItem(.separator())
        for (i, other) in composition.layers.enumerated() where other.id != layer.id {
            let item = MenuAction.item("\(i + 1). \(other.name)") { [weak self] in
                let matte = TrackMatte(layerID: other.id, channel: layer.matte?.channel ?? .alpha, isInverted: layer.matte?.isInverted ?? false)
                self?.session.editComposition("Track Matte") { $0.setMatte(matte, of: layer.id) }
            }
            item.state = layer.matte?.layerID == other.id ? .on : .off
            menu.addItem(item)
        }
        if let matte = layer.matte {
            menu.addItem(.separator())
            for channel in MatteChannel.allCases {
                let item = MenuAction.item(channel == .alpha ? "Alpha Matte" : "Luma Matte") { [weak self] in
                    var changed = matte
                    changed.channel = channel
                    self?.session.editComposition("Track Matte") { $0.setMatte(changed, of: layer.id) }
                }
                item.state = matte.channel == channel ? .on : .off
                menu.addItem(item)
            }
            let invert = MenuAction.item("Inverted") { [weak self] in
                var changed = matte
                changed.isInverted.toggle()
                self?.session.editComposition("Track Matte") { $0.setMatte(changed, of: layer.id) }
            }
            invert.state = matte.isInverted ? .on : .off
            menu.addItem(invert)
        }
        popUp(menu, at: point)
    }

    func showParentMenu(row index: Int, at point: CGPoint) {
        guard let composition = shownComposition, let layer = layer(of: rows[index]) else { return }
        let ids = Set(targetLayers(for: rows[index]))
        let menu = NSMenu()
        let none = MenuAction.item("None") { [weak self] in self?.setParent(nil, of: ids) }
        none.state = layer.parentID == nil ? .on : .off
        menu.addItem(none)
        menu.addItem(.separator())
        for (i, other) in composition.layers.enumerated() {
            let item = MenuAction.item("\(i + 1). \(other.name)") { [weak self] in self?.setParent(other.id, of: ids) }
            if ids.contains(other.id) || ids.contains(where: { composition.parentingWouldCycle(child: $0, parent: other.id) }) {
                item.isEnabled = false
                item.toolTip = ids.contains(other.id) ? "A layer can't be its own parent." : "“\(other.name)” is already a child of this layer."
                item.action = nil
            }
            item.state = layer.parentID == other.id ? .on : .off
            menu.addItem(item)
        }
        menu.autoenablesItems = false
        popUp(menu, at: point)
    }

    /// Parents layers, keeping each where it is at the playhead.
    func setParent(_ parentID: UUID?, of ids: Set<UUID>) {
        let time = currentTime
        var refused = false
        session.editComposition("Parent") { refused = !$0.setParent(parentID, of: ids, at: time) }
        if refused { session.statusMessage = "That parent would make a loop: a layer can't be its own ancestor." }
    }

    func toggleGroupEnabled(row index: Int) {
        let row = rows[index]
        guard let layer = layer(of: row), let control = groupControl(row, layer: layer), let last = row.path.last, let id = UUID(uuidString: last) else { return }
        switch control {
        case .effectSwitch(let on):
            session.editComposition(on ? "Turn Off Effect" : "Turn On Effect") { c in
                c.updateLayer(layer.id) { l in if let i = l.effects.firstIndex(where: { $0.id == id }) { l.effects[i].isEnabled = !on } }
            }
        case .enableEye(let on):
            session.editComposition(on ? "Hide" : "Show") { c in
                c.updateLayer(layer.id) { l in
                    switch l.source {
                    case .shape(var data):
                        _ = Self.updateShapeItem(id, in: &data.contents) { $0.isEnabled = !on }
                        l.source = .shape(data)
                    case .text(var data):
                        if let i = data.animators.firstIndex(where: { $0.id == id }) { data.animators[i].isEnabled = !on }
                        l.source = .text(data)
                    default: break
                    }
                }
            }
        case .mask:
            break
        }
    }

    static func updateShapeItem(_ id: UUID, in items: inout [ShapeItem], _ body: (inout ShapeItem) -> Void) -> Bool {
        for i in items.indices {
            if items[i].id == id { body(&items[i]); return true }
            if updateShapeItem(id, in: &items[i].items, body) { return true }
        }
        return false
    }

    func showMaskModeMenu(row index: Int, at point: CGPoint) {
        let row = rows[index]
        guard let layer = layer(of: row), let last = row.path.last, let id = UUID(uuidString: last), let mask = layer.masks.first(where: { $0.id == id }) else { return }
        let menu = NSMenu()
        for mode in MaskMode.allCases {
            let item = MenuAction.item(Self.maskModeName(mode)) { [weak self] in
                self?.session.editComposition("Mask Mode") { c in
                    c.updateLayer(layer.id) { l in if let i = l.masks.firstIndex(where: { $0.id == id }) { l.masks[i].mode = mode } }
                }
            }
            item.state = mask.mode == mode ? .on : .off
            menu.addItem(item)
        }
        popUp(menu, at: point)
    }

    func toggleMaskInverted(row index: Int) {
        let row = rows[index]
        guard let layer = layer(of: row), let last = row.path.last, let id = UUID(uuidString: last) else { return }
        session.editComposition("Invert Mask") { c in
            c.updateLayer(layer.id) { l in if let i = l.masks.firstIndex(where: { $0.id == id }) { l.masks[i].isInverted.toggle() } }
        }
    }

    func popUp(_ menu: NSMenu, at point: CGPoint) {
        if let menuPresenter { menuPresenter(menu, point); return }
        menu.popUp(positioning: nil, at: NSPoint(x: point.x, y: point.y + canvasTop), in: self)
    }

    // MARK: Stopwatch, navigator, expressions

    func toggleStopwatch(row index: Int) {
        let row = rows[index]
        guard let layer = layer(of: row), let property = layer.property(at: row.path), let spec = row.spec else { return }
        if layer.switches.isLocked { refuseLocked(row); return }
        let animate = !property.isAnimated
        let time = currentTime
        session.editComposition(animate ? "Add Keyframe" : "Remove Animation of \(spec.name)") {
            $0.setAnimated(animate, of: row.path, layer: layer.id, at: time)
        }
    }

    /// ◀ jumps to the previous key, ◆ adds or removes the key at the playhead, ▶ jumps to the next key.
    func navigate(row index: Int, step: Int) {
        let row = rows[index]
        guard let layer = layer(of: row), let property = layer.property(at: row.path) else { return }
        let time = currentTime
        let local = layer.layerTime(at: rate.floor(time))
        switch step {
        case -1:
            if let key = property.keyframes.last(where: { $0.time < local }) { session.preview.seek(to: layer.startTime + key.time) }
        case 1:
            if let key = property.keyframes.first(where: { $0.time > local }) { session.preview.seek(to: layer.startTime + key.time) }
        default:
            if layer.switches.isLocked { refuseLocked(row); return }
            if let key = property.keyframe(at: local) {
                session.editComposition("Remove Keyframe") { $0.removeKeyframes([KeyframeLocator(layerID: layer.id, path: row.path, keyframeID: key.id)]) }
            } else {
                session.editComposition("Add Keyframe") { $0.addKeyframe(at: time, to: row.path, layer: layer.id) }
            }
        }
    }

    /// ⌥-click a stopwatch: adds an expression (and opens its editor), or removes the one there.
    func addExpression(row index: Int) {
        let row = rows[index]
        guard let layer = layer(of: row), let property = layer.property(at: row.path) else { return }
        if property.expression != nil {
            session.editComposition("Remove Expression") { $0.setExpression(nil, on: row.path, layer: layer.id) }
            return
        }
        session.editComposition("Add Expression") { $0.setExpression(ExpressionSource(Self.expressionReference(to: row.path, layerName: nil, in: layer)), on: row.path, layer: layer.id) }
        outline.collapsedExpressions.remove(GroupKey(layerID: layer.id, path: row.path))
        refresh()
        if let expressionRow = rows.firstIndex(where: { $0.kind == .expression && $0.layerID == layer.id && $0.path == row.path }) {
            beginExpressionEdit(row: expressionRow)
        }
    }

    func toggleExpressionEnabled(row index: Int) {
        let row = rows[index]
        guard let layer = layer(of: row), var expression = layer.property(at: row.path)?.expression else { return }
        expression.isEnabled.toggle()
        let changed = expression
        session.editComposition(changed.isEnabled ? "Enable Expression" : "Disable Expression") { $0.setExpression(changed, on: row.path, layer: layer.id) }
    }

    /// The reference After Effects writes for a property of another layer:
    /// `thisComp.layer("Name").transform.position`. With no layer name, `value`.
    static func expressionReference(to path: PropertyPath, layerName: String?, in layer: Layer) -> String {
        let prefix = layerName.map { "thisComp.layer(\"\($0.replacingOccurrences(of: "\"", with: "\\\""))\")" }
        let c = path.components
        var suffix: String
        switch c.first {
        case "transform" where c.count == 2: suffix = "transform.\(c[1])"
        case "effects" where c.count == 3:
            let name = layer.effects.first { $0.id.uuidString == c[1] }.map { $0.name.isEmpty ? (EffectCatalog.descriptor(for: $0.typeID)?.name ?? $0.typeID) : $0.name } ?? c[1]
            suffix = "effect(\"\(name)\")(\"\(c[2])\")"
        case "masks" where c.count == 3:
            let name = layer.masks.first { $0.id.uuidString == c[1] }?.name ?? c[1]
            let property = ["path": "maskPath", "feather": "maskFeather", "opacity": "maskOpacity", "expansion": "maskExpansion"][c[2]] ?? c[2]
            suffix = "mask(\"\(name)\").\(property)"
        case "audio": suffix = "audio.audioLevels"
        case "timeRemap": suffix = "timeRemap"
        case "text" where c.count == 2: suffix = "text.sourceText"
        case "camera" where c.count == 2: suffix = "cameraOption.\(c[1])"
        default: suffix = c.joined(separator: ".")
        }
        // A new expression on its own property starts as `value`: the property's keyframed value.
        guard let prefix else { return "value" }
        return "\(prefix).\(suffix)"
    }

    func beginExpressionEdit(row index: Int) {
        let row = rows[index]
        guard let layer = layer(of: row), let expression = layer.property(at: row.path)?.expression else { return }
        let id = row.id
        fieldEditor.begin(.init(row: id, part: .expression), text: expression.text, multiline: true, frame: { [weak self] in
            guard let self, let i = self.rows.firstIndex(where: { $0.id == id }), self.metrics.visibleRows.contains(i) else { return nil }
            let rect = self.expressionTextRect(self.metrics.rowRect(i, width: self.timeWidth))
            return CGRect(x: rect.minX + self.timeFrame.minX, y: rect.minY + self.canvasTop, width: rect.width, height: max(rect.height, 44))
        }, commit: { [weak self] text in
            guard let self else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let source = trimmed.isEmpty ? nil : ExpressionSource(text, isEnabled: expression.isEnabled)
            self.session.editComposition(source == nil ? "Remove Expression" : "Edit Expression") { $0.setExpression(source, on: row.path, layer: layer.id) }
        })
    }

    /// ⌘-click a key: linear → auto-Bézier → hold → linear.
    func cycleInterpolation(_ ref: KeyframeRef) {
        guard let layer = shownComposition?.layer(ref.address.layerID), let key = layer.property(at: ref.address.path)?.keyframe(id: ref.keyframeID) else { return }
        let locator = [KeyframeLocator(layerID: ref.address.layerID, path: ref.address.path, keyframeID: ref.keyframeID)]
        if key.interpolationOut == .hold {
            session.editComposition("Linear Keyframe") { $0.applyEase(.linear, to: locator) }
        } else if key.interpolationIn == .linear && key.interpolationOut == .linear {
            session.editComposition("Auto Bézier Keyframe") { $0.applyEase(.autoBezier, to: locator) }
        } else {
            session.editComposition("Hold Keyframe") { $0.applyEase(.hold, to: locator) }
        }
    }

    // MARK: Values

    func pickColor(row index: Int) {
        let row = rows[index]
        guard let layer = layer(of: row), let color = layer.property(at: row.path)?.value(at: layer.layerTime(at: currentTime)).color else { return }
        colorTarget = (layer.id, row.path)
        let panel = NSColorPanel.shared
        panel.isContinuous = false
        panel.showsAlpha = true
        panel.color = NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: color.alpha)
        panel.setTarget(self)
        panel.setAction(#selector(colorPanelChanged(_:)))
        panel.orderFront(nil)
    }

    @objc func colorPanelChanged(_ sender: NSColorPanel) {
        guard let (layerID, path) = colorTarget, let srgb = sender.color.usingColorSpace(.sRGB) else { return }
        let value = PropertyValue.color(RGBAColor(red: Double(srgb.redComponent), green: Double(srgb.greenComponent), blue: Double(srgb.blueComponent),
                                                  alpha: Double(srgb.alphaComponent)))
        let name = shownComposition?.layer(layerID)?.spec(at: path)?.name ?? "Color"
        session.setValue(value, of: path, layer: layerID, actionName: "Change \(name)")
    }

    func toggleBoolValue(row index: Int) {
        if handlePathOptionClick(row: index, at: .zero) || handleTextSettingClick(row: index, at: .zero) { return }
        let row = rows[index]
        guard let composition = shownComposition, let layer = layer(of: row),
              let on = layer.property(at: row.path)?.value(at: layer.layerTime(at: currentTime)).bool else { return }
        let targets = scrubTargets(row: row, in: composition).map(\.layerID)
        let time = currentTime
        session.editComposition("Change \(row.spec?.name ?? "Value")") { c in for id in targets { c.setValue(.bool(!on), of: row.path, layer: id, at: time) } }
    }

    func showValueMenu(row index: Int, at point: CGPoint) {
        if handlePathOptionClick(row: index, at: point) || handleTextSettingClick(row: index, at: point) { return }
        let row = rows[index]
        guard let composition = shownComposition, let layer = layer(of: row), let spec = row.spec,
              let current = layer.property(at: row.path)?.value(at: layer.layerTime(at: currentTime)) else { return }
        let targets = scrubTargets(row: row, in: composition).map(\.layerID)
        let time = currentTime
        let menu = NSMenu()
        func set(_ value: PropertyValue) {
            session.editComposition("Change \(spec.name)") { c in for id in targets { c.setValue(value, of: row.path, layer: id, at: time) } }
        }
        if spec.kind == .choice {
            for (i, choice) in spec.choices.enumerated() {
                let item = MenuAction.item(choice) { set(.choice(i)) }
                item.state = current.choice == i ? .on : .off
                menu.addItem(item)
            }
        } else if spec.kind == .layer {
            let none = MenuAction.item("None") { set(.layer(nil)) }
            none.state = current.layerID == nil ? .on : .off
            menu.addItem(none)
            for (i, other) in composition.layers.enumerated() {
                let item = MenuAction.item("\(i + 1). \(other.name)") { set(.layer(other.id)) }
                item.state = current.layerID == other.id ? .on : .off
                menu.addItem(item)
            }
        }
        popUp(menu, at: point)
    }

    /// Return on a focused property row: types into a number, opens a menu, flips a switch or opens
    /// the colour panel, so every row's value can be changed from the keyboard.
    func activateValue(row index: Int) {
        guard rows.indices.contains(index), let spec = rows[index].spec else { return }
        switch spec.kind {
        case .choice, .layer:
            let rect = metrics.rowRect(index, width: outlineFrame.width)
            let field = ValueFieldLayout.fields(spec: spec, row: rect, columns: columns).first?.rect ?? rect
            showValueMenu(row: index, at: CGPoint(x: field.minX, y: field.maxY))
        case .bool: toggleBoolValue(row: index)
        case .color: pickColor(row: index)
        default: beginValueEdit(row: index, dimension: 0)
        }
    }

    /// Opens the number field `dimension` of row `index` for typing.
    func beginValueEdit(row index: Int, dimension: Int) {
        guard rows.indices.contains(index), let spec = rows[index].spec, let layer = layer(of: rows[index]),
              let value = storedValue(rows[index].path, in: layer) ?? layer.property(at: rows[index].path)?.value(at: layer.layerTime(at: currentTime)),
              let components = value.components else { return }
        if TextSettingID.isSetting(rows[index].path), let problem = TextSettings.problem(setting: rows[index].path, in: layer) {
            session.statusMessage = problem
            return
        }
        let row = rows[index]
        let id = row.id
        let text = ValueFormat.format(components[min(dimension, components.count - 1)], spec: spec, rate: rate)
        scrollToReveal(row: index)
        fieldEditor.begin(.init(row: id, part: .value(dimension)), text: text, frame: { [weak self] in
            guard let self, let i = self.rows.firstIndex(where: { $0.id == id }), self.metrics.visibleRows.contains(i),
                  let field = ValueFieldLayout.fields(spec: spec, row: self.metrics.rowRect(i, width: self.outlineFrame.width), columns: self.columns)
                    .first(where: { $0.kind == .number(dimension: dimension) }) else { return nil }
            return CGRect(x: field.rect.minX - 2, y: field.rect.minY + self.canvasTop - 1, width: field.rect.width + 18, height: field.rect.height + 2)
        }, commit: { [weak self] text in self?.applyTypedValue(text, row: row, dimension: dimension) })
    }

    /// A typed number: set on every selected layer with the property (scale's chain keeps proportions).
    func applyTypedValue(_ text: String, row: TimelineRow, dimension: Int) {
        guard let spec = row.spec, let composition = shownComposition else { return }
        guard let number = ValueFormat.parse(text, spec: spec, rate: rate) else {
            session.statusMessage = "“\(text)” isn't a number."
            return
        }
        if TextSettingID.isSetting(row.path) {
            session.setTextSetting(.number(number), of: row.path, layers: settingTargets(row))
            return
        }
        let linked = spec.id == "scale" && !unlinkedScales.contains(GroupKey(layerID: row.layerID, path: row.path))
        let targets = scrubTargets(row: row, in: composition)
        let time = currentTime
        session.editComposition("Change \(spec.name)") { c in
            for target in targets {
                guard var components = target.value.components else { continue }
                let d = min(dimension, components.count - 1)
                let before = components[d]
                components[d] = ValueFormat.clamp(number, spec: spec)
                if linked, before != 0 {
                    let ratio = components[d] / before
                    for i in components.indices where i != d { components[i] = ValueFormat.clamp(components[i] * ratio, spec: spec) }
                }
                if let value = PropertyValue.fromComponents(components, kind: target.value.kind) { c.setValue(value, of: row.path, layer: target.layerID, at: time) }
            }
        }
    }

    /// Tab: the next number field (the next dimension, then the next property row); ⇧Tab goes back.
    func advanceField(from target: TimelineFieldEditor.Target, backward: Bool) {
        guard case .value(let dimension) = target.part, let id = target.row, let index = rows.firstIndex(where: { $0.id == id }) else {
            if target.part == .name, let id = target.row, let index = rows.firstIndex(where: { $0.id == id }) {
                let step = backward ? -1 : 1
                var next = index + step
                while rows.indices.contains(next), rows[next].kind != .layer { next += step }
                if rows.indices.contains(next) { beginRename(row: next) }
            }
            return
        }
        let dims = rows[index].spec?.kind.dimensions ?? 1
        if !backward, dimension + 1 < dims { beginValueEdit(row: index, dimension: dimension + 1); return }
        if backward, dimension > 0 { beginValueEdit(row: index, dimension: dimension - 1); return }
        var next = index + (backward ? -1 : 1)
        while rows.indices.contains(next) {
            if rows[next].kind == .property, let spec = rows[next].spec, [.number, .vec2, .vec3].contains(spec.kind) {
                beginValueEdit(row: next, dimension: backward ? spec.kind.dimensions - 1 : 0)
                return
            }
            next += backward ? -1 : 1
        }
    }

    // MARK: Names and times

    func beginRename(row index: Int) {
        guard rows.indices.contains(index), rows[index].kind == .layer, let layer = layer(of: rows[index]) else { return }
        let id = rows[index].id
        scrollToReveal(row: index)
        fieldEditor.begin(.init(row: id, part: .name), text: layer.name, frame: { [weak self] in
            guard let self, let i = self.rows.firstIndex(where: { $0.id == id }), self.metrics.visibleRows.contains(i) else { return nil }
            let span = self.metrics.rowSpan(i)
            return CGRect(x: OutlineColumns.nameX, y: span.top + self.canvasTop + 3, width: self.columns.nameWidth, height: span.bottom - span.top - 6)
        }, commit: { [weak self] text in
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name != layer.name else { return }
            self?.session.editComposition("Rename Layer") { $0.updateLayer(layer.id) { $0.name = name } }
        })
    }

    func beginMarkerRename(_ id: UUID) {
        guard let marker = shownComposition?.markers.first(where: { $0.id == id }) else { return }
        fieldEditor.begin(.init(row: nil, part: .marker(id)), text: marker.comment, frame: { [weak self] in
            guard let self, let marker = self.shownComposition?.markers.first(where: { $0.id == id }) else { return nil }
            return CGRect(x: self.timeFrame.minX + self.metrics.x(for: marker.time) + 4, y: self.canvasTop + self.markerBand.minY - 4, width: 160, height: 22)
        }, commit: { [weak self] text in
            self?.session.editComposition("Rename Marker") { c in if let i = c.markers.firstIndex(where: { $0.id == id }) { c.markers[i].comment = text } }
        })
    }

    func parseTime(_ text: String) -> MediaTime? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if !trimmed.contains(":"), !trimmed.contains(";"), let frames = Int(trimmed) { return rate.time(ofFrame: frames) }
        return Timecode.frameIndex(from: trimmed, rate: rate).map { rate.time(ofFrame: $0) }
    }

    /// The In, Out and Duration columns: In moves the layer, Out moves it so that frame is its last,
    /// Duration trims its out point.
    func beginTimingEdit(row index: Int, column: Int) {
        guard let layer = layer(of: rows[index]) else { return }
        if column == 3 {
            // The Stretch column opens Layer ▸ Time ▸ Time Stretch for the layer (through the menu's
            // command, so it validates as the menu does).
            if !shownSelection.layerIDs.contains(layer.id) { selectRow(index, flags: []) }
            NSApp.sendAction(Command.timeStretch.selector, to: nil, from: self)
            return
        }
        guard column < 3 else { return }
        let id = rows[index].id
        let text: String = switch column {
        case 0: timeText(layer.inPoint)
        case 1: timeText(layer.outPoint - rate.frameDuration)
        default: timeText(layer.outPoint - layer.inPoint)
        }
        fieldEditor.begin(.init(row: id, part: .timing(column)), text: text, frame: { [weak self] in
            guard let self, let i = self.rows.firstIndex(where: { $0.id == id }), self.metrics.visibleRows.contains(i),
                  self.columns.timingRanges.count > column else { return nil }
            let range = self.columns.timingRanges[column], span = self.metrics.rowSpan(i)
            return CGRect(x: range.lowerBound, y: span.top + self.canvasTop + 3, width: range.upperBound - range.lowerBound + 12, height: span.bottom - span.top - 6)
        }, commit: { [weak self] text in
            guard let self else { return }
            guard let time = self.parseTime(text) else { self.session.statusMessage = "“\(text)” isn't a time."; return }
            self.session.editComposition(column == 2 ? "Trim Out Point" : "Move Layer") { c in
                switch column {
                case 0: c.setInPoint(time, of: [layer.id], trimming: false)
                // The Out column shows the last frame; the model's out point is that frame's end.
                case 1: c.setOutPoint(time + c.frameRate.frameDuration, of: [layer.id], trimming: false)
                default: c.trimLayer(layer.id, outPoint: layer.inPoint + max(time, self.rate.frameDuration))
                }
            }
        })
    }

    /// Clicking the time readout: type a time to go to.
    func beginGoToTime() {
        guard shownComposition != nil else { return }
        fieldEditor.begin(.init(row: nil, part: .goToTime), text: toolbar.timeReadout.stringValue, frame: { [weak self] in
            guard let self else { return nil }
            return self.toolbar.timeReadout.frame.insetBy(dx: -4, dy: -3)
        }, commit: { [weak self] text in
            guard let self, let time = self.parseTime(text) else { return }
            self.session.preview.seek(to: time)
        })
    }

    // MARK: Toolbar

    func setSearch(_ text: String) {
        guard outline.search != text else { return }
        outline.search = text
        scrollY = 0
        outlineDidChange()
    }

    func toggleHideShyLayers() {
        guard let composition = shownComposition else { return }
        session.editComposition(composition.hidesShyLayers ? "Show Shy Layers" : "Hide Shy Layers") { $0.hidesShyLayers.toggle() }
    }

    func toggleCompositionMotionBlur() {
        guard let composition = shownComposition else { return }
        session.editComposition(composition.motionBlurEnabled ? "Disable Motion Blur" : "Enable Motion Blur") { $0.motionBlurEnabled.toggle() }
    }

    // MARK: Pick whips

    private func pickWhipTarget(_ kind: PickWhipKind, from index: Int, at point: CGPoint) -> (row: Int?, valid: Bool, reason: String?) {
        guard let composition = shownComposition, case .outline(let p) = region(point), let target = metrics.row(atY: p.y) else { return (nil, false, nil) }
        let source = rows[index], over = rows[target]
        switch kind {
        case .parent:
            if over.layerID == source.layerID { return (target, false, "A layer can't be its own parent.") }
            if composition.parentingWouldCycle(child: source.layerID, parent: over.layerID) {
                return (target, false, "“\(composition.layer(over.layerID)?.name ?? "")” is already a child of this layer.")
            }
            return (target, true, nil)
        case .matte:
            if over.layerID == source.layerID { return (target, false, "A layer can't be its own track matte.") }
            return (target, true, nil)
        case .expression:
            if over.kind == .property || over.kind == .layer {
                if over.kind == .property && over.layerID == source.layerID && over.path == source.path { return (target, false, "An expression can't refer to its own property.") }
                return (target, true, nil)
            }
            return (target, false, "Drop the pick whip on a property or a layer.")
        }
    }

    func updatePickWhip(_ kind: PickWhipKind, row index: Int, from: CGPoint, to point: CGPoint) {
        let target = pickWhipTarget(kind, from: index, at: point)
        overlay.pickWhip = .init(from: from, to: CGPoint(x: min(point.x, outlineFrame.maxX), y: point.y), targetRow: target.row, isValid: target.valid)
    }

    func finishPickWhip(_ kind: PickWhipKind, row index: Int, at point: CGPoint) {
        let target = pickWhipTarget(kind, from: index, at: point)
        guard let targetRow = target.row else { return }
        guard target.valid else {
            if let reason = target.reason { session.statusMessage = reason }
            return
        }
        let source = rows[index], over = rows[targetRow]
        switch kind {
        case .parent:
            setParent(over.layerID, of: Set(targetLayers(for: source)))
        case .matte:
            session.editComposition("Track Matte") { $0.setMatte(TrackMatte(layerID: over.layerID), of: source.layerID) }
        case .expression:
            guard let composition = shownComposition, let targetLayer = composition.layer(over.layerID) else { return }
            let sameLayer = over.layerID == source.layerID
            let reference: String
            if over.kind == .layer {
                // A layer itself: by name when the name picks exactly this layer, else by its number.
                let unique = composition.layers.filter { $0.name == targetLayer.name }.count == 1
                let index = (composition.layers.firstIndex { $0.id == targetLayer.id } ?? 0) + 1
                reference = unique ? "thisComp.layer(\(ExpressionReference.literal(targetLayer.name)))" : "thisComp.layer(\(index))"
            } else if let written = session.expressionReference(to: over.path, of: over.layerID, from: source.layerID) {
                // The session's writer escapes names and falls back to indices when a name repeats.
                reference = written
            } else {
                let path = Self.expressionReference(to: over.path, layerName: sameLayer ? nil : targetLayer.name, in: targetLayer)
                reference = sameLayer ? Self.ownReference(over.path, in: targetLayer) : path
            }
            session.editComposition("Edit Expression") { c in
                let enabled = c.layer(source.layerID)?.property(at: source.path)?.expression?.isEnabled ?? true
                c.setExpression(ExpressionSource(reference, isEnabled: enabled), on: source.path, layer: source.layerID)
            }
        }
    }

    /// A reference to a property of the expression's own layer (no `thisComp.layer(…)` prefix).
    static func ownReference(_ path: PropertyPath, in layer: Layer) -> String {
        let full = expressionReference(to: path, layerName: "", in: layer)
        return full.replacingOccurrences(of: "thisComp.layer(\"\").", with: "")
    }

    // MARK: Drops (footage from the Project panel or Finder)

    /// The layer whose row (or any of its property rows) is under `point`, for effects and presets.
    func dropTargetLayer(at point: CGPoint) -> (row: Int, layerID: UUID)? {
        guard let index = metrics.row(atY: point.y), rows.indices.contains(index) else { return nil }
        let layerID = rows[index].layerID
        guard let layerRow = rows.firstIndex(where: { $0.kind == .layer && $0.layerID == layerID }) else { return nil }
        return (layerRow, layerID)
    }

    /// A drag over the timeline (the app's one vocabulary, `PhasmaPasteboard`): footage, compositions and
    /// Finder files make layers where the insertion line shows; effects and presets apply to the layer
    /// under the pointer.
    func dropUpdated(_ pasteboard: NSPasteboard, at point: CGPoint) -> NSDragOperation {
        let contents = PhasmaPasteboard.contents(of: pasteboard)
        if contents.appliesToLayer {
            overlay.insertionY = nil
            overlay.dropTargetRow = dropTargetLayer(at: point)?.row
            return overlay.dropTargetRow == nil ? [] : .copy
        }
        guard contents.makesLayers || !contents.files.isEmpty else { return [] }
        overlay.dropTargetRow = nil
        let index = layerInsertionRow(atY: point.y)
        let top = index < rows.count ? metrics.rowSpan(index).top : metrics.rowsTop + metrics.contentHeight - scrollY
        overlay.insertionY = min(max(top, metrics.rowsTop), metrics.rowsTop + metrics.rowsHeight)
        return .copy
    }

    func dropEnded() {
        overlay.insertionY = nil
        overlay.dropTargetRow = nil
    }

    func performDrop(_ pasteboard: NSPasteboard, at point: CGPoint) -> Bool {
        defer { dropEnded() }
        let contents = PhasmaPasteboard.contents(of: pasteboard)
        if contents.appliesToLayer {
            guard let target = dropTargetLayer(at: point) else { return false }
            for effect in contents.effects { session.applyEffect(effect, to: [target.layerID]) }
            for preset in contents.presets { session.applyAnimationPreset(preset, to: [target.layerID]) }
            return true
        }
        let stack = stackIndex(beforeRow: layerInsertionRow(atY: point.y), moving: [])
        let time: MediaTime
        if case .time(let p) = region(point) { time = rate.round(max(metrics.time(atX: p.x), .zero)) } else { time = rate.floor(currentTime) }
        let items = contents.assets + contents.compositions
        if !items.isEmpty { addItems(items, at: time, stackIndex: stack); return true }
        guard !contents.files.isEmpty else { return false }
        let files = contents.files
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Movies, stills, Lottie and SVG alike: each becomes a layer where it was dropped.
            let sources = await self.session.importLayerSources(files)
            self.addItems(sources, at: time, stackIndex: stack)
        }
        return true
    }

    /// Adds footage and compositions as layers starting at `time`, inserted at `stackIndex` (0 = top),
    /// as one step, and selects them.
    func addItems(_ ids: [UUID], at time: MediaTime, stackIndex: Int) {
        guard shownComposition != nil else { session.addToComposition(ids, at: time); return }
        let added = session.addItemsAsLayers(ids, at: time, index: stackIndex)
        if !added.isEmpty {
            var selection = Selection()
            selection.layerIDs = Set(added)
            setSelection(selection)
        }
    }

    // MARK: Accessibility

    func accessibilityLabel(for index: Int) -> String {
        let row = rows[index]
        switch row.kind {
        case .layer:
            let layer = self.layer(of: row)
            return "Layer \(row.layerIndex + 1), \(row.name)\(layer.map { ", \($0.source.kindName)" } ?? "")"
        case .group:
            if let layer = layer(of: row), let found = selector(of: row, layer: layer) {
                let kind = Self.kindName(found.selector.kindID)
                let name = found.selector.name.hasPrefix(kind) ? row.name : "\(row.name), \(kind)"
                return found.selector.isSupported ? name : "\(name), dimmed. \(TextAnimationReason.unsupportedSelector)"
            }
            return row.name
        case .property:
            guard let spec = row.spec, let layer = layer(of: row),
                  let value = storedValue(row.path, in: layer) ?? layer.property(at: row.path)?.value(at: layer.layerTime(at: currentTime)) else { return row.name }
            let text = value.components.map { $0.map { ValueFormat.format($0, spec: spec, rate: rate) }.joined(separator: ", ") }
                ?? ValueFormat.summary(value, spec: spec, layers: shownComposition?.layers ?? [])
            return "\(row.name), \(text)"
        case .expression: return row.name
        }
    }
}

/// A menu item that runs a closure (menus here are built per click, so the closure lives with the item).
@MainActor
final class MenuAction: NSObject {
    private let action: () -> Void
    private init(_ action: @escaping () -> Void) { self.action = action }
    @objc private func run() { action() }

    static func item(_ title: String, key: String = "", _ action: @escaping () -> Void) -> NSMenuItem {
        let target = MenuAction(action)
        let item = NSMenuItem(title: title, action: #selector(run), keyEquivalent: key)
        item.target = target
        item.representedObject = target
        return item
    }
}
