// OWNER: lead (contract). The app's document: the project, its undo history, what is selected, and the
// preview engine. Every panel reads and edits through this. Existing public members keep their meaning;
// workstreams add to it with extensions in their own folders.
import AppKit
import Observation
import PhasmaCore
import PhasmaEngine
import PhasmaEval
import PhasmaMedia
import PhasmaRender

/// The tools of the toolbar, with After Effects' shortcuts.
public enum Tool: String, CaseIterable, Sendable {
    /// V
    case selection
    /// H (and Space-drag from any tool)
    case hand
    /// Z
    case zoom
    /// W
    case rotate
    /// Y — moves a layer's anchor point without moving its picture.
    case anchorPoint
    /// Q cycles the shape tools.
    case rectangle, roundedRectangle, ellipse, polygon, star
    /// G
    case pen
    /// ⌘T
    case text
}

/// One keyframe of one property, for selections.
public struct KeyframeRef: Hashable, Sendable {
    public var address: PropertyAddress
    public var keyframeID: UUID

    public init(address: PropertyAddress, keyframeID: UUID) {
        self.address = address
        self.keyframeID = keyframeID
    }
}

/// What is selected in the active composition. A value: replace it whole to change the selection.
public struct Selection: Hashable, Sendable {
    /// Selected layers of the active composition.
    public var layerIDs: Set<UUID> = []
    /// Selected property rows (the timeline outline, the effect controls).
    public var properties: Set<PropertyAddress> = []
    public var keyframes: Set<KeyframeRef> = []
    /// Selected masks, by mask id (their layer is in `layerIDs`).
    public var maskIDs: Set<UUID> = []
    /// Selected effects, by effect instance id.
    public var effectIDs: Set<UUID> = []
    /// Selected shape items, by item id.
    public var shapeItemIDs: Set<UUID> = []

    public init() {}

    public static let none = Selection()

    public var isEmpty: Bool { self == .none }
}

/// A background job the status area shows (import, cache, render).
public struct SessionJob: Identifiable, Sendable {
    public let id: UUID
    public var title: String
    /// 0…1.
    public var progress: Double

    public init(id: UUID = UUID(), title: String, progress: Double = 0) {
        self.id = id
        self.title = title
        self.progress = progress
    }
}

/// What one change to the shown project touched, for views that redraw only what changed.
///
/// A hint for invalidation, not a promise of independence: a property that didn't change may still
/// show a new value (an expression that reads the one that did), so a view showing evaluated values
/// refreshes the ones it displays for the layers in `changes`, and everything when `changes` says the
/// change was structural or of unknown extent.
public struct SessionChange: Sendable {
    public enum Phase: Sendable {
        /// A drag in progress (`previewInteractiveEdit`): many per second; do as little as possible.
        case interactive
        /// A recorded step, an undo, a redo, or a drag ending.
        case committed
    }

    public var phase: Phase
    /// What differs between the project shown before and the project shown now.
    public var changes: ChangeSet
    /// The active composition after the change.
    public var compositionID: UUID?

    /// The active composition's part of `changes`, or nil when it wasn't touched.
    public var activeComposition: ChangeSet.CompositionChange? { compositionID.flatMap { changes.compositions[$0] } }
}

/// The motion tracker's state, shared by the viewer (which draws the region and lets it be dragged)
/// and the Tracker panel (which starts, cancels and applies an analysis). All in the tracked footage
/// layer's own pixels, which are the file's display pixels (`TrackRequest`).
public struct TrackingState: Equatable, Sendable {
    /// The footage layer being tracked, or nil when the tracker isn't in use.
    public var layerID: UUID?
    /// The region to follow, as placed at the playhead. The viewer shows it with handles while
    /// `isChoosingRegion` is true and writes drags back here.
    public var region: Rect?
    public var isChoosingRegion = false
    /// 0…1 while an analysis runs; nil otherwise.
    public var progress: Double?
    /// The analysed centres by **composition time**, in the layer's own pixels, for the viewer to
    /// draw as a path over the layer. Empty until an analysis finishes.
    public var path: [TrackedPoint] = []
    /// One sentence when the track was lost before the end of the range.
    public var lossReason: String?

    public struct TrackedPoint: Equatable, Sendable {
        public var time: MediaTime
        public var point: Vec2
        public init(time: MediaTime, point: Vec2) {
            self.time = time
            self.point = point
        }
    }

    public init() {}
}

