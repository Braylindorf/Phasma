// OWNER: Shell workstream (W8). The end of the window's responder chain: every menu item, toolbar item and
// key that no focused view took arrives here as its command's selector (see `Command`). It validates
// through the session (a disabled item's tooltip says why), runs the session's headless commands, and
// does the parts that need the window: open and save panels, sheets, alerts, panels.
import AppKit
import PhasmaCore
import PhasmaEngine
import PhasmaMedia
import UniformTypeIdentifiers

/// What the actions need from the window controller (documents and panels).
@MainActor
protocol DocumentHost: AnyObject {
    var window: NSWindow? { get }
    var session: EditorSession { get }
    var state: WorkspaceState { get }
    var workspace: WorkspaceView! { get }
    func newProject()
    func open(_ url: URL)
    func save(as: Bool) -> Bool
    func incrementAndSave()
    func revert()
    func showShortcuts()
    func showSettings()
    func showTracker()
}

@MainActor
public final class WorkspaceActions: NSResponder, NSMenuItemValidation, NSToolbarItemValidation {
    var session: EditorSession
    weak var host: DocumentHost?
    /// The app's settings (tests give their own).
    var settings: AppSettings = .shared
    private var lastReveal: (command: Command, time: TimeInterval)?

    init(session: EditorSession) {
        self.session = session
        super.init()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("WorkspaceActions is created in code") }

    var state: WorkspaceState? { host?.state }
    /// The composition viewer showing (View menu zoom commands reach it when it isn't focused).
    var viewer: CompositionViewerView? { host?.workspace.viewerPanel.viewer }
    var window: NSWindow? { host?.window }

    // MARK: Validation

