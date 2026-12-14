// OWNER: Shell workstream (W8). The effect-controls row model from specs (every `ValueKind`), the
// parameter editor (scrubs and typed values across a multi-selection), the menu bar's structure and
// validation, and the workspace layout's geometry and persistence.
import AppKit
import SwiftUI
import Foundation
import Testing
import PhasmaCore
import PhasmaEngine
@testable import PhasmaUI

@MainActor
@Suite struct EffectControlsModelTests {
    @Test func everyValueKindGetsAControl() {
        let cases: [(PropertySpec, ParameterControl)] = [
            (.number("a", "A", default: 0, min: 0, max: 100), .slider(0...100)),
            (.number("b", "B", default: 0), .number),
            (.number("c", "C", default: 0, unit: .degrees), .angle),
            (.vec2("center", "Center", default: .zero, unit: .pixels), .point(dimensions: 2)),
            (.vec3("p", "P", default: .zero, spatial: true), .point(dimensions: 3)),
            (.vec2("scale", "Scale", default: Vec2(100, 100), unit: .percent), .vector(dimensions: 2)),
            (.color("k", "K", default: .white), .color),
            (.toggle("t", "T", default: false), .checkbox),
            (.choice("m", "M", ["One", "Two"]), .popup(["One", "Two"])),
            (PropertySpec(id: "s", name: "S", kind: .string, defaultValue: .string("")), .text),
            (.path("path", "Path"), .pathInViewer),
            (PropertySpec(id: "x", name: "X", kind: .text, defaultValue: .text(TextDocument())), .sourceText),
            (.gradient("g", "G"), .gradient),
            (PropertySpec(id: "c", name: "C", kind: .curve, defaultValue: .curve([])), .curve),
            (.layer("l", "L"), .layerPicker),
        ]
        for (spec, control) in cases { #expect(ParameterControl(spec) == control, "\(spec.kind)") }
        // Every kind is covered.
        #expect(Set(cases.map(\.0.kind)) == Set(ValueKind.allCases))
        #expect(ParameterControl(.number("a", "A", default: 0, min: 0, max: 100)).scrubs && !ParameterControl.color.scrubs)
    }

    @Test func sectionsGroupRowsAndMatchOtherLayers() {
        EffectCatalog.register([DemoProject.probeDescriptor])
        var lead = Layer.solid(color: .white, in: Composition())
        var other = Layer.solid(color: .white, in: Composition())
        var third = Layer.solid(color: .white, in: Composition())
        lead.effects = [DemoProject.probeDescriptor.makeInstance(), EffectInstance(typeID: "channel.invert", name: "Invert")]
        other.effects = [DemoProject.probeDescriptor.makeInstance()]
        third.effects = [EffectInstance(typeID: "channel.invert")]
        let sections = EffectControlsModel.sections(lead: lead, others: [other, third])
        #expect(sections.count == 2)
        #expect(sections[0].layerIDs == [lead.id, other.id] && sections[1].layerIDs == [lead.id])
        #expect(sections[0].groupedRows.map(\.group) == [nil, "Look", "Curves"])
        #expect(sections[0].rows.count == DemoProject.probeDescriptor.parameters.count)
        let path = sections[0].rows[0].path
        #expect(EffectControlsModel.matchingPath(path, lead: lead, in: other) == PropertyPath(["effects", other.effects[0].id.uuidString, "amount"]))
        #expect(EffectControlsModel.matchingPath(path, lead: lead, in: third) == nil)
        let unknown = { var l = lead; l.effects = [EffectInstance(typeID: "from.the.future")]; return l }()
        #expect(EffectControlsModel.sections(lead: unknown).first?.isKnown == false)
    }

    @Test func scrubsAreOneUndoStepAndRelativePerLayer() throws {
        let session = try makeSession(layers: 2)
        EffectCatalog.register([DemoProject.probeDescriptor])
        session.selectAllLayers()
        session.applyEffect(DemoProject.probeDescriptor.id)
        let layers = try #require(session.composition?.layers)
        session.editComposition("Differ") { $0.updateLayer(layers[1].id) { $0.effects[0].params["amount"] = .number(80) } }
        let lead = try #require(session.composition?.layers.first)
        let path = PropertyPath(["effects", lead.effects[0].id.uuidString, "amount"])
        let editor = ParameterEditor(session: session)
        editor.beginScrub()
        for step in 1...10 { editor.scrub(path, layers: Set(layers.map(\.id)), leadID: lead.id, component: nil, by: Double(step)) }
        editor.endScrub(name: "Change Amount")
        let amounts = session.composition?.layers.map { $0.effects[0].params["amount"]?.base }
        #expect(amounts == [.number(60), .number(90)] && session.undoName == "Change Amount")
        // Clamped to the spec's range.
        editor.beginScrub()
        editor.scrub(path, layers: Set(layers.map(\.id)), leadID: lead.id, component: nil, by: 500)
        editor.cancelScrub()
        #expect(session.composition?.layers.map { $0.effects[0].params["amount"]?.base } == [.number(60), .number(90)])
        // A typed value sets every layer.
        editor.set(.number(25), path: path, layers: Set(layers.map(\.id)), leadID: lead.id, name: "Change Amount")
        #expect(session.composition?.layers.map { $0.effects[0].params["amount"]?.base } == [.number(25), .number(25)])
        // One component of a point.
        let center = PropertyPath(["effects", lead.effects[0].id.uuidString, "center"])
        editor.setComponent(1, to: 7, path: center, layers: [lead.id], leadID: lead.id, name: "Change Center")
        #expect(session.composition?.layers.first?.effects[0].params["center"]?.base == .vec2(Vec2(960, 7)))
        // The keyframe navigator.
        editor.setAnimated(true, path: path, layers: [lead.id], leadID: lead.id)
        session.goTo(MediaTime(seconds: 1))
        editor.toggleKey(path: path, layers: [lead.id], leadID: lead.id)
        #expect(session.composition?.layers.first?.effects[0].params["amount"]?.keyframes.count == 2)
        editor.goToKey(path: path, leadID: lead.id, next: false)
        #expect(session.currentTime == .zero)
    }

    @Test func typedValuesParseUnitsAndArithmetic() {
        #expect(ParameterEditor.parse("50%", current: nil) == 50)
        #expect(ParameterEditor.parse(" 12 px", current: nil) == 12)
        #expect(ParameterEditor.parse("90°", current: nil) == 90)
        #expect(ParameterEditor.parse("+10", current: 5) == 15)
        #expect(ParameterEditor.parse("*2", current: 5) == 10)
        #expect(ParameterEditor.parse("/0", current: 5) == nil)
        #expect(ParameterEditor.parse("-3", current: 5) == -3)
        #expect(ParameterEditor.parse("abc", current: 5) == nil)
        #expect(ParameterEditor.parse("1,5", current: nil) == 1.5)
        #expect(ParameterEditor.format(50, unit: .percent) == "50.0%" && ParameterEditor.format(1500, unit: .pixels) == "1500")
    }

    @Test func observerFactsChangeOnlyWhenTheyDiffer() async throws {
        let session = try makeSession(layers: 1)
        let observer = SessionObserver(session: session)
        var calls = 0
        observer.addProjectListener { _ in calls += 1 }
        let items = observer.project.items
        session.editComposition("Move") { $0.updateLayer(session.composition!.layers[0].id) { $0.transform.position.base = .vec2(Vec2(1, 2)) } }
        // Listeners hear each change as it happens (once when added, once for the edit) and on a full refresh.
        #expect(calls == 2)
        observer.refreshAll()
        #expect(calls == 3 && observer.project.items == items)
        #expect(observer.selection.lead?.name == "Solid 1" && observer.effectControls.layerID == session.composition?.layers[0].id)
    }
}

@MainActor
@Suite struct MenuTests {
    @Test func everyCommandHasAnActionAndAMenuItem() throws {
        let actions = WorkspaceActions(session: try makeSession())
        for command in Command.allCases {
            #expect(actions.responds(to: command.selector), "\(command)")
            #expect(Command(selector: command.selector) == command)
        }
        let menu = MainMenu.build()
        #expect(menu.items.map(\.title) == ["Phasma", "File", "Edit", "Composition", "Layer", "Effect", "Animation", "View", "Window", "Help"])
        var reached = Set<Command>()
        func walk(_ menu: NSMenu) {
            for item in menu.items {
                if let sub = item.submenu { walk(sub) }
                if let command = Command(selector: item.action) { reached.insert(command) }
            }
        }
        walk(menu)
        // Reached through dynamic menus (filled when opened) or panels only.
        let elsewhere: Set<Command> = [.setParent, .applyAnimationPreset]
        #expect(Set(Command.allCases).subtracting(reached).subtracting(elsewhere).isEmpty, "\(Set(Command.allCases).subtracting(reached).subtracting(elsewhere))")
    }

