// OWNER: Interface workstream (A1). Context menus on the outline's group rows — an effect (on or off,
// reset, delete), a mask (mode, inverted, delete), a shape item (shown or hidden, delete) and a text
// animator (add a property or a selector, on or off, delete) — and the Animate menu on a text layer,
// which adds an animator with the chosen property, as After Effects' Animate menu does.
import AppKit
import PhasmaCore

extension TimelinePanelView {
    func addGroupItems(to menu: NSMenu, row index: Int) {
        if addSelectorItems(to: menu, row: index) { return }
        let row = rows[index]
        guard let layer = layer(of: row), let control = groupControl(row, layer: layer), let last = row.path.last,
              let id = UUID(uuidString: last) else { return }
        let layerID = layer.id
        switch control {
        case .effectSwitch(let on):
            let toggle = MenuAction.item("Effect Enabled") { [weak self] in self?.toggleGroupEnabled(row: index) }
            toggle.state = on ? .on : .off
            menu.addItem(toggle)
            menu.addItem(MenuAction.item("Reset") { [weak self] in self?.session.resetEffect(id, of: layerID) })
            menu.addItem(.separator())
            menu.addItem(MenuAction.item("Delete Effect") { [weak self] in
                self?.session.editComposition("Delete Effect") { $0.removeEffects([id], from: layerID) }
            })
        case .mask(let mode, let inverted):
            let modes = NSMenu()
            for each in MaskMode.allCases {
                let item = MenuAction.item(Self.maskModeName(each)) { [weak self] in self?.editMask(id, of: layerID, "Mask Mode") { $0.mode = each } }
                item.state = each == mode ? .on : .off
                modes.addItem(item)
            }
            let modesItem = NSMenuItem(title: "Mode", action: nil, keyEquivalent: "")
            modesItem.submenu = modes
            menu.addItem(modesItem)
            let invert = MenuAction.item("Inverted") { [weak self] in self?.editMask(id, of: layerID, "Invert Mask") { $0.isInverted.toggle() } }
            invert.state = inverted ? .on : .off
            menu.addItem(invert)
            menu.addItem(.separator())
            menu.addItem(MenuAction.item("Delete Mask") { [weak self] in
                self?.session.editComposition("Delete Mask") { $0.removeMasks([id], from: layerID) }
            })
        case .enableEye(let on):
            let toggle = MenuAction.item(on ? "Hide" : "Show") { [weak self] in self?.toggleGroupEnabled(row: index) }
            menu.addItem(toggle)
            if row.path.first == "text" {
                addAnimatorItems(to: menu, animator: id, layer: layer)
                addAnimatorSettingItems(to: menu, animator: id, layer: layer)
                menu.addItem(.separator())
                menu.addItem(MenuAction.item("Delete Animator") { [weak self] in
                    self?.editTextData(layerID, "Delete Animator") { $0.animators.removeAll { $0.id == id } }
                })
            } else {
                menu.addItem(.separator())
                menu.addItem(MenuAction.item("Delete") { [weak self] in
                    self?.session.editComposition("Delete Shape") { $0.removeShapeItems([id], layer: layerID) }
                })
            }
        }
    }

    /// Add ▸ (a property the animator doesn't have yet) and Add ▸ Range Selector.
    private func addAnimatorItems(to menu: NSMenu, animator id: UUID, layer: Layer) {
        guard case .text(let data) = layer.source, let animator = data.animators.first(where: { $0.id == id }) else { return }
        let add = NSMenu()
        for spec in TextAnimator.specs where animator.properties[spec.id] == nil {
            add.addItem(MenuAction.item(spec.name) { [weak self] in
                self?.editTextData(layer.id, "Add \(spec.name)") { data in
                    if let i = data.animators.firstIndex(where: { $0.id == id }) { data.animators[i].properties[spec.id] = spec.makeProperty() }
                }
            })
        }
        add.addItem(.separator())
        let selectors = NSMenu()
        for (kind, title) in [(TextSelectorKind.range, "Range"), (TextSelectorKind.sequence, "Sequence"), (TextSelectorKind.wiggly, "Wiggly")] {
            selectors.addItem(MenuAction.item(title) { [weak self] in
                self?.editTextData(layer.id, "Add \(title) Selector") { data in
                    guard let i = data.animators.firstIndex(where: { $0.id == id }) else { return }
                    data.animators[i].selectors.append(EditorSession.newSelector(kind: kind, in: data.animators[i]))
                }
            })
        }
        let selectorItem = NSMenuItem(title: "Selector", action: nil, keyEquivalent: "")
        selectorItem.submenu = selectors
        add.addItem(selectorItem)
        let item = NSMenuItem(title: "Add", action: nil, keyEquivalent: "")
        item.submenu = add
        menu.addItem(item)
    }

    /// Animate ▸ (a property): a new animator on the text layer with that property and a range selector.
    func addAnimateMenu(to menu: NSMenu, layer: Layer) {
        guard case .text = layer.source else { return }
        let animate = NSMenu()
        for spec in TextAnimator.specs {
            animate.addItem(MenuAction.item(spec.name) { [weak self] in
                self?.editTextData(layer.id, "Animate \(spec.name)") { data in
                    data.animators.append(TextAnimator(name: "Animator \(data.animators.count + 1)", properties: [spec.id: spec.makeProperty()]))
                }
                self?.revealTextAnimators(layer.id)
            })
        }
        let item = NSMenuItem(title: "Animate", action: nil, keyEquivalent: "")
        item.submenu = animate
        menu.addItem(item)
        let outline = layer.source.text?.outline == nil ? Command.addTextOutline : .removeTextOutline
        menu.addItem(MainMenu.item(outline, shortcut: .some(nil)))
    }

    private func revealTextAnimators(_ layerID: UUID) {
        var state = outline
        state.expandedLayers.insert(layerID)
        state.expandedGroups.insert(GroupKey(layerID: layerID, path: PropertyPath(["text"])))
        if case .text(let data) = session.composition?.layer(layerID)?.source, let last = data.animators.last {
            state.expandedGroups.insert(GroupKey(layerID: layerID, path: PropertyPath(["text", "animators", last.id.uuidString])))
        }
        outline = state
        outlineDidChange()
    }

    private func editMask(_ id: UUID, of layerID: UUID, _ name: String, _ body: @escaping (inout Mask) -> Void) {
        session.editComposition(name) { c in
            c.updateLayer(layerID) { l in if let i = l.masks.firstIndex(where: { $0.id == id }) { body(&l.masks[i]) } }
        }
    }

    private func editTextData(_ layerID: UUID, _ name: String, _ body: @escaping (inout TextLayerData) -> Void) {
        session.editComposition(name) { c in
            c.updateLayer(layerID) { l in
                guard case .text(var data) = l.source else { return }
                body(&data)
                l.source = .text(data)
            }
        }
    }
}