    /// Why `command` can't run now, adding the workspace's own reasons to the session's.
    func problem(for command: Command, argument: String?) -> String? {
        if (command == .undoEdit || command == .redoEdit), let text = editingText {
            return (command == .undoEdit ? text.undoManager?.canUndo : text.undoManager?.canRedo) == true ? nil : "There is nothing to undo in this field."
        }
        return session.problem(for: command, argument: argument)
    }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(togglePlaybackStatistics(_:)) {
            item.state = settings.showsPlaybackStatistics ? .on : .off
            return true
        }
        guard let command = Command(selector: item.action) else { return true }
        let argument = item.representedObject as? String
        if let title = session.dynamicTitle(for: command) { item.title = editingText == nil ? title : (command == .undoEdit ? "Undo" : "Redo") }
        item.state = isChecked(command, argument: argument) ? .on : .off
        let problem = problem(for: command, argument: argument)
        item.toolTip = problem
        return problem == nil
    }

    public func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        guard let command = Command(selector: item.action) else { return true }
        let problem = problem(for: command, argument: nil)
        item.toolTip = problem ?? item.label
        return problem == nil
    }

    func isChecked(_ command: Command, argument: String?) -> Bool {
        guard let state else { return session.isChecked(command, argument: argument) }
        switch command {
        case .workspace: return argument == state.preset.rawValue
        case .showPanel: return argument.flatMap(PanelKind.init(rawValue:)).map(state.isVisible) ?? false
        case .toggleGraphEditor: return host?.workspace.timeline.showsGraphEditor ?? false
        default: return session.isChecked(command, argument: argument)
        }
    }

    // MARK: Running

    /// Every command's selector lands here (see WorkspaceActions+Selectors.swift).
    func run(_ command: Command, _ sender: Any?) {
        let argument = (sender as? NSMenuItem)?.representedObject as? String ?? (sender as? ArgumentCarrier)?.argument
        perform(command, argument: argument)
    }

    /// Runs `command` as if chosen from the menu (panels' buttons call this).
    func perform(_ command: Command, argument: String? = nil) {
        guard problem(for: command, argument: argument) == nil else {
            if let problem = problem(for: command, argument: argument) { session.statusMessage = problem }
            return
        }
        BenchProbe.measure("command \(command.rawValue)") { dispatch(command, argument: argument) }
    }

    /// The text view being typed in, if any (it keeps its own undo while editing).
    private var editingText: NSTextView? {
        guard let text = window?.firstResponder as? NSTextView, text.isEditable else { return nil }
        return text
    }

    private func dispatch(_ command: Command, argument: String?) {
        if command == .undoEdit || command == .redoEdit, let text = editingText {
            if command == .undoEdit { text.undoManager?.undo() } else { text.undoManager?.redo() }
            return
        }
        switch command {
        case .showAbout: NSApp.orderFrontStandardAboutPanel(nil)
        case .showSettings: host?.showSettings()
        case .showShortcuts: host?.showShortcuts()
        case .newProject: host?.newProject()
        case .openProject: openProject()
        case .saveProject: _ = host?.save(as: false)
        case .saveProjectAs: _ = host?.save(as: true)
        case .incrementAndSave: host?.incrementAndSave()
        case .revertProject: host?.revert()
        case .importFile, .importMultiple: importFiles()
        case .importImageSequence: importImageSequence()
        case .replaceFootage: if let asset = session.selectedAssets.first { replaceFootage(asset.id) }
        case .relinkFootage:
            if let missing = session.selectedAssets.first(where: session.isMissing) ?? session.project.assets.first(where: session.isMissing) { relink(missing.id) }
        case .interpretFootage: if let asset = session.selectedAssets.first { state?.dialog = .interpretFootage(asset.id) }
        case .revealInFinder:
            let url = session.selectedAssets.first?.url ?? session.leadLayer?.source.assetID.flatMap(session.project.asset)?.url
            revealInFinder(url)
        case .delete:
            if !session.selectedItemIDs.isEmpty && session.selection.isEmpty { confirmDelete(session.selectedItemIDs) } else { session.perform(.delete) }
        case .pasteAttributes: state?.dialog = .pasteAttributes
        case .newComposition: state?.dialog = .newComposition
        case .compositionSettings: if let id = session.activeCompositionID { state?.dialog = .compositionSettings(id) }
        case .addToRenderQueue: addToRenderQueue()
        case .saveFrameAs: saveFrameAs()
        case .takeSnapshot: Task { await session.takeSnapshot() }
        case .goToTime: state?.dialog = .goToTime
        case .newSolid: state?.dialog = .solidSettings(nil)
        case .layerSettings:
            guard let layer = session.leadLayer else { return }
            if case .solid = layer.source { state?.dialog = .solidSettings(layer.id) } else { state?.dialog = .renameLayer(layer.id) }
        case .renameLayer: if let layer = session.leadLayer { state?.dialog = .renameLayer(layer.id) }
        case .timeStretch: state?.dialog = .timeStretch
        case .precompose: state?.dialog = .precompose
        case .showEffectControls: state?.show(.effectControls)
        case .saveAnimationPreset: state?.dialog = .savePreset
        case .applyAnimationPreset:
            if argument == nil { state?.show(.effectsPresets); state?.effectsSearchFocus += 1 } else { session.perform(command, argument: argument) }
        case .keyframeInterpolation: state?.dialog = .keyframeInterpolation
        case .keyframeVelocity: state?.dialog = .keyframeVelocity
        case .sequenceLayers: state?.dialog = .sequenceLayers
        case .addExpression: state?.dialog = .expression
        case .revealAnimated, .revealMasks:
            // UU and MM (the key twice quickly) reveal modified properties and every mask property, as
            // in After Effects.
            let now = ProcessInfo.processInfo.systemUptime
            let twice = lastReveal?.command == command && now - (lastReveal?.time ?? 0) < 0.45
            lastReveal = twice ? nil : (command, now)
            let adding = argument == "add"
            if twice { session.reveal(command == .revealAnimated ? .modified : .masks, adding: adding) } else { session.perform(command, argument: argument) }
        case .zoomIn: viewer?.zoomIn(nil)
        case .zoomOut: viewer?.zoomOut(nil)
        case .zoomToFit: viewer?.zoomToFit(nil)
        case .zoomTo100: viewer?.zoomTo100(nil)
        case .toggleGraphEditor: host?.workspace.timeline.toggleGraphEditor(nil)
        case .toggleSwitchesModes: host?.workspace.timeline.toggleSwitchesModes(nil)
        case .zoomTimeIn: host?.workspace.timeline.zoomTimeIn(nil)
        case .zoomTimeOut: host?.workspace.timeline.zoomTimeOut(nil)
        case .toggleTimeFit: host?.workspace.timeline.toggleTimeFit(nil)
        case .exportLottie: exportLottie()
        case .importSVGAsShapes: importSVGAsShapeLayers()
        case .attachProxy: attachProxy()
        case .showTracker: host?.showTracker()
        case .trackMotion:
            session.perform(command, argument: argument)
            host?.showTracker()
        case .workspace: if let preset = argument.flatMap(WorkspacePreset.init(rawValue:)) { state?.choose(preset) }
        case .resetWorkspace: state?.resetLayout()
        case .showPanel:
            guard let panel = argument.flatMap(PanelKind.init(rawValue:)), let state else { return }
            if state.isVisible(panel), panel != .composition, panel != .timeline { state.close(panel) } else { state.show(panel) }
            if panel == .effectsPresets { state.effectsSearchFocus += 1 }
        case .maximizePanel: maximizeUnderPointer()
        default:
            session.perform(command, argument: argument)
        }
    }

    // MARK: Keys no view took

    /// 0 on the numeric keypad: Cache and Play, as After Effects' RAM preview key. (The menu bar can't
    /// tell the keypad's 0 from the main keyboard's, so it is taken here, at the end of the chain.)
    public override func keyDown(with event: NSEvent) {
        if event.keyCode == 82, event.modifierFlags.contains(.numericPad) || event.charactersIgnoringModifiers == "0" {
            perform(.cacheAndPlay)
            return
        }
        super.keyDown(with: event)
    }

    // MARK: Flows that need the window

    func openProject() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [MainWindowController.projectType]
        panel.treatsFilePackagesAsDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        host?.open(url)
    }

    func importFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = MediaLibrary.importableTypes + [.folder, .json] + [UTType(filenameExtension: "lottie")].compactMap { $0 }
        panel.message = "Choose files or folders to import."
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        let folder = selectedFolder
        Task { await session.importItems(urls, into: folder) }
    }

    /// File ▸ Import ▸ SVG As Shape Layers…: the artwork's layers into the active composition.
    func importSVGAsShapeLayers() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.svg]
        panel.message = "Choose an SVG file. Its layers are added to “\(session.composition?.name ?? "the composition")”."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await session.importSVGAsShapeLayers(at: url) }
    }

    /// File ▸ Proxy ▸ Attach Proxy…: a movie the person made, for the selected footage.
    func attachProxy() {
        guard let asset = session.selectedMovies.first else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie]
        panel.directoryURL = asset.url.deletingLastPathComponent()
        panel.message = "Choose a lighter movie of the same length to edit “\(asset.name)” with."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await session.attachProxy(url, to: asset.id) }
    }

    /// File ▸ Export ▸ Lottie Animation…: the active composition as Lottie JSON.
    func exportLottie() {
        guard let composition = session.composition else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(composition.name).json"
        panel.directoryURL = session.fileURL?.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await session.exportLottie(to: url) }
    }

    func importImageSequence() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Choose the first image of a numbered sequence."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let rate = session.composition?.frameRate ?? .fps30
        let folder = selectedFolder
        Task { await session.importItems([], sequences: [url], sequenceRate: rate, into: folder) }
    }

    /// The selected folder in the Project panel, where imports go.
    private var selectedFolder: UUID? {
        session.project.folders.first { session.selectedItemIDs.contains($0.id) }?.id
    }

    func replaceFootage(_ assetID: UUID) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = MediaLibrary.importableTypes
        panel.message = "Choose the file to use instead of “\(session.project.asset(assetID)?.name ?? "")”."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do { try await session.replaceFootage(assetID, with: url) } catch { session.statusMessage = "\(error)" }
            host?.workspace.observer.recheckMissingFiles()
        }
    }

    func relink(_ assetID: UUID) {
        guard let asset = session.project.asset(assetID) else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = MediaLibrary.importableTypes
        panel.directoryURL = asset.url.deletingLastPathComponent()
        panel.message = "Find “\(asset.url.lastPathComponent)”."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do { try await session.replaceFootage(assetID, with: url) } catch { session.statusMessage = "\(error)" }
            host?.workspace.observer.recheckMissingFiles()
        }
    }

    func revealInFinder(_ url: URL?) {
        guard let url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Delete with a warning when something uses the items.
    func confirmDelete(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        guard let warning = session.deleteWarning(for: ids) else { session.deleteItems(ids); return }
        let alert = NSAlert()
        alert.messageText = ids.count == 1 ? "Delete “\(session.itemName(ids.first!) ?? "")”?" : "Delete \(ids.count) items?"
        alert.informativeText = warning
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        if let window {
            alert.beginSheetModal(for: window) { [weak self] response in
                MainActor.assumeIsolated { if response == .alertFirstButtonReturn { self?.session.deleteItems(ids) } }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            session.deleteItems(ids)
        }
    }

    /// ⌘M: the active composition (or the selected ones) to the queue, saved beside the project.
    func addToRenderQueue() {
        let ids = session.composition.map { [$0.id] } ?? session.selectedCompositions.map(\.id)
        let folder = session.fileURL?.deletingLastPathComponent()
            ?? FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        for id in ids {
            guard let composition = session.project.composition(id) else { continue }
            let settings = RenderSettings()
            let url = PhasmaEngine.RenderQueue.numberedIfExists(folder.appending(path: "\(composition.name).\(settings.fileExtension)"))
            session.addToRenderQueue(id, settings: settings, to: url)
        }
        state?.show(.renderQueue)
        session.statusMessage = ids.count == 1 ? "Added to the render queue." : "Added \(ids.count) compositions to the render queue."
    }

    func chooseDestination(for jobID: UUID) {
        guard let job = session.extras.renderQueue.jobs.first(where: { $0.id == jobID }) else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [job.settings.contentType]
        panel.nameFieldStringValue = job.destination.lastPathComponent
        panel.directoryURL = job.destination.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        session.updateRenderJob(jobID, destination: url)
    }

    func saveFrameAs() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png, .tiff, .jpeg]
        panel.nameFieldStringValue = "\(session.composition?.name ?? "Frame") \(session.timecode(session.currentTime).replacingOccurrences(of: ":", with: "-")).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do { try await session.saveFrame(to: url) } catch { session.statusMessage = "\(error)" }
        }
    }

    /// `: the group under the pointer fills the window (again: back).
    func maximizeUnderPointer() {
        guard let state, let workspace = host?.workspace, let window else { return }
        if state.maximized != nil { state.toggleMaximized(nil); return }
        let point = workspace.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        state.toggleMaximized(workspace.slot(at: point) ?? state.layout.slot(of: state.focusedPanel) ?? .center)
    }
}

/// A non-menu sender that carries a command's argument (toolbar segments, panel buttons).
final class ArgumentCarrier: NSObject {
    let argument: String
    init(_ argument: String) { self.argument = argument }
}

extension WorkspaceActions {
    /// View ▸ Show Playback Statistics: shows or hides the frame-rate readout in the status bar.
    @objc public func togglePlaybackStatistics(_ sender: Any?) {
        settings.showsPlaybackStatistics.toggle()
    }
}