    @Test func noTwoItemsShareAShortcut() {
        let entries = MainMenu.shortcuts(in: MainMenu.build())
        var seen: [String: String] = [:]
        for entry in entries {
            let key = entry.shortcut
            #expect(seen[key] == nil, "\(key): \(seen[key] ?? "") and \(entry.title)")
            seen[key] = entry.title
        }
        // After Effects' keys people's hands know.
        let byTitle = Dictionary(entries.map { ($0.title, $0.shortcut) }, uniquingKeysWith: { a, _ in a })
        #expect(byTitle["Duplicate"] == "⌘D" && byTitle["Split Layer"] == "⇧⌘D" && byTitle["Pre-compose…"] == "⇧⌘C")
        #expect(byTitle["Add to Render Queue"] == "⌘M" && byTitle["Easy Ease"] == "F9" && byTitle["Easy Ease In"] == "⇧F9")
        #expect(byTitle["Bring Layer Forward"] == "⌘]" && byTitle["Bring Layer to Front"] == "⇧⌘]")
        #expect(byTitle["Position"] == "P" && byTitle["Next Keyframe"] == "K" && byTitle["Set Work Area Start"] == "B")
        #expect(byTitle["Type"] == "⌘T" && byTitle["Selection"] == "V" && byTitle["Play/Stop"] == "Space")
    }