/// One open project. Headless-testable: nothing here needs a window.
///
/// SwiftUI views observe it, so every stored property here changes rarely (per edit, per selection
/// change). Anything that moves every frame (the playhead, the picture, the cache strip) is read from
/// `preview` by AppKit views instead: see AGENTS.md "SwiftUI observation rule".
@Observable
public final class EditorSession {
    // MARK: Model

    /// The project as it is shown: the last committed state, or the preview of a drag in progress.
    public private(set) var project: Project
    /// The composition open in the timeline and the viewer.
    public private(set) var activeCompositionID: UUID?
    public var fileURL: URL?
    /// True when there are changes that haven't been saved.
    public private(set) var hasUnsavedChanges = false
    public private(set) var canUndo = false
    public private(set) var canRedo = false
    public private(set) var undoName: String?
    public private(set) var redoName: String?

    public var composition: Composition? { activeCompositionID.flatMap { project.composition($0) } }

    // MARK: Selection and tools

    public var selection = Selection()
    /// Selection in the project panel: asset, composition and folder ids.
    public var selectedItemIDs: Set<UUID> = []
    public var tool: Tool = .selection
    public var isSnappingEnabled = true
    /// The motion tracker (see `TrackingState`). The Tracker panel's commands set it; the viewer
    /// reads it and writes `region` while the region is being placed.
    public var tracking = TrackingState()

    // MARK: Status

    /// The one place messages go (the status bar): the last thing that happened or went wrong.
    public var statusMessage: String?
    public private(set) var jobs: [SessionJob] = []

    // MARK: Engine

    @ObservationIgnored public let services: EngineServices
    /// Previews the active composition. The playhead is `preview.currentTime`.
    @ObservationIgnored public let preview: PreviewEngine

    @ObservationIgnored private var history: History<Project>
    @ObservationIgnored private var interactiveBase: Project?
    @ObservationIgnored private var changeObservers: [(id: UUID, handler: (SessionChange) -> Void)] = []

    public init(project: Project = Project(), services: EngineServices, usesAudioDevice: Bool = true) {
        self.project = project
        self.services = services
        history = History(project)
        preview = PreviewEngine(services: services, usesAudioDevice: usesAudioDevice)
        activeCompositionID = project.compositions.first?.id
        preview.setProject(project, compositionID: activeCompositionID)
    }

    /// The playhead: the composition time the viewer shows. Not observable (it moves every frame):
    /// AppKit views follow it with `preview.observeTime`.
    public var currentTime: MediaTime { preview.currentTime }

    // MARK: Editing

    /// Changes the project as one undoable step named `name` ("Add Keyframe"). Nothing is recorded
    /// when `body` leaves the project unchanged. An edit that would leave the document broken (a
    /// parent loop, a composition inside itself — see `Project.validate`) is refused: the project
    /// stays as it was, the reason goes to `statusMessage`, and this returns false.
    @discardableResult
    public func edit(_ name: String, _ body: (inout Project) -> Void) -> Bool {
        var changed = history.current
        body(&changed)
        guard changed != history.current else { return true }
        if let problem = changed.validate().first(where: { $0.severity == .error }) {
            statusMessage = problem.message
            return false
        }
        let before = history.current
        history.commit(name, changed)
        interactiveBase = nil
        didChange(from: before, unsaved: true)
        return true
    }

    /// Changes the active composition as one undoable step.
    @discardableResult
    public func editComposition(_ name: String, _ body: (inout Composition) -> Void) -> Bool {
        guard let id = activeCompositionID else { return false }
        return edit(name) { $0.updateComposition(id, body) }
    }

    /// Starts a drag. Returns the active composition as it is now: apply the drag's **total** change to
    /// a copy of *this* value on every mouse move and pass the result to `previewInteractiveEdit`.
    /// (So every editing operation is a pure function of the starting value and the drag so far.)
    @discardableResult
    public func beginInteractiveEdit() -> Composition? {
        interactiveBase = history.current
        return composition
    }

    /// Shows `composition` in place of the active one without recording an undo step. The preview
    /// renders drafts while a drag is in progress.
    public func previewInteractiveEdit(_ composition: Composition) {
        guard let base = interactiveBase, let id = activeCompositionID else { return }
        var shown = base
        shown.updateComposition(id) { $0 = composition }
        let before = project
        project = shown
        // A drag in progress: the engine may answer with drafts and shows only the newest request.
        let changes = ChangeSet(from: before, to: shown)
        preview.setProject(shown, compositionID: id, changes: changes, intent: .interactive)
        notify(SessionChange(phase: .interactive, changes: changes, compositionID: id))
    }

