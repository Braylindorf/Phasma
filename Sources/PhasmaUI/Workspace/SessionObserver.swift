// OWNER: Workspace (B1; from the Shell's W8). Watches the session once and hands each panel only the
// facts it shows (AGENTS.md "SwiftUI observation rule"). The project is followed through
// `session.observeChanges` — one `SessionChange` per edit and per drag step — and each change refreshes
// only the facts it can have touched: the Project panel's items when media or compositions changed, the
// selected layers' timing when a selected layer changed beyond its values, the Effect Controls'
// structure likewise, and one observable cell per value — only the cells of properties that changed,
// or that have expressions — so scrubbing one number re-renders one row. The selection, the open
// composition and the tabs are followed with observation tracking. (The timeline and the viewer follow
// the session's changes themselves.)
import AppKit
import Observation
import PhasmaCore
import PhasmaEngine
import PhasmaEval

/// One row of the Project panel.
public nonisolated struct ProjectItem: Hashable, Identifiable, Sendable {
    public enum Kind: String, Hashable, Sendable { case folder, composition, movie, sound, still, sequence }
    public var id: UUID
    public var kind: Kind
    public var name: String
    public var folderID: UUID?
    public var label: LabelColor?
    /// "Composition", "QuickTime Movie", "PNG image".
    public var typeName: String
    public var size: PixelSize?
    public var frameRate: FrameRate?
    public var duration: MediaTime
    public var fileSize: Int64
    public var usage: Int
    public var isMissing: Bool
    public var url: URL?

    public var symbol: String {
        switch kind {
        case .folder: "folder"
        case .composition: "square.stack.3d.down.right"
        case .movie: "film"
        case .sound: "waveform"
        case .still: "photo"
        case .sequence: "photo.stack"
        }
    }
}

@MainActor @Observable
public final class ProjectFacts {
    public internal(set) var items: [ProjectItem] = []
    public internal(set) var projectName = "Untitled"
    public internal(set) var activeCompositionID: UUID?
    public init() {}
}

/// The selected layers' timing, for the Info panel and the window title.
public struct LayerSummary: Hashable, Sendable {
    public var name: String
    public var kind: String
    public var inPoint: MediaTime
    public var outPoint: MediaTime
    public var stretch: Double
    public var count: Int
}

@MainActor @Observable
public final class SelectionFacts {
    public internal(set) var compositionName: String?
    public internal(set) var compositionSize = PixelSize.hd1080
    public internal(set) var frameRate = FrameRate.fps30
    public internal(set) var lead: LayerSummary?
    /// Ids of the selected text layers (Character and Paragraph edit them).
    public internal(set) var textLayerIDs: [UUID] = []
    /// The lead text layer's document at the playhead.
    public internal(set) var textDocument: TextDocument?
    public internal(set) var selectedLayerCount = 0
    /// The top-most selected layer a shape tool can draw on (a mask, or a group in a shape layer), and
    /// whether it is a shape layer: what the toolbar's mask / shape choice describes.
    public internal(set) var shapeHost: ShapeHost?
    public internal(set) var openCompositions: [(id: UUID, name: String)] = []
    public internal(set) var trail: [(id: UUID, name: String)] = []
    public init() {}

    func setOpen(_ list: [(id: UUID, name: String)]) {
        if list.map(\.id) != openCompositions.map(\.id) || list.map(\.name) != openCompositions.map(\.name) { openCompositions = list }
    }

    func setTrail(_ list: [(id: UUID, name: String)]) {
        if list.map(\.id) != trail.map(\.id) || list.map(\.name) != trail.map(\.name) { trail = list }
    }
}

/// The look an effect's values match now (nil: "Custom"). Observed by its Look row only.
@MainActor @Observable
public final class LookCell {
    public internal(set) var current: String?
    public init() {}
}

