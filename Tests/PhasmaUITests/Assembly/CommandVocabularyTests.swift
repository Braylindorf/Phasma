// OWNER: Interface workstream (A1). One vocabulary: every command has exactly one menu item and at most
// one shortcut, no two items share a shortcut, every command's selector reaches an implementation, and a
// key pressed with each panel focused reaches the panel that should answer it (the timeline or the
// viewer for their own commands, the session for the rest), as AppKit routes it.
import AppKit
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
@Suite struct CommandVocabularyTests {
    /// Every item of `menu` and its submenus, with its path.
    private func items(_ menu: NSMenu, path: String = "") -> [(path: String, item: NSMenuItem)] {
        menu.items.flatMap { item -> [(String, NSMenuItem)] in
            let here = path.isEmpty ? item.title : "\(path) ▸ \(item.title)"
            if let sub = item.submenu { return items(sub, path: here) }
            return [(here, item)]
        }
    }

    @Test func everyCommandHasOneItemAndShortcutsAreUnique() {
        let menu = MainMenu.build()
        PresetMenuFiller.shared.menuNeedsUpdate(menu.items.first { $0.title == "Animation" }!.submenu!.items.first { $0.title == "Apply Animation Preset" }!.submenu!)
        let all = items(menu)
        var byCommand: [Command: [NSMenuItem]] = [:]
        for (_, item) in all where !item.isAlternate {
            if let command = Command(selector: item.action) { byCommand[command, default: []].append(item) }
        }
        for command in Command.allCases where !command.takesArgument {
            // The Effect menu's catalogue and the Parent menu are filled when opened.
            #expect(byCommand[command]?.count == 1, "\(command) has \(byCommand[command]?.count ?? 0) menu items")
            if let item = byCommand[command]?.first, let shortcut = command.shortcut {
                #expect(item.keyEquivalent == shortcut.key && item.keyEquivalentModifierMask == shortcut.modifiers, "\(command)'s item shows another shortcut")
            }
        }
        // No two items (alternates included) answer the same key.
        var seen: [String: String] = [:]
        for (path, item) in all where !item.keyEquivalent.isEmpty {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: item.keyEquivalentModifierMask, timestamp: 0, windowNumber: 0,
                                         context: nil, characters: item.keyEquivalent, charactersIgnoringModifiers: item.keyEquivalent,
                                         isARepeat: false, keyCode: 0)!
            let matched = KeyRouting.item(for: event, in: menu)
            #expect(matched === item, "\(path)'s key is taken by \(matched?.title ?? "nothing")")
            let key = Shortcut(item.keyEquivalent, item.keyEquivalentModifierMask).display
            if let other = seen[key] { Issue.record("\(path) and \(other) share \(key)") }
            seen[key] = path
        }
        // After Effects' keys the brief names are all bound.
        for (key, command) in [("p", Command.revealPosition), ("u", .revealAnimated), ("j", .previousKeyframe), ("k", .nextKeyframe),
                               ("b", .setWorkAreaStart), ("n", .setWorkAreaEnd), ("[", .moveInPoint), ("]", .moveOutPoint)] {
            #expect(Command.allCases.first { $0.shortcut == .plain(key) } == command)
        }
    }

    @Test func everySelectorHasAnImplementationAtTheEndOfTheChain() {
        let actions = WorkspaceActions(session: try! makeSession())
        for command in Command.allCases {
            #expect(actions.responds(to: command.selector), "\(command)")
        }
    }

    @Test func disabledCommandsSayWhy() throws {
        let session = try makeSession()
        let actions = WorkspaceActions(session: session)
        for (command, reason) in [(Command.easyEase, CommandReason.noKeyframe), (.clearGuides, "There are no guides."),
                                  (.showSnapshot, "Take a snapshot first (⇧F5)."), (.splitLayer, session.splitProblem ?? "")] {
            let item = MainMenu.item(command)
            #expect(!actions.validateMenuItem(item) && item.toolTip == reason, "\(command)")
        }
    }

    /// Keys pressed with the timeline focused, the viewer focused and a panel field focused reach the
    /// right place in a real window's responder chain.
    @Test func keysReachTheFocusedPanel() throws {
        let session = try makeSession(layers: 2)
        let suite = "phasma.tests.routing.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let controller = MainWindowController(session: session, frame: NSRect(x: -30_000, y: -30_000, width: 1440, height: 900), showsToolbar: false,
                                              layoutDefaults: UserDefaults(suiteName: suite)!, autosaves: false)
        defer { controller.close() }
        let window = try #require(controller.window)
        let workspace = try #require(controller.workspace)
        workspace.layoutSubtreeIfNeeded()
        let menu = MainMenu.build()
        let timeline = workspace.timeline, viewer = workspace.viewerPanel.viewer
        func press(_ characters: String, _ flags: NSEvent.ModifierFlags = [], code: UInt16 = 0) -> Selector? {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                         context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
            return KeyRouting.send(event, to: window.firstResponder ?? window, menu: menu)
        }

        // Timeline focused: ⇧F3 is the timeline's own; ⌘C, B and P are the session's.
        window.makeFirstResponder(timeline.inputView)
        let f3 = String(Character(UnicodeScalar(UInt32(NSF3FunctionKey))!))
        #expect(KeyRouting.target(for: Command.toggleGraphEditor.selector, from: window.firstResponder) === timeline)
        _ = press(f3, .shift, code: 99)
        #expect(timeline.showsGraphEditor)
        #expect(KeyRouting.target(for: Command.setWorkAreaStart.selector, from: window.firstResponder) === controller.actions)
        #expect(KeyRouting.target(for: Command.zoomIn.selector, from: window.firstResponder) === controller.actions)

        // Viewer focused: zoom answers in the viewer; ⇧F3 still reaches the timeline through the session's end of the chain.
        window.makeFirstResponder(viewer.overlay)
        #expect(KeyRouting.target(for: Command.zoomIn.selector, from: window.firstResponder) === viewer)
        _ = press(f3, .shift, code: 99)
        #expect(!timeline.showsGraphEditor)
        // A tool key picks the tool, whichever panel has focus.
        #expect(press("g", code: 5) == Command.selectTool.selector && session.tool == .pen)
        window.makeFirstResponder(timeline.inputView)
        #expect(press("v", code: 9) == Command.selectTool.selector && session.tool == .selection)

        // P with a layer selected asks the timeline to show Position, and it does.
        let layer = try #require(session.composition?.layers.first)
        session.selectLayers([layer.id])
        _ = press("p", code: 35)
        timeline.followRevealRequest()
        #expect(timeline.rows.contains { $0.layerID == layer.id && $0.path == .position })

        // Typing in a field: plain keys are the field's, not the menu bar's.
        let field = NSTextField(string: "")
        workspace.addSubview(field)
        window.makeFirstResponder(field)
        let typed = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                     characters: "p", charactersIgnoringModifiers: "p", isARepeat: false, keyCode: 35)!
        #expect(TypingKeys.handle(typed) == nil) // taken by the field, never offered to the menu bar
        #expect((field.currentEditor() as? NSTextView)?.string == "p")
        field.removeFromSuperview()
    }
}
