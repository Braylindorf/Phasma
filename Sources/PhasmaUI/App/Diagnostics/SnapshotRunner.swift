// OWNER: Shell workstream (W8). The design check (the house pattern from Spectra and Kinema): renders
// every workspace, panel state and dialog offscreen to PNGs in light and dark, at 1440×900 and 1920×1200,
// with a generated demo project, compositing each Metal view's own offscreen image (`cacheDisplay`
// can't see Metal), then quits. Writes snapshot.log. Nothing appears on screen and no sound plays.
//
//   PHASMA_SNAPSHOT=<folder> [PHASMA_SNAPSHOT_ONLY=<name prefix>] build/Phasma.app/Contents/MacOS/Phasma
import AppKit
import PhasmaCore
import PhasmaEngine
import PhasmaRender
import SwiftUI

/// A view that can draw itself offscreen, Metal content included. The snapshot runner draws each one's
/// own image into the capture in place of what `cacheDisplay` drew (the timeline, W9, adopts this).
@MainActor public protocol OffscreenSnapshotting: AnyObject {
    func snapshotImage(scale: CGFloat) -> CGImage?
}

/// A panel that brings its own states to the diagnostics: the timeline (W9) and the viewer (W10) adopt
/// this at the merge. The snapshot runner shoots each state after running its `prepare`; the self-test
/// runs each check in the live window and logs its result.
@MainActor public protocol DiagnosticsParticipant: AnyObject {
    /// Named states to shoot ("timeline-graph-editor"): `prepare` puts the panel in that state.
    func snapshotStates(session: EditorSession) -> [DiagnosticsState]
    /// Checks for the self-test; each returns nil for a pass or a sentence saying what failed.
    func selfTestChecks(session: EditorSession) -> [DiagnosticsCheck]
}

public struct DiagnosticsState {
    public var name: String
    public var prepare: @MainActor () async -> Void
    public var restore: @MainActor () -> Void
    public init(name: String, prepare: @escaping @MainActor () async -> Void, restore: @escaping @MainActor () -> Void = {}) {
        self.name = name
        self.prepare = prepare
        self.restore = restore
    }
}

public struct DiagnosticsCheck {
    public var name: String
    public var run: @MainActor () async -> String?
    public init(name: String, run: @escaping @MainActor () async -> String?) {
        self.name = name
        self.run = run
    }
}

@MainActor
private final class ImageBox { var image: CGImage? }

@MainActor
enum SnapshotRunner {
    static func startIfRequested() -> Bool {
        let env = ProcessInfo.processInfo.environment
        guard let folder = env["PHASMA_SNAPSHOT"] else { return false }
        let dir = URL(fileURLWithPath: folder)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSApp.setActivationPolicy(.accessory)
        Task {
            await run(dir: dir, only: env["PHASMA_SNAPSHOT_ONLY"])
            exit(0)
        }
        return true
    }

    static let sizes = [NSSize(width: 1440, height: 900), NSSize(width: 1920, height: 1200)]
    nonisolated(unsafe) static var only: String?
    nonisolated(unsafe) static var count = 0

    static func wants(_ name: String) -> Bool { only.map { name.hasPrefix($0) } ?? true }

    static func run(dir: URL, only: String?) async {
        self.only = only
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("snapshot.log"))
        log(dir, "snapshot run started")
        guard let services = try? EngineServices() else { log(dir, "FAIL no engine services"); return }
        let scratch = "phasma.diagnostics.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: scratch) ?? .standard
        defer { UserDefaults.standard.removePersistentDomain(forName: scratch) }
        let session = EditorSession(services: services, usesAudioDevice: false)
        session.useSettingsStore(defaults)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("phasma-snapshot-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let controller = MainWindowController(session: session, frame: NSRect(x: -30_000, y: -30_000, width: 1440, height: 900),
                                              layoutDefaults: defaults, recoveryDirectory: temp.appending(path: "Recovery"), autosaves: false)
        guard let window = controller.window else { return }
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderFrontRegardless()