/// One parameter's value as the Effect Controls show it. Observed by its own row only.
@MainActor @Observable
public final class ParameterCell {
    /// Nil when the selected layers differ (shown as "—").
    public internal(set) var value: PropertyValue?
    public internal(set) var isAnimated = false
    public internal(set) var hasExpression = false
    public internal(set) var expressionError: String?
    public internal(set) var keyAtPlayhead = false
    public internal(set) var hasPreviousKey = false
    public internal(set) var hasNextKey = false
    public init() {}
}

@MainActor @Observable
public final class EffectControlsFacts {
    public internal(set) var layerID: UUID?
    public internal(set) var layerName = ""
    public internal(set) var compositionName = ""
    public internal(set) var sections: [EffectSection] = []
    /// Every selected layer's id (edits of shared rows go to the section's `layerIDs`).
    public internal(set) var selectedLayerIDs: Set<UUID> = []
    /// The selected layers' other effects aren't shown (only the lead layer's); how many more layers.
    public internal(set) var otherLayerCount = 0
    /// The composition's layers, for layer pickers ("1. Title").
    public internal(set) var layerChoices: [LayerChoice] = []
    /// The lead layer is a text layer (the empty state then says where text animations are).
    public internal(set) var isTextLayer = false
    @ObservationIgnored private var cells: [PropertyPath: ParameterCell] = [:]
    @ObservationIgnored private var lookCells: [UUID: LookCell] = [:]
    /// Times a Look row's look was worked out again (`EffectLooks.current`), for the tests.
    @ObservationIgnored public private(set) var lookEvaluations = 0
    public init() {}

    public func lookCell(_ effectID: UUID) -> LookCell {
        if let cell = lookCells[effectID] { return cell }
        let cell = LookCell()
        lookCells[effectID] = cell
        return cell
    }

    /// Brings every Look row up to date with the lead layer's effects — or, with `damage`, only the
    /// rows of effects whose own parameters the change touched (comparing every look's every value is
    /// not for every drag step of something else).
    func refreshLooks(lead: Layer, damage: CompositionDamage? = nil) {
        let changed = damage.flatMap { $0.isEverything ? nil : $0.changedProperties(of: lead.id) }
        for section in sections where !section.looks.isEmpty {
            if let changed {
                let prefix = PropertyPath(["effects", section.effectID.uuidString])
                guard changed.contains(where: { $0.hasPrefix(prefix) }) else { continue }
            }
            guard let effect = lead.effects.first(where: { $0.id == section.effectID }) else { continue }
            lookEvaluations += 1
            let name = EffectLooks.current(of: effect, among: section.looks)?.name
            let cell = lookCell(section.effectID)
            if cell.current != name { cell.current = name }
        }
    }

    public func cell(_ path: PropertyPath) -> ParameterCell {
        if let cell = cells[path] { return cell }
        let cell = ParameterCell()
        cells[path] = cell
        return cell
    }

