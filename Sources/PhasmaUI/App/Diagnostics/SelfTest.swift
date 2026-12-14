// OWNER: Shell workstream (W8). The app end to end in a real window (pattern from Kinema's SelfTest):
// key presses and menu choices go through AppKit's normal paths (`NSApp.sendEvent`, the menu bar's key
// equivalents, menu items' actions), clicks are real mouse events — new composition, layers, a keyframe
// animation, an effect, a preview, save, reopen, render and read back. Writes selftest.log with PASS,
// FAIL and SKIP lines and exits 0 when nothing failed. No sound: the session never opens a device.
//
//   PHASMA_SELFTEST=<folder> build/Phasma.app/Contents/MacOS/Phasma
@preconcurrency import AVFoundation
import AppKit
import PhasmaCore
import PhasmaEngine
import PhasmaMedia

@MainActor
enum SelfTest {
    static var isRequested: Bool { ProcessInfo.processInfo.environment["PHASMA_SELFTEST"] != nil }

    static func startIfRequested() -> Bool {
        guard let folder = ProcessInfo.processInfo.environment["PHASMA_SELFTEST"] else { return false }
        let dir = URL(fileURLWithPath: folder)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        Task {
            let failed = await run(dir: dir)
            exit(failed ? 1 : 0)
        }
        return true
    }

