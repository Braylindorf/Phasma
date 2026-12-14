// OWNER: Interface workstream (U1, Round 5B). The flow in the real window, offscreen, light and dark,
// at 1440 × 900 and 1920 × 1200, in the Text workspace: Effects & Presets with Text Animations open
// and a preview playing (frames from the real engine), then Effect Controls with a text animation,
// with a Phase A recipe's stored animators, and with Energy beside a text animation. With
// PHASMA_EFFECTS_SNAPSHOTS=<dir> it writes the PNGs (whole window, and each panel alone).
import AppKit
import Foundation
import Testing
import PhasmaCore
import PhasmaEngine
@testable import PhasmaUI

@MainActor
@Suite(.serialized) struct EffectsSnapshotTests {
    func settle(_ window: NSWindow, seconds: Double = 60, until condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            window.contentView?.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    func posters(in view: NSView) -> [EffectPosterView] {
        (view as? EffectPosterView).map { [$0] } ?? view.subviews.flatMap(posters)
    }

    func crop(_ rep: NSBitmapImageRep, to view: NSView, in window: NSWindow) -> Data? {
        guard let image = rep.cgImage, let root = window.contentView?.superview else { return nil }
        let r = view.convert(view.bounds, to: root)
        let scale = CGFloat(image.width) / root.bounds.width
        let y = root.isFlipped ? r.minY : root.bounds.height - r.maxY
        guard let cropped = image.cropping(to: CGRect(x: r.minX * scale, y: y * scale, width: r.width * scale, height: r.height * scale)) else { return nil }
        return NSBitmapImageRep(cgImage: cropped).representation(using: .png, properties: [:])
    }

    @Test func theFlowInBothThemesAndSizes() async throws {
        registerTestEffects()
        let session = try makeSession()
        session.addComposition(Composition(name: "Titles", size: .hd1080, duration: MediaTime(seconds: 4)))
        let composition = try #require(session.composition)
        var style = TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 120)
        style.fillColor = .white
        let title = Layer.text(TextDocument(text: "Northern Lights", style: style), name: "Northern Lights", in: composition)
        let closeSet = Layer.text(TextDocument(text: "Close Set", style: style), name: "Close Set", in: composition)
        session.addLayer(title)
        session.addLayer(closeSet)
        // The owner's case: a Phase A recipe on "Close Set".
        session.selectLayers([closeSet.id])
        let recipe = try #require(TextRecipeCatalog.all.first { $0.animators.contains { !$0.selectors.isEmpty } })
        #expect(!session.applyTextRecipe(recipe.id).isEmpty)
        session.selectLayers([title.id])

        let model = EffectsBrowserModel(session: session, source: EnginePreviewSource(compositor: session.services.compositor))
        // The window is on no display, so no display link ticks for it: a timer paces the previews.
        model.player.clockOverride = { TimerClock() }
        model.player.reduceMotion = { false }
        EffectsBrowserModel.install(model, for: session)
        let suite = "phasma.tests.effects.snapshots.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let controller = MainWindowController(session: session, frame: NSRect(x: -30_000, y: -30_000, width: 1440, height: 900), showsToolbar: false,
                                              layoutDefaults: UserDefaults(suiteName: suite)!, autosaves: false)
        defer { controller.close() }
        let window = try #require(controller.window)
        let workspace = try #require(controller.workspace)
        controller.state.choose(.text)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        let dir = ProcessInfo.processInfo.environment["PHASMA_EFFECTS_SNAPSHOTS"].map { URL(fileURLWithPath: $0) }
        if let dir { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        func write(_ name: String, panel: PanelKind? = nil) throws {
            guard let dir, let rep = SnapshotRunner.capture(window: window) else { return }
            if let panel {
                try crop(rep, to: workspace.view(for: panel), in: window)?.write(to: dir.appendingPathComponent("\(name)-panel.png"))
            } else {
                SnapshotRunner.write(rep, to: dir.appendingPathComponent("\(name).png"))
            }
        }

        model.openTextAnimationFolders()
        for size in [NSSize(width: 1440, height: 900), NSSize(width: 1920, height: 1200)] {
            window.setContentSize(size)
            for dark in [true, false] {
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let label = "\(Int(size.width))-\(dark ? "dark" : "light")"
                let browser = workspace.view(for: .effectsPresets)
                #expect(controller.state.isVisible(.effectsPresets))
                // Text Animations open: the sample's row shows its poster, from the engine.
                #expect(await settle(window) { posters(in: browser).contains { $0.effectID == firstTextEffectID && $0.hasPoster } })
                let list = try #require(model.list)
                if let dir, let poster = posters(in: browser).first(where: { $0.effectID == firstTextEffectID })?.shownFrame,
                   let image = PixelBuffers.cgImage(from: poster.pixelBuffer) {
                    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                        .write(to: dir.appendingPathComponent("preview-frame-\(label)-\(image.width)x\(image.height).png"))
                }
                // Selecting the row plays its preview; shoot it mid-motion.
                let row = try #require((0..<list.outline.numberOfRows).first { (list.outline.item(atRow: $0) as? EffectsBrowserItem)?.node.effectID == firstTextEffectID })
                list.outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                window.makeFirstResponder(list.outline)
                #expect(model.player.playingID == firstTextEffectID)
                #expect(await settle(window, seconds: 20) { model.player.shownIndex >= 9 || !model.player.isPlaying })
                try write("effects-presets-playing-\(label)")
                try write("effects-presets-playing-\(label)", panel: .effectsPresets)
                model.player.stop()

                // Applied: Effect Controls comes forward with the animation's parameters.
                session.selectLayers([title.id])
                if session.composition?.layer(title.id)?.effects.isEmpty == true {
                    list.applySelected()
                }
                #expect(await settle(window) { controller.state.layout.shown(in: .left) == .effectControls })
                #expect(controller.workspace.observer.effectControls.sections.first?.kind == .textEffect)
                _ = await settle(window, seconds: 0.3) { false }
                try write("effect-controls-text-animation-\(label)", panel: .effectControls)

                // The owner's "Close Set": its recipe's animators, adjustable.
                session.selectLayers([closeSet.id])
                #expect(await settle(window) { controller.workspace.observer.effectControls.sections.contains { $0.kind == .animator } })
                _ = await settle(window, seconds: 0.3) { false }
                try write("effect-controls-stored-animators-\(label)", panel: .effectControls)
                try write("effect-controls-stored-animators-\(label)")

                // Energy beside the text animation (its Glow Layers group closed).
                session.selectLayers([title.id])
                if session.composition?.layer(title.id)?.effects.contains(where: { $0.typeID == energyEffectID }) == false {
                    session.applyEffect(energyEffectID)
                }
                #expect(await settle(window) { controller.workspace.observer.effectControls.sections.contains { $0.typeID == energyEffectID } })
                _ = await settle(window, seconds: 0.3) { false }
                try write("effect-controls-energy-\(label)", panel: .effectControls)
                list.outline.deselectAll(nil)
            }
        }
        // Energy alone on a layer, Effect Controls maximized: every group in view, Glow Layers closed.
        let glow = Layer.text(TextDocument(text: "Glow", style: style), name: "Glow", in: composition)
        session.addLayer(glow)
        session.selectLayers([glow.id])
        session.applyEffect(energyEffectID)
        if let slot = controller.state.layout.slot(of: .effectControls) { controller.state.toggleMaximized(slot) }
        for dark in [true, false] {
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            #expect(await settle(window) { controller.workspace.observer.effectControls.sections.first?.typeID == energyEffectID })
            _ = await settle(window, seconds: 0.3) { false }
            try write("effect-controls-energy-maximized-\(dark ? "dark" : "light")", panel: .effectControls)
            // Its end: Glow Layers (closed) and Composite.
            func scrollViews(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews) }
            if let scroll = scrollViews(workspace.view(for: .effectControls)).first, let document = scroll.documentView {
                let bottom = max(document.bounds.height - scroll.contentView.bounds.height, 0)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? bottom : 0))
                scroll.reflectScrolledClipView(scroll.contentView)
                _ = await settle(window, seconds: 0.3) { false }
                try write("effect-controls-energy-end-\(dark ? "dark" : "light")", panel: .effectControls)
            }
        }
        controller.state.toggleMaximized(nil)
        // A refused apply: the reason and New Text Layer under the list.
        window.setContentSize(NSSize(width: 1440, height: 900))
        window.appearance = NSAppearance(named: .darkAqua)
        session.selectLayers([])
        _ = model.apply(effect: sampleTextEffectID)
        #expect(model.notice != nil)
        _ = await settle(window, seconds: 0.4) { false }
        try write("effects-presets-refused-1440-dark", panel: .effectsPresets)
        model.dismissNotice()
        // Search.
        controller.state.effectsSearch = "rise"
        _ = await settle(window, seconds: 0.4) { false }
        try write("effects-presets-search-1440-dark", panel: .effectsPresets)
        controller.state.effectsSearch = ""
    }

    @Test func theListAnswersTheKeyboardAndDrags() async throws {
        registerTestEffects()
        let (session, ids) = try makeTextSession(["Title"])
        session.selectLayers(ids)
        let model = EffectsBrowserModel(session: session, source: StandInEffectSource())
        let clock = ManualClock()
        model.player.clockOverride = { clock }
        model.player.reduceMotion = { false }
        EffectsBrowserModel.install(model, for: session)
        let suite = "phasma.tests.effects.keys.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let controller = MainWindowController(session: session, frame: NSRect(x: -30_000, y: -30_000, width: 1440, height: 900), showsToolbar: false,
                                              layoutDefaults: UserDefaults(suiteName: suite)!, autosaves: false)
        defer { controller.close() }
        let window = try #require(controller.window)
        controller.state.show(.effectsPresets)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        #expect(await settle(window) { model.list != nil })
        let list = try #require(model.list)
        let outline = list.outline
        // A folder's row opens with a click anywhere on it (not only its triangle): here, by its item.
        let textFolder = try #require((0..<outline.numberOfRows).compactMap { outline.item(atRow: $0) as? EffectsBrowserItem }
            .first { $0.node.id == "folder:\(TextEffects.category)" })
        #expect(!outline.isItemExpanded(textFolder))
        model.openTextAnimationFolders()
        #expect(outline.isItemExpanded(textFolder) && model.expanded.contains(textFolder.node.id))
        let row = try #require((0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? EffectsBrowserItem)?.node.effectID == sampleTextEffectID })
        let item = try #require(outline.item(atRow: row) as? EffectsBrowserItem)
        // Dragging the row carries the effect's id, as the timeline, the viewer and Effect Controls read it.
        let writer = try #require(list.outlineView(outline, pasteboardWriterForItem: item) as? NSPasteboardItem)
        #expect(writer.string(forType: PhasmaPasteboard.effect) == sampleTextEffectID)
        // Selecting it plays its preview; Space (the transport's key in the menu bar) stops and replays it.
        outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        window.makeFirstResponder(outline)
        #expect(model.player.playingID == sampleTextEffectID)
        outline.playPreview(nil)
        #expect(!model.player.isPlaying)
        outline.playPreview(nil)
        #expect(model.player.playingID == sampleTextEffectID)
        // Escape stops it; Return applies the row: one undo step, Effect Controls comes forward.
        func key(_ code: UInt16, _ characters: String) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                             characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        }
        outline.keyDown(with: key(53, "\u{1b}"))
        #expect(!model.player.isPlaying)
        outline.keyDown(with: key(36, "\r"))
        #expect(session.composition?.layer(ids[0])?.effects.map(\.typeID) == [sampleTextEffectID])
        #expect(session.undoName == "Apply Baseline Rise")
        #expect(await settle(window) { controller.state.layout.shown(in: .left) == .effectControls })
        // Space on a row without a preview goes on to the transport.
        let folderRow = outline.row(forItem: textFolder)
        outline.selectRowIndexes(IndexSet(integer: folderRow), byExtendingSelection: false)
        #expect(!list.togglePreviewOfSelection())
    }
}