    /// Brings every cell up to date with the composition at `time` — or, with `damage`, only the cells
    /// whose value the change can have touched: a row whose layers changed beyond their values, a row
    /// whose own property changed, and a row with an expression. Returns how many cells it evaluated.
    @discardableResult
    func refreshCells(in composition: Composition?, evaluator: Evaluator, compositionID: UUID?, time: MediaTime,
                      damage: CompositionDamage? = nil) -> Int {
        guard let composition, let compositionID, let lead = layerID.flatMap(composition.layer) else {
            cells = [:]
            return 0
        }
        if damage == nil {
            // Cells of rows no longer shown go (sections change only on a full refresh, not per drag step).
            let live = Set(sections.flatMap { $0.rows.map(\.path) })
            if cells.count != live.count || cells.keys.contains(where: { !live.contains($0) }) { cells = cells.filter { live.contains($0.key) } }
        }
        var evaluated = 0
        refreshLooks(lead: lead, damage: damage)
        for section in sections {
            let others = section.layerIDs.subtracting([lead.id]).compactMap(composition.layer)
            for row in section.rows {
                if let damage, !damage.isEverything, cells[row.path] != nil {
                    let layers = [lead] + others
                    let touched = layers.contains { layer in
                        guard let path = layer.id == lead.id ? row.path : EffectControlsModel.matchingPath(row.path, lead: lead, in: layer) else { return false }
                        guard let changed = damage.changedProperties(of: layer.id) else { return true }
                        return changed.contains(path) || (!damage.layers.isEmpty && layer.property(at: path)?.expression != nil)
                    }
                    if !touched { continue }
                }
                evaluated += 1
                let cell = cell(row.path)
                if TextSettingID.isSetting(row.path) {
                    // A text selector's or animator's stored choice: a plain value, never keyed.
                    let value = TextSettings.value(of: row.path, in: lead, rate: composition.frameRate)
                    if cell.value != value { cell.value = value }
                    if cell.isAnimated { cell.isAnimated = false }
                    if cell.hasExpression { cell.hasExpression = false }
                    if cell.expressionError != nil { cell.expressionError = nil }
                    if cell.keyAtPlayhead { cell.keyAtPlayhead = false }
                    if cell.hasPreviousKey { cell.hasPreviousKey = false }
                    if cell.hasNextKey { cell.hasNextKey = false }
                    continue
                }
                let address = PropertyAddress(compositionID: compositionID, layerID: lead.id, path: row.path)
                var value = evaluator.value(of: address, at: time)
                for other in others {
                    guard let path = EffectControlsModel.matchingPath(row.path, lead: lead, in: other) else { continue }
                    if evaluator.value(of: PropertyAddress(compositionID: compositionID, layerID: other.id, path: path), at: time) != value { value = nil; break }
                }
                if cell.value != value { cell.value = value }
                let property = lead.property(at: row.path)
                let animated = property?.isAnimated ?? false
                if cell.isAnimated != animated { cell.isAnimated = animated }
                let expression = property?.expression != nil
                if cell.hasExpression != expression { cell.hasExpression = expression }
                let error = expression ? evaluator.expressionError(for: address, at: time)?.message : nil
                if cell.expressionError != error { cell.expressionError = error }
                let a = lead.layerTime(at: time)
                let keyHere = animated && property?.keyframe(at: a) != nil
                let previous = animated && property?.keyframes.contains { $0.time < a } == true
                let next = animated && property?.keyframes.contains { $0.time > a } == true
                if cell.keyAtPlayhead != keyHere { cell.keyAtPlayhead = keyHere }
                if cell.hasPreviousKey != previous { cell.hasPreviousKey = previous }
                if cell.hasNextKey != next { cell.hasNextKey = next }
            }
        }
        return evaluated
    }
}

/// Something that wants every project change (AppKit panels).
public typealias ProjectListener = (Project) -> Void

/// A selected layer the shape tools can draw on.
public struct ShapeHost: Hashable, Sendable {
    public var layerID: UUID
    public var name: String
    public var isShapeLayer: Bool
}

/// What the session observer did while following the session — exclusive counts and main-thread time
/// for the bench (B2's) and the tests (the timeline's and the viewer's work is not in here).
public struct SessionObserverActivity: Hashable, Sendable {
    /// Session changes followed.
    public var changes = 0
    /// Effect Controls cells evaluated (value, keys, expression error).
    public var cellsEvaluated = 0
    /// Times the Effect Controls' sections, the selection facts or the Project panel's items were rebuilt.
    public var sectionRebuilds = 0
    public var selectionRebuilds = 0
    public var itemRebuilds = 0
    /// Main-thread time spent following changes.
    public var changeTime: Duration = .zero

    public init() {}
}