    final class Log {
        let url: URL
        var failed = false
        var lines: [String] = []
        init(url: URL) { self.url = url }
        func write(_ line: String) {
            lines.append(line)
            try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        }
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            if !ok { failed = true }
            write("\(ok ? "PASS" : "FAIL") \(name)\(ok ? "" : ": " + detail())")
        }
        func skip(_ name: String, _ why: String) { write("SKIP \(name): \(why)") }
    }

    static func run(dir: URL) async -> Bool {
        let log = Log(url: dir.appendingPathComponent("selftest.log"))
        log.write("self-test started")
        guard let services = try? EngineServices() else { log.check("engine services", false, "couldn't start"); return true }
        let scratch = "phasma.diagnostics.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: scratch) ?? .standard
        defer { UserDefaults.standard.removePersistentDomain(forName: scratch) }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("phasma-selftest-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        PhasmaClipboard.shared = PhasmaClipboard()
        let session = EditorSession(services: services, usesAudioDevice: false)
        session.useSettingsStore(defaults)
        let controller = MainWindowController(session: session, frame: NSRect(x: 80, y: 80, width: 1440, height: 900), layoutDefaults: defaults,
                                              recoveryDirectory: temp.appending(path: "Recovery"), autosaves: false)
        guard let window = controller.window else { log.check("window", false, "none"); return true }
        controller.showWindow(nil)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        await settle(window, 10)
        // Another app in front, or a locked screen, keeps the window from becoming key: keys and clicks
        // then go elsewhere, so the run can't drive anything. Try again for a few seconds, then say so.
        await waitFor(seconds: 5) {
            if !window.isKeyWindow { NSApp.activate(); window.makeKeyAndOrderFront(nil) }
            return window.isKeyWindow
        }
        guard window.isKeyWindow else {
            log.skip("the self-test", "the window couldn't become key (another app is in front or the screen is locked), so no event would reach it")
            controller.window?.orderOut(nil)
            return finish(log)
        }
        log.check("window is key", true)

        // ⌘N opens New Composition; Return creates it.
        key(window, "n", [.command], keyCode: 45)
        await settle(window, 10)
        log.check("⌘N opens New Composition", controller.state.dialog == .newComposition, "dialog is \(String(describing: controller.state.dialog))")
        if let sheet = window.attachedSheet {
            key(sheet, "\r", [], keyCode: 36)
            await settle(window, 10)
        }
        log.check("Return creates the composition", session.composition != nil && session.undoName == "New Composition",
                  "undo is \(session.undoName ?? "none")")
        guard session.composition != nil else { return finish(log) }

        // Layers from the Layer menu: a solid (⌘Y, then Return), a null (⌥⇧⌘Y), text (menu item).
        key(window, "y", [.command], keyCode: 16)
        await settle(window, 10)
        if let sheet = window.attachedSheet { key(sheet, "\r", [], keyCode: 36); await settle(window, 10) }
        log.check("⌘Y adds a solid", session.composition?.layers.first.map { if case .solid = $0.source { true } else { false } } == true,
                  "layers: \(session.composition?.layers.map(\.name) ?? [])")
        key(window, "Y", [.command, .option, .shift], keyCode: 16)
        await settle(window)
        log.check("⌥⇧⌘Y adds a null", session.composition?.layers.first?.source == .null, "top layer: \(session.composition?.layers.first?.name ?? "none")")
        if let item = findItem(Command.newText.selector) {
            item.menu?.performActionForItem(at: item.menu?.index(of: item) ?? 0)
            await settle(window)
        }
        let title = session.composition?.layers.first { $0.source.text != nil }
        log.check("Layer ▸ New ▸ Text adds a text layer", title != nil && session.selection.layerIDs == Set([title?.id].compactMap { $0 }))
        guard let title, let compositionID = session.activeCompositionID else { return finish(log) }

        // A keyframe animation: the stopwatch from the Animation menu, ⌘→ fifteen times, a new value.
        var selection = Selection()
        selection.layerIDs = [title.id]
        selection.properties = [PropertyAddress(compositionID: compositionID, layerID: title.id, path: .opacity)]
        session.selection = selection
        perform(Command.toggleStopwatch.selector)
        await settle(window)
        for _ in 0..<15 { key(window, String(Character(UnicodeScalar(UInt32(NSRightArrowFunctionKey))!)), [.command, .numericPad, .function], keyCode: 124) }
        await settle(window)
        log.check("⌘→ steps frames", session.currentTime == FrameRate.fps30.time(ofFrame: 15) || session.composition?.frameRate.frameIndex(at: session.currentTime) == 15,
                  "playhead at frame \(session.composition?.frameRate.frameIndex(at: session.currentTime) ?? -1)")
        session.setValue(.number(20), of: .opacity, layers: [title.id])
        let keys = session.composition?.layer(title.id)?.transform.opacity.keyframes ?? []
        log.check("a keyframe animation", keys.count == 2 && keys.last?.value == .number(20), "keys: \(keys.map(\.value))")
        key(window, "k", [], keyCode: 40)
        key(window, "j", [], keyCode: 38)
        await settle(window)
        log.check("J goes to the previous keyframe", session.currentTime == .zero, "playhead at \(session.currentTime)")

        // An effect from the Effect menu (filled when opened).
        if let effectMenu = NSApp.mainMenu?.items.first(where: { $0.title == "Effect" })?.submenu {
            EffectMenuFiller.shared.menuNeedsUpdate(effectMenu)
            if let channel = effectMenu.items.first(where: { $0.title == "Channel" })?.submenu,
               let index = channel.items.firstIndex(where: { $0.representedObject as? String == "channel.invert" }) {
                channel.performActionForItem(at: index)
            }
        }
        await settle(window)
        log.check("Effect ▸ Channel ▸ Invert applies", session.composition?.layer(title.id)?.effects.map(\.typeID) == ["channel.invert"])

        // A click on the Effect Controls tab (a real mouse event at the tab).
        if let left = controller.workspace.groups[.left], !left.isHidden {
            let tab = left.convert(NSPoint(x: 150, y: Theme.panelHeaderHeight / 2), to: nil)
            click(window, at: tab)
            await settle(window, 8)
            log.check("clicking the Effect Controls tab shows it", controller.state.layout.shown(in: .left) == .effectControls,
                      "shown: \(String(describing: controller.state.layout.shown(in: .left)))")
        }

        // The pointer over the viewer feeds the Info panel.
        let viewerPanel = controller.workspace.viewerPanel
        let center = viewerPanel.viewer.viewer.convert(NSPoint(x: viewerPanel.viewer.viewer.pictureRect.midX, y: viewerPanel.viewer.viewer.pictureRect.midY), to: nil)
        viewerPanel.probe(at: center)
        log.check("the pointer over the picture reads a pixel", viewerPanel.pointer.sample != nil)

        // A preview: Space plays, Space stops; the viewer presents frames in this live window.
        let viewer = viewerPanel.viewer.viewer
        if window.occlusionState.contains(.visible) {
            let before = viewer.presentedFrameCount
            key(window, " ", [], keyCode: 49)
            await waitFor(seconds: 4) { viewer.presentedFrameCount >= before + 10 }
            let playing = session.preview.isPlaying
            key(window, " ", [], keyCode: 49)
            await settle(window)
            log.check("Space plays and the viewer presents frames", playing && viewer.presentedFrameCount >= before + 10,
                      "presented \(viewer.presentedFrameCount - before) frames, playing \(playing)")
            log.check("Space stops", !session.preview.isPlaying)
        } else {
            log.skip("preview in a live window", "the window is covered or the screen is locked, so nothing is drawn")
        }

        // Undo through ⌘Z.
        let effectsBefore = session.composition?.layer(title.id)?.effects.count
        key(window, "z", [.command], keyCode: 6)
        await settle(window)
        log.check("⌘Z undoes the effect", effectsBefore == 1 && session.composition?.layer(title.id)?.effects.isEmpty == true)
        key(window, "Z", [.command, .shift], keyCode: 6)
        await settle(window)

        // The real panels, driven by real events.
        await panels(controller, log: log, temp: temp)
        await authoring(controller, log: log, temp: temp)
        await polish(controller, log: log)
        await textAnimations(controller, log: log, dir: dir)
        if let main = session.project.compositions.first(where: { $0.id == compositionID }) { session.activateComposition(main.id) }
        await settle(window)


        // Save, reopen.
        let url = temp.appending(path: "Self Test.phasma")
        let saved = session.project
        do {
            try session.save(to: url)
            controller.open(url)
            await settle(window)
            log.check("save and reopen", controller.session !== session && controller.session.project == saved && !controller.session.hasUnsavedChanges)
        } catch {
            log.check("save", false, "\(error)")
        }

        // Render one second from the render queue and read it back.
        let reopened = controller.session
        reopened.editComposition("Shorter Work Area") { $0.workArea = TimeRange(start: .zero, duration: MediaTime(seconds: 1)) }
        key(window, "m", [.command], keyCode: 46)
        await settle(window)
        let queue = reopened.extras.renderQueue
        log.check("⌘M adds to the render queue", queue.jobs.count == 1, "\(queue.jobs.count) jobs")
        if let job = queue.jobs.first {
            reopened.updateRenderJob(job.id, destination: temp.appending(path: "Self Test.mp4"))
            queue.render()
            await queue.waitUntilIdle()
            let done = queue.jobs.first
            log.check("the render finishes", done?.state == .completed, done?.error ?? "state \(String(describing: done?.state))")
            if let destination = done?.destination, done?.state == .completed {
                let asset = AVURLAsset(url: destination)
                let duration = (try? await asset.load(.duration))?.seconds ?? 0
                let tracks = (try? await asset.loadTracks(withMediaType: .video)) ?? []
                log.check("the rendered movie reads back", abs(duration - 1) < 0.1 && tracks.count == 1, "duration \(duration) s, \(tracks.count) video tracks")
            }
        }

        // Participants' own checks (the timeline and the viewer adopt `DiagnosticsParticipant` at the merge).
        for participant in SnapshotRunner.participants(controller) {
            for check in participant.selfTestChecks(session: controller.session) {
                let problem = await check.run()
                log.check(check.name, problem == nil, problem ?? "")
            }
        }
        controller.window?.orderOut(nil)
        return finish(log)
    }

    static func finish(_ log: Log) -> Bool {
        log.write(log.failed ? "self-test FAILED" : "self-test passed")
        return log.failed
    }

    // MARK: Driving AppKit

    static func key(_ window: NSWindow, _ characters: String, _ modifiers: NSEvent.ModifierFlags, keyCode: UInt16) {
        let base = characters.lowercased() == characters ? characters : characters.lowercased()
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: characters,
                                               charactersIgnoringModifiers: modifiers.contains(.shift) ? characters : base, isARepeat: false,
                                               keyCode: keyCode) else { continue }
            NSApp.sendEvent(event)
        }
    }

    static func click(_ window: NSWindow, at point: NSPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                                 pressure: type == .leftMouseDown ? 1 : 0) else { continue }
            NSApp.sendEvent(event)
        }
    }

    /// Sends a menu command the way choosing it does (the first responder up).
    static func perform(_ action: Selector) {
        if let item = findItem(action) {
            item.menu?.update()
            item.menu?.performActionForItem(at: item.menu?.index(of: item) ?? 0)
        } else {
            NSApp.sendAction(action, to: nil, from: nil)
        }
    }

    static func findItem(_ action: Selector) -> NSMenuItem? {
        func search(_ menu: NSMenu) -> NSMenuItem? {
            for item in menu.items {
                if item.action == action { return item }
                if let sub = item.submenu, let found = search(sub) { return found }
            }
            return nil
        }
        return NSApp.mainMenu.flatMap(search)
    }

    static func settle(_ window: NSWindow, _ frames: Int = 5) async {
        for _ in 0..<frames {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    /// Waits for `condition`, up to `seconds`.
    static func waitFor(seconds: Double, _ condition: () -> Bool) async {
        let deadline = CACurrentMediaTime() + seconds
        while !condition(), CACurrentMediaTime() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
    }
}