    @Test func itemsValidateAndSayWhy() throws {
        let session = EditorSession(services: try EngineServices(), usesAudioDevice: false)
        let actions = WorkspaceActions(session: session)
        let split = NSMenuItem(title: "Split Layer", action: Command.splitLayer.selector, keyEquivalent: "")
        #expect(!actions.validateMenuItem(split) && split.toolTip == CommandReason.noComposition)
        let undo = NSMenuItem(title: "Undo", action: Command.undoEdit.selector, keyEquivalent: "")
        #expect(!actions.validateMenuItem(undo) && undo.toolTip == "There is nothing to undo.")
        session.addComposition(Composition(name: "Main"))
        #expect(actions.validateMenuItem(undo) && undo.title == "Undo New Composition")
        let solo = NSMenuItem(title: "Solo", action: Command.layerSwitch.selector, keyEquivalent: "")
        solo.representedObject = "solo"
        #expect(!actions.validateMenuItem(solo) && solo.toolTip == CommandReason.noLayer)
        session.newNullObject()
        #expect(actions.validateMenuItem(solo) && solo.state == .off)
        actions.perform(.layerSwitch, argument: "solo")
        _ = actions.validateMenuItem(solo)
        #expect(solo.state == .on)
    }

    @Test func effectMenuListsTheCatalogByCategory() {
        let menu = NSMenu(title: "Effect")
        EffectMenuFiller.shared.fill(menu)
        let channel = menu.items.first { $0.title == "Channel" }?.submenu
        #expect(channel?.items.contains { $0.representedObject as? String == "channel.invert" } == true)
        #expect(menu.items.first?.title == "Effect Controls")
    }

    @Test func typingInAFieldKeepsPlainKeysFromTheMenus() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        window.contentView?.addSubview(field)
        #expect(TypingKeys.isTextInput(NSTextView()) && !TypingKeys.isTextInput(NSView()))
        field.isEditable = false
        #expect(!TypingKeys.isTextInput(field))
    }
}