@MainActor
public final class SessionObserver {
    public let session: EditorSession
    public let project = ProjectFacts()
    public let selection = SelectionFacts()
    public let effectControls = EffectControlsFacts()
    /// What the observer did (see `SessionObserverActivity`).
    public private(set) var activity = SessionObserverActivity()
    private var listeners: [ProjectListener] = []
    private var timeObservation: EngineObservation?
    private var changeToken: UUID?
    private var pendingState = false
    private var pendingTime = false
    private var lastSummaryInput: (assets: [MediaAsset], folders: [ProjectFolder], compositions: [Composition])?
    private var missing: [UUID: Bool] = [:]
    /// The active composition as the facts were last brought up to date with it.
    private var shownComposition: Composition?

    public init(session: EditorSession) {
        self.session = session
        track()
        timeObservation = session.preview.observeTime { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.timeChanged() } }
        }
        changeToken = session.observeChanges { [weak self] change in self?.projectChanged(change) }
        refreshAll()
    }

    isolated deinit {
        if let changeToken { session.removeChangeObserver(changeToken) }
    }

    /// Adds an AppKit listener called with the project after every change (and during drags).
    public func addProjectListener(_ listener: @escaping ProjectListener) {
        listeners.append(listener)
        listener(session.project)
    }

    /// The session's rarely changing facts (the selection, the open composition, the tabs). The
    /// project is followed through `observeChanges`.
    private func track() {
        withObservationTracking {
            _ = session.selection
            _ = session.activeCompositionID
            _ = session.extras.trail
            _ = session.extras.openCompositionIDs
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.track()
                    self.stateChanged()
                }
            }
        }
    }

    private func stateChanged() {
        // Several changes in one turn of the run loop (a selection then the open composition) refresh once.
        guard !pendingState else { return }
        pendingState = true
        BenchProbe.measure("session observer") {
            pendingState = false
            refreshAll()
        }
    }

    /// One change to the shown project: only the facts it can have touched.
    private func projectChanged(_ change: SessionChange) {
        BenchProbe.measure("session observer") {
            let started = ContinuousClock.now
            defer { activity.changeTime += ContinuousClock.now - started }
            activity.changes += 1
            let project = session.project
            for listener in listeners { listener(project) }
            let composition = session.composition
            let damage = CompositionDamage.of(change, old: shownComposition, new: composition)
            shownComposition = composition
            let touchesProject = change.changes.isEverything || !change.changes.assetIDs.isEmpty
                || change.changes.compositions.values.contains { $0.isStructural } || composition == nil
            if change.phase == .committed || touchesProject {
                session.extras.reconcile(project: project, active: session.activeCompositionID)
                refreshProjectItems(project)
            }
            if damage.isEverything {
                refreshSelection(project)
                refreshEffectControls(project)
                refreshTimeDependent()
                return
            }
            guard !damage.isEmpty else { return }
            let selected = session.selection.layerIDs
            let reshaped = selected.contains { damage.changedProperties(of: $0) == nil }
            if reshaped {
                refreshSelection(project)
                refreshEffectControls(project)
            }
            activity.cellsEvaluated += effectControls.refreshCells(in: composition, evaluator: session.preview.evaluator,
                                                                   compositionID: session.activeCompositionID, time: session.currentTime,
                                                                   damage: reshaped ? nil : damage)
            if let text = selection.textLayerIDs.first, damage.touches(text) || reshaped { refreshText() }
        }
    }

    private func timeChanged() {
        guard !pendingTime else { return }
        pendingTime = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pendingTime = false
                // While playing, the panels' values follow only when they are animated (so playback
                // doesn't re-evaluate every row per frame for nothing).
                BenchProbe.measure("effect controls refresh") { self.refreshTimeDependent() }
            }
        }
    }

    /// Recomputes every fact (cheap when nothing changed: assignments happen only on difference).
    public func refreshAll() {
        let project = session.project
        shownComposition = session.composition
        session.extras.reconcile(project: project, active: session.activeCompositionID)
        for listener in listeners { listener(project) }
        refreshProjectItems(project)
        refreshSelection(project)
        refreshEffectControls(project)
        refreshTimeDependent()
    }

    private func refreshTimeDependent() {
        activity.cellsEvaluated += effectControls.refreshCells(in: session.composition, evaluator: session.preview.evaluator,
                                                               compositionID: session.activeCompositionID, time: session.currentTime)
        refreshText()
    }

    // MARK: Project items

    private func refreshProjectItems(_ project: Project) {
        if project.activeIDChanged(from: self.project.activeCompositionID, to: session.activeCompositionID) {
            self.project.activeCompositionID = session.activeCompositionID
        }
        let name = session.fileURL?.deletingPathExtension().lastPathComponent ?? project.name
        if self.project.projectName != name { self.project.projectName = name }
        // Layers moving during a drag don't change the item list: skip the rebuild unless the assets,
        // folders or the compositions' names, sizes, rates, lengths or layer sources changed.
        if let last = lastSummaryInput, last.assets == project.assets, last.folders == project.folders,
           last.compositions.count == project.compositions.count,
           zip(last.compositions, project.compositions).allSatisfy({ $0.sameSummary(as: $1) }) { return }
        lastSummaryInput = (project.assets, project.folders, project.compositions)
        activity.itemRebuilds += 1
        var usage: [UUID: Int] = [:]
        for composition in project.compositions {
            for layer in composition.layers {
                if let id = layer.source.assetID ?? layer.source.compositionID { usage[id, default: 0] += 1 }
            }
        }
        var items: [ProjectItem] = []
        for folder in project.folders {
            items.append(ProjectItem(id: folder.id, kind: .folder, name: folder.name, folderID: folder.parentID, label: nil, typeName: "Folder",
                                     size: nil, frameRate: nil, duration: .zero, fileSize: 0, usage: 0, isMissing: false, url: nil))
        }
        for composition in project.compositions {
            items.append(ProjectItem(id: composition.id, kind: .composition, name: composition.name, folderID: composition.folderID,
                                     label: composition.label, typeName: "Composition", size: composition.size, frameRate: composition.frameRate,
                                     duration: composition.duration, fileSize: 0, usage: usage[composition.id] ?? 0, isMissing: false, url: nil))
        }
        for asset in project.assets {
            let isMissing = missing[asset.id] ?? session.isMissing(asset)
            missing[asset.id] = isMissing
            let kind: ProjectItem.Kind = switch asset.kind {
            case .audio: .sound
            case .image: asset.info.duration > .zero ? .sequence : .still
            case .video: asset.url.hasDirectoryPath ? .sequence : .movie
            }
            items.append(ProjectItem(id: asset.id, kind: kind, name: asset.name, folderID: asset.folderID, label: asset.label,
                                     typeName: Self.typeName(asset), size: asset.info.video?.displaySize, frameRate: asset.info.video?.frameRate,
                                     duration: asset.info.duration, fileSize: asset.info.fileSize, usage: usage[asset.id] ?? 0,
                                     isMissing: isMissing, url: asset.url))
        }
        if items != self.project.items { self.project.items = items }
    }

    /// Checks the files again (after a relink or when the window comes forward).
    public func recheckMissingFiles() {
        missing = [:]
        lastSummaryInput = nil
        refreshProjectItems(session.project)
    }

    static func typeName(_ asset: MediaAsset) -> String {
        let ext = asset.url.pathExtension.uppercased()
        switch asset.kind {
        case .audio: return ext.isEmpty ? "Sound" : "\(ext) sound"
        case .image: return asset.info.duration > .zero ? "Image sequence" : (ext.isEmpty ? "Still" : "\(ext) image")
        case .video:
            if asset.url.hasDirectoryPath { return "Image sequence" }
            return ["MOV": "QuickTime movie", "MP4": "MPEG-4 movie", "M4V": "MPEG-4 movie"][ext] ?? (ext.isEmpty ? "Movie" : "\(ext) movie")
        }
    }

    // MARK: Selection

    private func refreshSelection(_ project: Project) {
        activity.selectionRebuilds += 1
        let composition = session.composition
        if selection.compositionName != composition?.name { selection.compositionName = composition?.name }
        if let composition {
            if selection.compositionSize != composition.size { selection.compositionSize = composition.size }
            if selection.frameRate != composition.frameRate { selection.frameRate = composition.frameRate }
        }
        let layers = session.selectedLayers
        if selection.selectedLayerCount != layers.count { selection.selectedLayerCount = layers.count }
        let summary = layers.first.map { LayerSummary(name: $0.name, kind: $0.source.kindName, inPoint: $0.inPoint, outPoint: $0.outPoint,
                                                      stretch: $0.stretch, count: layers.count) }
        if selection.lead != summary { selection.lead = summary }
        let host = (session.composition?.layers ?? []).first { session.selection.layerIDs.contains($0.id) && ShapeTools.canTakeMask($0) && !$0.switches.isLocked }
            .map { ShapeHost(layerID: $0.id, name: $0.name, isShapeLayer: $0.source.shape != nil) }
        if selection.shapeHost != host { selection.shapeHost = host }
        let textIDs = layers.filter { $0.source.text != nil }.map(\.id)
        if selection.textLayerIDs != textIDs { selection.textLayerIDs = textIDs }
        selection.setOpen(session.extras.openCompositionIDs.compactMap { id in project.composition(id).map { (id, $0.name) } })
        selection.setTrail(session.extras.trail.compactMap { id in project.composition(id).map { (id, $0.name) } })
    }

    private func refreshText() {
        guard let id = selection.textLayerIDs.first, let compositionID = session.activeCompositionID else {
            if selection.textDocument != nil { selection.textDocument = nil }
            return
        }
        let value = session.preview.evaluator.value(of: PropertyAddress(compositionID: compositionID, layerID: id, path: .sourceText), at: session.currentTime)
        let document = value?.text
        if selection.textDocument != document { selection.textDocument = document }
    }

    // MARK: Effect controls

    private func refreshEffectControls(_ project: Project) {
        activity.sectionRebuilds += 1
        let facts = effectControls
        let layers = session.selectedLayers
        guard let lead = layers.first else {
            if facts.layerID != nil { facts.layerID = nil }
            if !facts.sections.isEmpty { facts.sections = [] }
            if !facts.selectedLayerIDs.isEmpty { facts.selectedLayerIDs = [] }
            return
        }
        if facts.layerID != lead.id { facts.layerID = lead.id }
        if facts.layerName != lead.name { facts.layerName = lead.name }
        let isText = lead.source.text != nil
        if facts.isTextLayer != isText { facts.isTextLayer = isText }
        let compositionName = session.composition?.name ?? ""
        if facts.compositionName != compositionName { facts.compositionName = compositionName }
        let sections = EffectControlsModel.sections(lead: lead, others: Array(layers.dropFirst()))
        if facts.sections != sections { facts.sections = sections }
        let ids = Set(layers.map(\.id))
        if facts.selectedLayerIDs != ids { facts.selectedLayerIDs = ids }
        if facts.otherLayerCount != layers.count - 1 { facts.otherLayerCount = layers.count - 1 }
        let choices = (session.composition?.layers ?? []).enumerated().map { LayerChoice(id: $0.element.id, title: "\($0.offset + 1). \($0.element.name)") }
        if facts.layerChoices != choices { facts.layerChoices = choices }
    }
}

private extension Project {
    func activeIDChanged(from old: UUID?, to new: UUID?) -> Bool { old != new }
}

private extension Composition {
    /// True when the Project panel would show the same row for both.
    func sameSummary(as other: Composition) -> Bool {
        id == other.id && name == other.name && size == other.size && frameRate == other.frameRate && duration == other.duration
            && folderID == other.folderID && label == other.label && layers.count == other.layers.count
            && zip(layers, other.layers).allSatisfy { $0.source.assetID == $1.source.assetID && $0.source.compositionID == $1.source.compositionID }
    }
}