    // MARK: Following changes

    /// Calls `handler` on the main thread after every change to the shown project — each mouse move
    /// of a drag and each recorded step, undo and redo — and after another composition is opened
    /// (an empty change set with the new `compositionID`), with what the change touched, after the
    /// session's own state and the preview engine have been updated. AppKit views use this to redraw
    /// only what changed; it is one change set per edit, computed once and shared with the engine.
    /// Returns a token for `removeChangeObserver`.
    @discardableResult
    public func observeChanges(_ handler: @escaping (SessionChange) -> Void) -> UUID {
        let id = UUID()
        changeObservers.append((id, handler))
        return id
    }

    public func removeChangeObserver(_ token: UUID) {
        changeObservers.removeAll { $0.id == token }
    }

    private func notify(_ change: SessionChange) {
        for observer in changeObservers { observer.handler(change) }
    }

    /// Ends a drag, recording what is shown as one undoable step. Refused like `edit` when the
    /// result is not a valid document (the drag is then cancelled).
    public func commitInteractiveEdit(_ name: String) {
        guard interactiveBase != nil else { return }
        interactiveBase = nil
        guard project != history.current else { return }
        if let problem = project.validate().first(where: { $0.severity == .error }) {
            statusMessage = problem.message
            didChange(from: project, unsaved: hasUnsavedChanges)
            return
        }
        let before = history.current
        history.commit(name, project)
        didChange(from: before, unsaved: true)
    }

    /// Ends a drag, putting everything back as it was (Escape).
    public func cancelInteractiveEdit() {
        guard interactiveBase != nil else { return }
        interactiveBase = nil
        didChange(from: project, unsaved: hasUnsavedChanges)
    }

    public var isEditingInteractively: Bool { interactiveBase != nil }

    public func undo() {
        let before = history.current
        guard history.undo() else { return }
        didChange(from: before, unsaved: true)
    }

    public func redo() {
        let before = history.current
        guard history.redo() else { return }
        didChange(from: before, unsaved: true)
    }

    // MARK: Compositions and layers

    /// Adds a composition to the project and opens it.
    @discardableResult
    public func addComposition(_ composition: Composition) -> UUID {
        edit("New Composition") { $0.addComposition(composition) }
        activateComposition(composition.id)
        return composition.id
    }

    /// Opens a composition in the timeline and the viewer.
    public func activateComposition(_ id: UUID) {
        guard project.composition(id) != nil, id != activeCompositionID else { return }
        preview.pause()
        activeCompositionID = id
        selection = .none
        preview.setProject(project, compositionID: id)
        preview.seek(to: .zero)
        // Nothing in the project changed, but what is shown did: views switch now, not a turn later.
        notify(SessionChange(phase: .committed, changes: .nothing, compositionID: id))
    }

    /// Adds a layer to the top of the active composition (or at `index`) and selects it.
    public func addLayer(_ layer: Layer, at index: Int? = nil) {
        guard editComposition("New \(layer.source.kindName) Layer", { $0.insertLayer(layer, at: index) }) else { return }
        var selected = Selection()
        selected.layerIDs = [layer.id]
        selection = selected
    }

    /// The value a property shows at the playhead, expressions applied.
    public func value(of path: PropertyPath, layer layerID: UUID) -> PropertyValue? {
        guard let id = activeCompositionID else { return nil }
        return preview.evaluator.value(of: PropertyAddress(compositionID: id, layerID: layerID, path: path), at: currentTime)
    }

    /// Sets a property's value at the playhead as one undoable step (a keyframe when the property is animated).
    @discardableResult
    public func setValue(_ value: PropertyValue, of path: PropertyPath, layer layerID: UUID, actionName: String? = nil) -> Bool {
        let time = currentTime
        let name = actionName ?? "Change \(composition?.layer(layerID)?.spec(at: path)?.name ?? "Value")"
        return editComposition(name) { $0.setValue(value, of: path, layer: layerID, at: time) }
    }

    // MARK: Media