        // Empty states.
        for size in sizes { await shootWindow(controller, "empty", size: size, dir: dir) }

        // The demo project.
        var urls: [URL] = []
        do { urls = try await Task.detached(priority: .userInitiated) { try DemoMedia.make(in: temp, seconds: 3) }.value }
        catch { log(dir, "demo media failed: \(error)") }
        await DemoProject.build(session: session, urls: urls)
        controller.workspace.observer.refreshAll()
        await waitForPicture(controller)
        for size in sizes { await shootWindow(controller, "default", size: size, dir: dir) }

        // Every workspace.
        for preset in WorkspacePreset.allCases where preset != .standard {
            controller.state.choose(preset)
            for size in sizes { await shootWindow(controller, "workspace-\(preset.rawValue)", size: size, dir: dir) }
        }
        controller.state.choose(.standard)

        // Panel states.
        await panelStates(controller, session: session, dir: dir, temp: temp)

        // The timeline's and the viewer's own states (W9 and W10 adopt `DiagnosticsParticipant`).
        for participant in participants(controller) {
            for state in participant.snapshotStates(session: session) where wants(state.name) {
                await state.prepare()
                await shootWindow(controller, state.name, size: sizes[0], dir: dir)
                state.restore()
            }
        }

        // Dialogs, light and dark.
        await dialogs(controller, session: session, dir: dir)