@MainActor
@Suite struct WorkspaceLayoutTests {
    @Test func geometryPlacesEveryGroupWithoutOverlap() {
        let layout = WorkspaceLayout.defaults(for: .standard)
        let size = CGSize(width: 1440, height: 850)
        let g = WorkspaceGeometry.frames(for: layout, in: size, maximized: nil)
        #expect(Set(g.groups.keys) == Set(PanelSlot.allCases))
        let frames = Array(g.groups.values)
        for i in frames.indices {
            #expect(frames[i].minX >= 0 && frames[i].maxX <= size.width + 0.5 && frames[i].maxY <= size.height + 0.5)
            for j in frames.indices where j > i { #expect(!frames[i].insetBy(dx: 0.5, dy: 0.5).intersects(frames[j].insetBy(dx: 0.5, dy: 0.5))) }
        }
        #expect(g.groups[.left]?.width == 300 && g.groups[.bottom]?.height == (size.height * 0.38).rounded())
        // Maximized: one group fills everything.
        let max = WorkspaceGeometry.frames(for: layout, in: size, maximized: .bottom)
        #expect(max.groups == [.bottom: CGRect(origin: .zero, size: size)] && max.dividers.isEmpty)
        // Minimal: no side columns.
        let minimal = WorkspaceGeometry.frames(for: .defaults(for: .minimal), in: size, maximized: nil)
        #expect(minimal.groups[.center]?.width == size.width && minimal.groups[.left] == nil)
    }

    @Test func collapsedGroupsKeepTheirHeader() {
        var layout = WorkspaceLayout.defaults(for: .standard)
        layout.collapsed = [.rightMiddle, .bottom, .left]
        let g = WorkspaceGeometry.frames(for: layout, in: CGSize(width: 1440, height: 850), maximized: nil, header: 30)
        #expect(g.groups[.rightMiddle]?.height == 30 && g.groups[.bottom]?.height == 30 && g.groups[.left] == nil)
        #expect(g.groups[.center]?.minX == 0)
    }

    @Test func dividersDragWithinLimits() {
        let layout = WorkspaceLayout.defaults(for: .standard)
        let size = CGSize(width: 1440, height: 850)
        #expect(WorkspaceGeometry.dragging(.left, by: 40, from: layout, in: size).leftWidth == 340)
        #expect(WorkspaceGeometry.dragging(.right, by: 40, from: layout, in: size).rightWidth == 250)
        #expect(WorkspaceGeometry.dragging(.left, by: -500, from: layout, in: size).leftWidth == 200)
        let taller = WorkspaceGeometry.dragging(.bottom, by: -100, from: layout, in: size)
        #expect(abs(taller.bottomFraction * 850 - ((850 * 0.38).rounded() + 100)) < 0.5)
        let stacked = WorkspaceGeometry.dragging(.rightStack(.rightTop), by: 50, from: layout, in: size)
        let before = WorkspaceGeometry.frames(for: layout, in: size, maximized: nil)
        let after = WorkspaceGeometry.frames(for: stacked, in: size, maximized: nil)
        #expect(abs((after.groups[.rightTop]!.height - before.groups[.rightTop]!.height) - 50) <= 1)
        #expect(abs((after.groups[.rightMiddle]!.height - before.groups[.rightMiddle]!.height) + 50) <= 1)
    }

    @Test func layoutsPersistPerWorkspace() {
        let suite = "phasma.tests.layout.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let state = WorkspaceState(defaults: defaults)
        state.update { $0.leftWidth = 333 }
        state.show(.align)
        state.choose(.animation)
        #expect(state.layout == .defaults(for: .animation))
        state.update { $0.bottomFraction = 0.6 }
        let restored = WorkspaceState(defaults: defaults)
        #expect(restored.preset == .animation && restored.layout.bottomFraction == 0.6)
        restored.choose(.standard)
        #expect(restored.layout.leftWidth == 333 && restored.layout.shown(in: .rightBottom) == .align)
        restored.resetLayout()
        #expect(restored.layout == .defaults(for: .standard))
    }

    @Test func showingAndClosingPanels() {
        let state = WorkspaceState(defaults: UserDefaults(suiteName: "phasma.tests.\(UUID().uuidString)")!)
        state.choose(.minimal)
        #expect(!state.isVisible(.character))
        state.show(.character)
        #expect(state.isVisible(.character) && state.focusedPanel == .character)
        state.close(.character)
        #expect(!state.isVisible(.character))
        state.close(.composition)
        #expect(state.layout.slot(of: .composition) == .center)
        state.toggleMaximized(.bottom)
        #expect(!state.isVisible(.composition))
    }

    @Test func theWindowBuildsOffscreenWithEveryPanel() throws {
        let session = try makeSession(layers: 1)
        let suite = "phasma.tests.window.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let controller = MainWindowController(session: session, frame: NSRect(x: -30_000, y: -30_000, width: 1440, height: 900), showsToolbar: false,
                                              layoutDefaults: UserDefaults(suiteName: suite)!, autosaves: false)
        let workspace = try #require(controller.workspace)
        workspace.layoutSubtreeIfNeeded()
        for panel in PanelKind.allCases {
            let view = workspace.view(for: panel)
            #expect(type(of: view) != NSView.self, "\(panel)")
        }
        #expect(workspace.groups[.center]?.shownPanel == .composition && workspace.groups[.bottom]?.shownPanel == .timeline)
        // The responder chain ends at the actions.
        #expect(controller.nextResponder === controller.actions)
        controller.state.dialog = .newComposition
        #expect(type(of: controller.dialogView(.goToTime)) == AnyView.self)
        controller.close()
    }
}
