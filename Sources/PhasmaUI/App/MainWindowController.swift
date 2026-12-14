// OWNER: Shell workstream (W8). The one main window: the workspace, a slim unified toolbar (the tools with
// their keys, snapping, the workspace switcher, the render queue), the title with the project name and
// edited dot, the sheets, panel focus, and the document commands (new, open, save, save as, increment and
// save, revert, autosave, the unsaved-changes prompts). Pattern from Kinema's MainWindowController.
import AppKit
import Observation
import PhasmaCore
import PhasmaEngine
import PhasmaMedia
import SwiftUI
import UniformTypeIdentifiers

@MainActor
public final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, DocumentHost {
    public private(set) var session: EditorSession
    public let state: WorkspaceState
    public let actions: WorkspaceActions
    public private(set) var workspace: WorkspaceView!
    public private(set) var autosave: Autosave
    let editor: ParameterEditor
    let pointPicker = PointPicker()
    private var sheet: NSWindow?
    /// The toolbar's tools (pointed at the new session when the project is replaced).
    private var toolsHost: NSHostingView<ToolPalette>?
    private var auxiliary: [String: NSWindow] = [:]
    /// Window ▸ Tracker.
    private(set) var tracker: NSPanel?
    private var firstResponderObservation: NSKeyValueObservation?
    /// True once the person chose not to save (closing then quitting doesn't ask twice).
    public private(set) var discarded = false
    public static let projectType = UTType(exportedAs: ProjectFile.typeIdentifier, conformingTo: .package)
    private let recoveryDirectory: URL

    public init(session: EditorSession, frame: NSRect = NSRect(x: 0, y: 0, width: 1440, height: 900), showsToolbar: Bool = true,
                layoutDefaults: UserDefaults = .standard, recoveryDirectory: URL = Autosave.defaultRecoveryDirectory, autosaves: Bool = true) {
        self.session = session
        state = WorkspaceState(defaults: layoutDefaults)
        actions = WorkspaceActions(session: session)
        editor = ParameterEditor(session: session)
        self.recoveryDirectory = recoveryDirectory
        autosave = Autosave(session: session, recoveryDirectory: recoveryDirectory, isEnabled: autosaves)
        let window = LaunchStages.measure("window") {
            NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        }
        window.minSize = NSSize(width: 1100, height: 680)
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.titlebarSeparatorStyle = .line
        super.init(window: window)
        window.delegate = self
        LaunchStages.measure("workspace") { buildWorkspace() }
        if showsToolbar { LaunchStages.measure("toolbar") { installToolbar(window) } }
        trackTitle()
        trackDialogs()
        autosave.start()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("MainWindowController is created in code") }

    /// (Re)builds the workspace for the current session.
    private func buildWorkspace() {
        actions.session = session
        actions.host = self
        ParentMenuFiller.shared.session = session
        PresetMenuFiller.shared.session = session
        let observer = SessionObserver(session: session)
        let workspace = WorkspaceView(session: session, state: state, observer: observer)
        state.follow(session)
        self.workspace = workspace
        workspace.makePanel = { [weak self] panel in self?.makePanel(panel) ?? NSView() }
        pointPicker.session = session
        toolsHost?.rootView = ToolPalette(session: session, facts: observer.selection)
        window?.contentView = workspace
        // The end of the responder chain: window → this controller → the actions.
        nextResponder = actions
        firstResponderObservation = window?.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
            MainActor.assumeIsolated {
                guard let self, let view = window.firstResponder as? NSView, let panel = self.workspace.panel(containing: view) else { return }
                if self.state.focusedPanel != panel { self.state.focusedPanel = panel }
            }
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.workspace.timeline)
        }
    }

    /// The view for a panel (the viewer and timeline are made by the workspace itself).
    func makePanel(_ panel: PanelKind) -> NSView {
        let observer = workspace.observer
        let view: AnyView
        switch panel {
        case .project: view = AnyView(ProjectPanel(session: session, facts: observer.project, state: state, actions: actions))
        case .effectControls:
            view = AnyView(EffectControlsPanel(session: session, facts: observer.effectControls, state: state, editor: editor, pickPoint: pointPicker))
        case .effectsPresets: view = AnyView(EffectsPresetsPanel(session: session, state: state))
        case .character: view = AnyView(CharacterPanel(session: session, facts: observer.selection))
        case .paragraph: view = AnyView(ParagraphPanel(session: session, facts: observer.selection))
        case .align: view = AnyView(AlignPanel(session: session, state: state, facts: observer.selection))
        case .preview: view = AnyView(PreviewPanel(session: session, facts: observer.selection))
        case .renderQueue: view = AnyView(RenderQueuePanel(session: session, state: state, actions: actions))
        case .info: return InfoPanelView(session: session, facts: observer.selection, pointer: workspace.viewerPanel.pointer)
        case .composition: return workspace.viewerPanel
        case .timeline: return workspace.timeline
        }
        let host = ProbedHostingView(rootView: view, probe: panel.title)
        // Character and Paragraph format the characters selected in the viewer: pressing their
        // controls keeps the text being edited, and its selected range, alive.
        if panel == .character || panel == .paragraph { TextEditingFocus.addFormattingRegion(host) }
        return host
    }

    // MARK: Toolbar

    private func installToolbar(_ window: NSWindow) {
        let toolbar = NSToolbar(identifier: "PhasmaMain")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unifiedCompact
    }

    private static let toolsItem = NSToolbarItem.Identifier("tools")
    private static let workspaceItem = NSToolbarItem.Identifier("workspace")
    private static let queueItem = NSToolbarItem.Identifier("queue")

    public func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Self.toolsItem, .flexibleSpace, Self.workspaceItem, Self.queueItem]
    }

    public func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }

    public func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: identifier)
        switch identifier {
        case Self.toolsItem:
            let host = NSHostingView(rootView: ToolPalette(session: session, facts: workspace.observer.selection))
            host.frame.size = host.fittingSize
            toolsHost = host
            item.view = host
            item.label = "Tools"
        case Self.workspaceItem:
            let host = NSHostingView(rootView: WorkspaceSwitcher(state: state))
            host.frame.size = host.fittingSize
            item.view = host
            item.label = "Workspace"
        case Self.queueItem:
            item.label = "Render Queue"
            item.image = NSImage(systemSymbolName: "film.stack", accessibilityDescription: "Render Queue")
            item.toolTip = "Add to the render queue (⌘M)"
            item.action = Command.addToRenderQueue.selector
            item.isBordered = true
        default:
            return nil
        }
        return item
    }

    // MARK: Title

    /// The project's name for the title: the file's, else the project's (read from the observer's
    /// narrow fact, so a drag that changes the project every mouse move doesn't retitle the window).
    private var displayName: String {
        session.fileURL.map { $0.deletingPathExtension().lastPathComponent } ?? {
            let name = workspace.observer.project.projectName
            return name.isEmpty ? "Untitled" : name
        }()
    }

    /// Follows narrow facts only (not every drag preview).
    private func trackTitle() {
        withObservationTracking {
            let title = displayName
            let subtitle = workspace.observer.selection.compositionName ?? ""
            let edited = session.hasUnsavedChanges
            let url = session.fileURL
            if window?.title != title { window?.title = title }
            if window?.subtitle != subtitle { window?.subtitle = subtitle }
            if window?.isDocumentEdited != edited { window?.isDocumentEdited = edited }
            if window?.representedURL != url { window?.representedURL = url }
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.trackTitle() } }
        }
    }

    // MARK: Sheets

    private func trackDialogs() {
        withObservationTracking {
            _ = state.dialog
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.presentDialog()
                    self?.trackDialogs()
                }
            }
        }
    }

    private func presentDialog() {
        if let sheet, state.dialog == nil {
            window?.endSheet(sheet)
            self.sheet = nil
            return
        }
        guard let dialog = state.dialog, sheet == nil, let window else { return }
        let controller = NSHostingController(rootView: dialogView(dialog))
        controller.sizingOptions = [.preferredContentSize]
        let panel = NSWindow(contentViewController: controller)
        panel.styleMask = [.titled]
        sheet = panel
        window.beginSheet(panel) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.sheet = nil
                if self?.state.dialog != nil { self?.state.dialog = nil }
            }
        }
    }

    /// The SwiftUI view for a dialog (also used by the snapshot runner).
    public func dialogView(_ dialog: WorkspaceDialog) -> AnyView {
        Dialogs.view(for: dialog, session: session, state: state, close: { [weak self] in self?.state.dialog = nil })
    }

    func showAuxiliary(_ key: String, title: String, size: NSSize, content: AnyView) {
        if let existing = auxiliary[key] { existing.makeKeyAndOrderFront(nil); return }
        let controller = NSHostingController(rootView: content)
        let panel = NSWindow(contentViewController: controller)
        panel.title = title
        panel.styleMask = [.titled, .closable, .resizable]
        panel.setContentSize(size)
        panel.isReleasedWhenClosed = false
        panel.center()
        auxiliary[key] = panel
        panel.makeKeyAndOrderFront(nil)
    }

    /// Window ▸ Tracker: a floating panel beside the window (it follows the open project).
    public func showTracker() {
        if let tracker, tracker.isVisible { tracker.makeKeyAndOrderFront(nil); return }
        let panel = tracker ?? {
            let made = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 260), styleMask: [.titled, .closable, .resizable, .utilityWindow],
                               backing: .buffered, defer: true)
            made.title = "Tracker"
            made.isFloatingPanel = true
            made.hidesOnDeactivate = true
            made.becomesKeyOnlyIfNeeded = true
            made.isReleasedWhenClosed = false
            made.setFrameAutosaveName("PhasmaTracker")
            return made
        }()
        panel.contentView = NSHostingView(rootView: TrackerPanel(session: session))
        if tracker == nil, panel.frame.origin == .zero, let window {
            panel.setFrameTopLeftPoint(NSPoint(x: window.frame.maxX - 320, y: window.frame.maxY - 80))
        }
        tracker = panel
        panel.orderFront(nil)
    }

    public func showShortcuts() {
        let entries = MainMenu.shortcuts(in: NSApp.mainMenu ?? MainMenu.build())
        showAuxiliary("shortcuts", title: "Keyboard Shortcuts", size: NSSize(width: 560, height: 640), content: AnyView(ShortcutsView(entries: entries)))
    }

    public func showSettings() {
        showAuxiliary("settings", title: "Settings", size: NSSize(width: 560, height: 440),
                      content: AnyView(SettingsView(settings: AppSettings.shared, session: session, autosave: autosave)))
    }

    // MARK: Documents

    /// Asks to save unsaved changes before `verb` ("Close", "Open"); runs `then` unless cancelled.
    public func confirmDiscard(_ verb: String, onCancel: (() -> Void)? = nil, then: @escaping () -> Void) {
        guard session.hasUnsavedChanges, let window else { then(); return }
        let alert = NSAlert()
        alert.messageText = "Save changes to “\(displayName)” before you \(verb.lowercased())?"
        alert.informativeText = "If you don't save, your changes since the last save are lost."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Don't Save")
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch response {
                case .alertFirstButtonReturn: if self.save(as: false) { then() } else { onCancel?() }
                case .alertThirdButtonReturn:
                    self.discarded = true
                    self.autosave.discardSnapshots()
                    then()
                default: onCancel?()
                }
            }
        }
    }

    public func newProject() {
        confirmDiscard("Make a new project") { [weak self] in
            guard let self else { return }
            self.replaceSession(EditorSession(services: self.session.services, usesAudioDevice: self.session.usesAudioDeviceHint))
        }
    }

    public func open(_ url: URL) {
        confirmDiscard("Open") { [weak self] in
            guard let self else { return }
            let next = EditorSession(services: self.session.services, usesAudioDevice: self.session.usesAudioDeviceHint)
            do {
                try next.open(url)
                self.replaceSession(next)
                if next.usesProxies, let missing = next.project.assets.first(where: next.isProxyMissing) {
                    next.statusMessage = "The proxy for “\(missing.name)” is missing, so its original is shown."
                }
                NSDocumentController.shared.noteNewRecentDocumentURL(url)
                self.offerRecovery(for: url)
            } catch {
                self.session.statusMessage = "\(error)"
                self.showError(error)
            }
        }
    }

    func replaceSession(_ next: EditorSession) {
        session.preview.pause()
        autosave.stop()
        session = next
        autosave = Autosave(session: next, recoveryDirectory: recoveryDirectory, isEnabled: autosave.isEnabled)
        discarded = false
        buildWorkspace()
        trackTitle()
        autosave.start()
        if let tracker { tracker.contentView = NSHostingView(rootView: TrackerPanel(session: next)) }
    }

    @discardableResult
    public func save(as saveAs: Bool) -> Bool {
        var url = saveAs ? nil : session.fileURL
        if url == nil {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [Self.projectType]
            panel.nameFieldStringValue = displayName
            guard panel.runModal() == .OK, let chosen = panel.url else { return false }
            url = chosen
        }
        guard let url else { return false }
        do {
            try session.save(to: url)
            autosave.discardSnapshots()
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
            session.statusMessage = "Saved “\(url.deletingPathExtension().lastPathComponent)”."
            trackTitle()
            return true
        } catch {
            showError(error)
            return false
        }
    }

    /// File ▸ Increment and Save: "Title 2.phasma" beside the current file, which stays as it was.
    public func incrementAndSave() {
        guard let current = session.fileURL else { return }
        let base = current.deletingPathExtension().lastPathComponent
        let folder = current.deletingLastPathComponent()
        let names = Set(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).map { ($0 as NSString).deletingPathExtension })
        let next = Project.nextName(base, among: names)
        let url = folder.appending(path: "\(next).\(ProjectFile.fileExtension)")
        do {
            try session.save(to: url)
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
            session.statusMessage = "Saved “\(next)”."
            trackTitle()
        } catch { showError(error) }
    }

    public func revert() {
        guard let url = session.fileURL, let window else { return }
        let alert = NSAlert()
        alert.messageText = "Revert to the saved “\(displayName)”?"
        alert.informativeText = "Your changes since the last save are lost."
        alert.addButton(withTitle: "Revert")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self, response == .alertFirstButtonReturn else { return }
                let next = EditorSession(services: self.session.services, usesAudioDevice: self.session.usesAudioDeviceHint)
                do {
                    try next.open(url)
                    self.replaceSession(next)
                } catch { self.showError(error) }
            }
        }
    }

    /// After opening `url`: a newer autosave inside it is offered back.
    func offerRecovery(for url: URL) {
        guard let item = Autosave.recoverable(in: recoveryDirectory, savedProjects: [url]).first(where: { $0.savedURL == url }), let window else { return }
        let alert = NSAlert()
        alert.messageText = "Recover the autosaved version of “\(item.name)”?"
        alert.informativeText = "Phasma saved changes on \(item.date.formatted(date: .abbreviated, time: .shortened)) that are newer than the file."
        alert.addButton(withTitle: "Recover")
        alert.addButton(withTitle: "Keep the Saved Version")
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                if response == .alertFirstButtonReturn {
                    do { try Autosave.recover(item, into: self.session) } catch { self.showError(error) }
                } else {
                    try? FileManager.default.removeItem(at: item.snapshotURL)
                }
            }
        }
    }

    /// At launch: untitled projects that were never saved.
    func offerUntitledRecovery() {
        guard let item = Autosave.recoverable(in: recoveryDirectory).first(where: { $0.savedURL == nil }), let window else { return }
        let alert = NSAlert()
        alert.messageText = "Recover “\(item.name)”?"
        alert.informativeText = "Phasma quit before this project was saved. Its last autosave is from \(item.date.formatted(date: .abbreviated, time: .shortened))."
        alert.addButton(withTitle: "Recover")
        alert.addButton(withTitle: "Discard")
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                if response == .alertFirstButtonReturn {
                    do { try Autosave.recover(item, into: self.session) } catch { self.showError(error) }
                } else {
                    try? FileManager.default.removeItem(at: item.snapshotURL)
                }
            }
        }
    }

    func showError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "\(error)"
        if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    // MARK: Window

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard session.hasUnsavedChanges, !discarded else { return true }
        confirmDiscard("Close") { [weak self] in
            self?.discarded = true
            self?.window?.close()
        }
        return false
    }

    public func windowDidBecomeKey(_ notification: Notification) {
        workspace?.observer.recheckMissingFiles()
    }
}

extension EditorSession {
    /// Whether this session's preview may open a sound device (diagnostics and tests never do).
    var usesAudioDeviceHint: Bool { !Diagnostics.isRunning }
}