    /// Imports files into the project (as one undoable step) and returns the new assets. Files that
    /// can't be read are reported in `statusMessage` and skipped.
    @discardableResult
    public func importMedia(_ urls: [URL]) async -> [MediaAsset] {
        let job = SessionJob(title: urls.count == 1 ? "Importing \(urls[0].lastPathComponent)" : "Importing \(urls.count) files")
        jobs.append(job)
        defer { jobs.removeAll { $0.id == job.id } }
        var assets: [MediaAsset] = []
        var failures: [String] = []
        for (index, url) in urls.enumerated() {
            do { assets.append(try await services.media.importAsset(at: url)) }
            catch { failures.append("\(error)") }
            if let position = jobs.firstIndex(where: { $0.id == job.id }) { jobs[position].progress = Double(index + 1) / Double(urls.count) }
        }
        if !assets.isEmpty {
            let imported = assets
            edit(imported.count == 1 ? "Import" : "Import \(imported.count) Files") { $0.assets.append(contentsOf: imported) }
        }
        statusMessage = failures.first ?? (assets.isEmpty ? nil : "Imported \(assets.count) \(assets.count == 1 ? "file" : "files")")
        return assets
    }

    /// Adds footage to the active composition as new layers at the top, starting at `time` (default:
    /// the playhead). With no composition open, makes one that matches the first asset.
    public func addToComposition(_ assetIDs: [UUID], at time: MediaTime? = nil) {
        let assets = assetIDs.compactMap { project.asset($0) }
        guard let first = assets.first else { return }
        if composition == nil {
            var created = Composition(name: first.name)
            if let video = first.info.video {
                created.size = video.displaySize
                created.frameRate = video.frameRate
            }
            if first.info.duration > .zero {
                created.duration = created.frameRate.round(first.info.duration)
                created.workArea = TimeRange(start: .zero, duration: created.duration)
            }
            addComposition(created)
        }
        guard let current = composition else { return }
        let start = current.frameRate.floor(time ?? currentTime)
        let layers = assets.map { Layer.footage($0, at: start, in: current) }
        guard editComposition(layers.count == 1 ? "Add Footage" : "Add \(layers.count) Layers", { composition in
            for layer in layers.reversed() { composition.insertLayer(layer) }
        }) else { return }
        var selected = Selection()
        selected.layerIDs = Set(layers.map(\.id))
        selection = selected
    }

    // MARK: Files

    public func save(to url: URL) throws {
        try ProjectFile.write(history.current, to: url)
        fileURL = url
        hasUnsavedChanges = false
    }

    /// Replaces everything with the project at `url`.
    public func open(_ url: URL) throws {
        let loaded = try ProjectFile.read(from: url)
        preview.pause()
        let before = history.current
        history = History(loaded)
        fileURL = url
        activeCompositionID = loaded.compositions.first?.id
        selection = .none
        selectedItemIDs = []
        didChange(from: before, unsaved: false)
        preview.seek(to: .zero)
    }

    // MARK: Export

    /// Exports the active composition's work area. Progress shows in `jobs`.
    public func export(to url: URL, settings: ExportSettings) async throws {
        guard let id = activeCompositionID else { throw PhasmaError("There is no composition to export.") }
        let job = SessionJob(title: "Rendering \(url.lastPathComponent)")
        jobs.append(job)
        defer { jobs.removeAll { $0.id == job.id } }
        let jobID = job.id
        let context = WorkContext(progress: { [weak self] value in
            Task { @MainActor in
                guard let self, let index = self.jobs.firstIndex(where: { $0.id == jobID }) else { return }
                self.jobs[index].progress = value
            }
        })
        try await Exporter.export(compositionID: id, project: history.current, settings: settings, to: url, services: services, context: context)
        statusMessage = "Rendered \(url.lastPathComponent)"
    }

    // MARK: Internals

    private func didChange(from before: Project, unsaved: Bool) {
        project = history.current
        canUndo = history.canUndo
        canRedo = history.canRedo
        undoName = history.undoName
        redoName = history.redoName
        hasUnsavedChanges = unsaved
        if let id = activeCompositionID, project.composition(id) == nil { activeCompositionID = project.compositions.first?.id }
        if let composition {
            let existing = Set(composition.layers.map(\.id))
            if !selection.layerIDs.isSubset(of: existing) {
                var pruned = selection
                pruned.layerIDs.formIntersection(existing)
                pruned.properties = pruned.properties.filter { existing.contains($0.layerID) }
                pruned.keyframes = pruned.keyframes.filter { existing.contains($0.address.layerID) }
                selection = pruned
            }
        } else if !selection.isEmpty {
            selection = .none
        }
        let changes = ChangeSet(from: before, to: project)
        preview.setProject(project, compositionID: activeCompositionID, changes: changes)
        notify(SessionChange(phase: .committed, changes: changes, compositionID: activeCompositionID))
    }
}