        // Auxiliary windows.
        let entries = MainMenu.shortcuts(in: NSApp.mainMenu ?? MainMenu.build())
        for appearance in ["dark", "light"] {
            await shootView(AnyView(SettingsView(settings: AppSettings(defaults: defaults), session: session, autosave: controller.autosave)
                .frame(width: 560, height: 360)), name: "window-settings-\(appearance)", appearance: appearance, dir: dir)
            await shootView(AnyView(ShortcutsView(entries: entries).frame(width: 560, height: 900)), name: "window-shortcuts-\(appearance)",
                            appearance: appearance, dir: dir)
        }
        log(dir, "done: \(count) images")
    }

    static func participants(_ controller: MainWindowController) -> [DiagnosticsParticipant] {
        let views: [AnyObject] = [controller.workspace.timeline, controller.workspace.viewerPanel.viewer]
        return views.compactMap { $0 as? DiagnosticsParticipant }
    }

    // MARK: States

    static func panelStates(_ controller: MainWindowController, session: EditorSession, dir: URL, temp: URL) async {
        let state = controller.state
        let small = sizes[0]

        // Effect Controls with every control kind (the probe effect), wide enough to see them all.
        if let title = session.composition?.layers.first(where: { $0.name == "PHASMA" }) {
            session.selectLayers([title.id])
            session.applyEffect(DemoProject.probeDescriptor.id)
            session.applyEffect("channel.invert")
            session.selectLayers([title.id])
            state.show(.effectControls)
            state.update { $0.leftWidth = 380 }
            await shootWindow(controller, "panel-effect-controls", size: sizes[1], dir: dir)
            // Two layers with the same effect: shared rows, mixed values shown as a dash.
            if let other = session.composition?.layers.first(where: { $0.name.hasPrefix("Motion that") }) {
                session.selectLayers([other.id])
                session.applyEffect(DemoProject.probeDescriptor.id)
                session.editComposition("Differ") { comp in
                    comp.updateLayer(other.id) { $0.effects[0].params["amount"] = .number(80) }
                }
                session.selectLayers([title.id, other.id])
                await shootWindow(controller, "panel-effect-controls-mixed", size: small, dir: dir, appearances: ["dark"])
            }
            // The panel alone, taller than any window: every row.
            let observer = controller.workspace.observer
            session.selectLayers([title.id])
            observer.refreshAll()
            let tall = AnyView(EffectControlsPanel(session: session, facts: observer.effectControls, state: state, editor: controller.editor,
                                                   pickPoint: controller.pointPicker).frame(width: 380, height: 1100))
            for appearance in ["dark", "light"] { await shootView(tall, name: "panel-effect-controls-all-\(appearance)", appearance: appearance, dir: dir) }
            let narrow = AnyView(EffectControlsPanel(session: session, facts: observer.effectControls, state: state, editor: controller.editor,
                                                     pickPoint: controller.pointPicker).frame(width: Theme.panelMinWidth, height: 700))
            await shootView(narrow, name: "panel-effect-controls-narrow-dark", appearance: "dark", dir: dir)
            state.update { $0.leftWidth = 300 }
        }

        // Expression Controls on a null: a Slider, an Angle, a Checkbox, a Point and a Color, each with its editor.
        if let nullID = session.newNullObject() {
            session.renameLayer(nullID, to: "Controller")
            for descriptor in ExpressionControls.descriptors {
                session.selectLayers([nullID])
                session.applyEffect(descriptor.id)
            }
            session.selectLayers([nullID])
            let observer = controller.workspace.observer
            observer.refreshAll()
            let panel = AnyView(EffectControlsPanel(session: session, facts: observer.effectControls, state: state, editor: controller.editor,
                                                    pickPoint: controller.pointPicker).frame(width: 380, height: 520))
            for appearance in ["dark", "light"] { await shootView(panel, name: "panel-expression-controls-\(appearance)", appearance: appearance, dir: dir) }
            session.editComposition("Remove Controller") { $0.removeLayers([nullID]) }
        }

        // The Tracker panel: idle, then placing a region on a movie, then after an analysis that lost the track.
        let tracker = { AnyView(TrackerPanel(session: session).frame(width: 300, height: 280)) }
        session.deselectAll()
        for appearance in ["dark", "light"] { await shootView(tracker(), name: "panel-tracker-idle-\(appearance)", appearance: appearance, dir: dir) }
        if let movie = session.composition?.layers.first(where: { layer in layer.source.assetID.flatMap(session.project.asset)?.kind == .video && !layer.switches.is3D }) {
            session.selectLayers([movie.id])
            session.startTracking()
            for appearance in ["dark", "light"] { await shootView(tracker(), name: "panel-tracker-region-\(appearance)", appearance: appearance, dir: dir) }
            var tracked = session.tracking
            tracked.isChoosingRegion = false
            tracked.path = (0..<48).map { TrackingState.TrackedPoint(time: MediaTime(seconds: Double($0) / 30), point: Vec2(200 + Double($0), 120)) }
            tracked.lossReason = "The track was lost at 00:00:01:18: the region left the picture."
            session.tracking = tracked
            await shootView(tracker(), name: "panel-tracker-analysed-dark", appearance: "dark", dir: dir)
            tracked.progress = 0.42
            session.tracking = tracked
            await shootView(tracker(), name: "panel-tracker-analysing-dark", appearance: "dark", dir: dir)
            session.resetTracking()
        }

        // Project panel: folders open, a search, missing footage.
        state.show(.project)
        if let folder = session.project.folders.first { session.selectedItemIDs = [folder.id] }
        await shootWindow(controller, "panel-project", size: small, dir: dir)
        state.projectSearch = "o"
        await shootWindow(controller, "panel-project-search", size: small, dir: dir, appearances: ["dark"])
        state.projectSearch = ""
        if let asset = session.project.assets.first {
            session.selectedItemIDs = [asset.id]
            await shootWindow(controller, "panel-project-footage", size: small, dir: dir, appearances: ["light"])
        }

        // Text panels with the title selected.
        if let title = session.composition?.layers.first(where: { $0.name == "PHASMA" }) { session.selectLayers([title.id]) }
        state.choose(.text)
        state.show(.character) // a tab behind Effect Controls in the Text workspace since Round 5B
        await shootWindow(controller, "panel-character-paragraph", size: small, dir: dir)
        state.choose(.standard)
        state.show(.align)
        if let ids = session.composition?.layers.prefix(3).map(\.id) { session.selectLayers(ids) }
        await shootWindow(controller, "panel-align", size: small, dir: dir, appearances: ["dark"])
        state.show(.info)
        if let title = session.composition?.layers.first(where: { $0.name == "PHASMA" }) { session.selectLayers([title.id]) }
        controller.workspace.viewerPanel.pointer.postForDiagnostics(PointerReadout.Sample(position: CGPoint(x: 960, y: 600), red: 238, green: 240, blue: 246, alpha: 255))
        await shootWindow(controller, "panel-info", size: small, dir: dir, appearances: ["dark"])
        state.show(.preview)

        // Effects & Presets with a search, and with a saved preset.
        session.saveAnimationPreset(named: "Title Rise")
        state.show(.effectsPresets)
        await shootWindow(controller, "panel-effects-presets", size: small, dir: dir, appearances: ["dark"])
        state.effectsSearch = "inv"
        await shootWindow(controller, "panel-effects-presets-search", size: small, dir: dir, appearances: ["light"])
        state.effectsSearch = ""

        // The render queue with a finished, a failed and a queued job.
        let queue = session.extras.renderQueue
        if let main = session.activeCompositionID {
            session.addToRenderQueue(main, range: .custom(TimeRange(start: .zero, duration: MediaTime(seconds: 0.5))),
                                     to: temp.appending(path: "Queue Check.mp4"))
            session.addToRenderQueue(main, settings: RenderPresets.proRes4444, to: URL(fileURLWithPath: "/nonexistent-folder/Main Title.mov"))
            for job in queue.jobs.dropLast(2) { queue.setQueued(job.id, false) }
            queue.render()
            await queue.waitUntilIdle()
            session.addToRenderQueue(main, settings: RenderSettings(movie: ExportSettings(videoCodec: .hevc)), to: temp.appending(path: "Main Title HEVC.mp4"))
        }
        state.show(.renderQueue)
        await shootWindow(controller, "panel-render-queue", size: small, dir: dir)
        state.show(.timeline)

        // The timeline with the title's transform open and its keys selected, then the graph editor.
        if let title = session.composition?.layers.first(where: { $0.name == "PHASMA" }), let compositionID = session.activeCompositionID {
            let timeline = controller.workspace.timeline
            session.selectLayers([title.id])
            timeline.outline.expandedLayers.insert(title.id)
            timeline.outline.expandedGroups.insert(GroupKey(layerID: title.id, path: PropertyPath(["transform"])))
            timeline.outlineDidChange()
            var selection = session.selection
            for (path, property) in title.animatedProperties() {
                let address = PropertyAddress(compositionID: compositionID, layerID: title.id, path: path)
                selection.properties.insert(address)
                for key in property.keyframes { selection.keyframes.insert(KeyframeRef(address: address, keyframeID: key.id)) }
            }
            session.selection = selection
            timeline.refresh()
            if let row = timeline.rows.firstIndex(where: { $0.layerID == title.id && $0.kind == .layer }) { timeline.scroll(toY: timeline.metrics.rowTops[row]) }
            await shootWindow(controller, "state-timeline-keys", size: small, dir: dir)
            timeline.showsGraphEditor = true
            await shootWindow(controller, "state-graph-editor", size: small, dir: dir)
            timeline.showsGraphEditor = false
            timeline.outline = OutlineState()
            timeline.outlineDidChange()
            session.selectLayers([title.id])

            // A shape tool chosen with a layer selected: the toolbar says what a drag makes.
            session.tool = .ellipse
            await shootWindow(controller, "state-shape-tool", size: small, dir: dir)
            session.tool = .selection

            // Text being typed in place, with a selection.
            if let text = session.composition?.layers.first(where: { $0.source.text != nil && $0.name.hasPrefix("Motion") }) {
                let viewer = controller.workspace.viewerPanel.viewer
                viewer.controller.beginEditing(layerID: text.id)
                viewer.controller.textController?.select(0..<6)
                await shootWindow(controller, "state-text-editing", size: small, dir: dir)
                viewer.controller.endTextEditing(commit: false)
            }
        }

        // Maximized viewer, a collapsed group, the left column hidden.
        state.toggleMaximized(.center)
        await shootWindow(controller, "state-maximized", size: small, dir: dir, appearances: ["dark"])
        state.toggleMaximized(nil)
        state.toggleCollapsed(.rightBottom)
        state.toggleCollapsed(.left)
        await shootWindow(controller, "state-collapsed", size: small, dir: dir, appearances: ["dark"])
        state.toggleCollapsed(.rightBottom)
        state.toggleCollapsed(.left)

        // A problem in the status bar, safe margins on.
        session.viewerState.showsSafeMargins = true
        session.statusMessage = "“Shot 3.mov” is missing. Relink it from the Project panel."
        await shootWindow(controller, "state-guides-status", size: small, dir: dir, appearances: ["light"])
        session.viewerState.showsSafeMargins = false

        // No layer selected: empty Effect Controls.
        session.deselectAll()
        state.show(.effectControls)
        await shootWindow(controller, "panel-effect-controls-empty", size: small, dir: dir, appearances: ["dark"])
        state.show(.project)
    }

    static func dialogs(_ controller: MainWindowController, session: EditorSession, dir: URL) async {
        guard let composition = session.composition else { return }
        let title = composition.layers.first { $0.name == "PHASMA" }
        let solid = composition.layers.first { if case .solid = $0.source { !$0.switches.isAdjustment } else { false } }
        if let title {
            session.selectLayers([title.id])
            var selection = session.selection
            for key in title.transform.opacity.keyframes {
                selection.keyframes.insert(KeyframeRef(address: PropertyAddress(compositionID: composition.id, layerID: title.id, path: .opacity), keyframeID: key.id))
            }
            selection.properties = [PropertyAddress(compositionID: composition.id, layerID: title.id, path: .opacity)]
            session.selection = selection
            session.copySelection()
        }
        var list: [(String, WorkspaceDialog)] = [
            ("dialog-new-composition", .newComposition), ("dialog-composition-settings", .compositionSettings(composition.id)),
            ("dialog-solid", .solidSettings(solid?.id)), ("dialog-time-stretch", .timeStretch), ("dialog-go-to-time", .goToTime),
            ("dialog-keyframe-velocity", .keyframeVelocity), ("dialog-keyframe-interpolation", .keyframeInterpolation),
            ("dialog-precompose", .precompose), ("dialog-sequence-layers", .sequenceLayers), ("dialog-paste-attributes", .pasteAttributes),
            ("dialog-expression", .expression), ("dialog-save-preset", .savePreset),
        ]
        if let title { list.append(("dialog-rename-layer", .renameLayer(title.id))) }
        if let asset = session.project.assets.first(where: \.hasVideo) { list.append(("dialog-interpret-footage", .interpretFootage(asset.id))) }
        if let job = session.extras.renderQueue.jobs.first { list.append(("dialog-output-settings", .outputSettings(job.id))) }
        for (name, dialog) in list where wants(name) {
            for appearance in ["dark", "light"] { await shootView(controller.dialogView(dialog), name: "\(name)-\(appearance)", appearance: appearance, dir: dir) }
        }
    }

    // MARK: Capture

    static func settle(_ controller: MainWindowController, frames: Int = 6) async {
        for _ in 0..<frames {
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            controller.window?.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    /// Waits (up to ten seconds: the first frame compiles pipelines) for the viewer to show a frame.
    static func waitForPicture(_ controller: MainWindowController) async {
        let viewer = controller.workspace.viewerPanel.viewer.viewer
        for _ in 0..<200 where viewer.currentFrame == nil { try? await Task.sleep(for: .milliseconds(50)) }
    }

    static func shootWindow(_ controller: MainWindowController, _ name: String, size: NSSize, dir: URL, appearances: [String] = ["dark", "light"]) async {
        guard wants(name), let window = controller.window else { return }
        window.setContentSize(size)
        for appearance in appearances {
            let look = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
            NSApp.appearance = look
            window.appearance = look
            await settle(controller)
            let label = "\(name)-\(Int(size.width))-\(appearance)"
            let pictures = await viewerPictures(in: window)
            if let image = capture(window: window, viewerPictures: pictures) {
                write(image, to: dir.appendingPathComponent("\(label).png"))
                count += 1
            }
        }
    }

    static func shootView(_ content: AnyView, name: String, appearance: String, dir: URL) async {
        guard wants(name) else { return }
        let look = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
        NSApp.appearance = look
        let host = NSHostingView(rootView: content.background(Theme.surface))
        host.appearance = look
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: CGPoint(x: -30_000, y: -30_000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = look
        window.contentView = host
        window.orderFrontRegardless()
        for _ in 0..<6 {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try? await Task.sleep(for: .milliseconds(40))
        }
        if let rep = rep(for: host) {
            write(rep, to: dir.appendingPathComponent("\(name).png"))
            count += 1
        }
        window.orderOut(nil)
    }

    /// Each visible composition viewer's own offscreen drawing (stage, picture, overlays, rulers and
    /// footer), by view.
    static func viewerPictures(in window: NSWindow) async -> [ObjectIdentifier: CGImage] {
        var result: [ObjectIdentifier: CGImage] = [:]
        func viewers(_ view: NSView) -> [CompositionViewerView] {
            if view.isHiddenOrHasHiddenAncestor { return [] }
            return (view as? CompositionViewerView).map { [$0] } ?? view.subviews.flatMap(viewers)
        }
        for viewer in viewers(window.contentView?.superview ?? NSView()) where viewer.bounds.width > 0 {
            // Bounded: a drawing that doesn't finish in time leaves the viewer to what cacheDisplay sees.
            let box = ImageBox()
            Task { box.image = try? await viewer.snapshotImage() }
            let deadline = CACurrentMediaTime() + 3
            while box.image == nil, CACurrentMediaTime() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
            if let image = box.image { result[ObjectIdentifier(viewer)] = image }
        }
        return result
    }

    /// The window's frame view (title bar and toolbar included) with the viewers' and the timeline's
    /// own offscreen drawings composited in (`cacheDisplay` can't see Metal).
    static func capture(window: NSWindow, viewerPictures: [ObjectIdentifier: CGImage] = [:]) -> NSBitmapImageRep? {
        guard let content = window.contentView else { return nil }
        let root = content.superview ?? content
        guard let rep = rep(for: root), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        func place(_ view: NSView, _ rect: CGRect) -> CGRect {
            let r = view.convert(rect, to: root)
            return CGRect(x: r.minX, y: root.isFlipped ? root.bounds.height - r.maxY : r.minY, width: r.width, height: r.height)
        }
        func visit(_ view: NSView) {
            if view.isHiddenOrHasHiddenAncestor { return }
            if let viewer = view as? CompositionViewerView, let drawn = viewerPictures[ObjectIdentifier(viewer)] {
                context.cgContext.interpolationQuality = .high
                context.cgContext.draw(drawn, in: place(viewer, viewer.bounds))
                return
            }
            if let snapshotting = view as? OffscreenSnapshotting, let image = snapshotting.snapshotImage(scale: 2) {
                context.cgContext.draw(image, in: place(view, view.bounds))
                return
            }
            view.subviews.forEach(visit)
        }
        visit(root)
        context.flushGraphics()
        return rep
    }

    static func rep(for view: NSView) -> NSBitmapImageRep? {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2), pixelsHigh: Int(bounds.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = bounds.size
        view.cacheDisplay(in: bounds, to: rep)
        return rep
    }

    static func write(_ rep: NSBitmapImageRep, to url: URL) {
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    static func log(_ dir: URL, _ line: String) {
        let url = dir.appendingPathComponent("snapshot.log")
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        try? (old + line + "\n").write(to: url, atomically: true, encoding: .utf8)
    }
}

extension PointerReadout {
    /// Shows a reading without a pointer (diagnostics).
    func postForDiagnostics(_ sample: Sample?) { post(sample) }
}

extension TimelinePanelView: OffscreenSnapshotting {}
