// OWNER: Shell workstream (W8). The Project panel and the File and Composition menus' document
// commands: importing files, folders and image sequences; folders, renaming, labels, moving and
// deleting items (with a warning when something uses them); replacing, relinking and interpreting
// footage; new compositions, composition settings, duplicates, "new composition from selection"; the
// composition tabs and the breadcrumb through nested compositions.
import Foundation
import PhasmaCore
import PhasmaEngine
import PhasmaMedia

/// A composition's settings, as the Composition Settings dialog edits them.
public struct CompositionSettings: Hashable, Sendable {
    public var name: String
    public var size: PixelSize
    public var frameRate: FrameRate
    public var duration: MediaTime
    public var backgroundColor: RGBAColor
    public var motionBlur: MotionBlurSettings
    public var motionBlurEnabled: Bool
    public var blendDomain: BlendDomain

    public init(name: String, size: PixelSize, frameRate: FrameRate, duration: MediaTime, backgroundColor: RGBAColor = .black,
                motionBlur: MotionBlurSettings = MotionBlurSettings(), motionBlurEnabled: Bool = true, blendDomain: BlendDomain = .display) {
        self.name = name
        self.size = size
        self.frameRate = frameRate
        self.duration = duration
        self.backgroundColor = backgroundColor
        self.motionBlur = motionBlur
        self.motionBlurEnabled = motionBlurEnabled
        self.blendDomain = blendDomain
    }

    public init(_ composition: Composition) {
        self.init(name: composition.name, size: composition.size, frameRate: composition.frameRate, duration: composition.duration,
                  backgroundColor: composition.backgroundColor, motionBlur: composition.motionBlur,
                  motionBlurEnabled: composition.motionBlurEnabled, blendDomain: composition.blendDomain)
    }

    /// Why these settings can't be used, or nil.
    public var problem: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give the composition a name." }
        if size.width < 4 || size.height < 4 || size.width > 30_000 || size.height > 30_000 { return "The size must be between 4 and 30,000 pixels." }
        if frameRate.fps <= 0 || frameRate.fps > 240 { return "The frame rate must be between 1 and 240." }
        if duration < frameRate.frameDuration { return "The composition must be at least one frame long." }
        if duration > MediaTime(seconds: 3 * 3600) { return "The composition can be at most three hours long." }
        return nil
    }
}

/// What Interpret Footage sets: the reading the model stores (`MediaInterpretation`: alpha, an assumed
/// frame rate, loops) and the colour space the file is read as (nil = as the file says), which become
/// the interpretation's `primariesOverride` and `transferOverride`.
public struct FootageInterpretation: Hashable, Sendable {
    public var interpretation: MediaInterpretation
    public var primaries: ColorPrimaries?
    public var transfer: TransferFunction?

    public init(_ interpretation: MediaInterpretation, primaries: ColorPrimaries? = nil, transfer: TransferFunction? = nil) {
        self.interpretation = interpretation
        self.primaries = primaries
        self.transfer = transfer
    }
}

extension EditorSession {
    // MARK: Import

    /// File ▸ Import: files, folders (imported as a project folder with their contents), image
    /// sequences (`sequenceURLs`: the first file of each numbered sequence), Lottie animations and SVG
    /// artwork, into `folderID`, all as one undoable step. Returns the new footage assets (Lottie and
    /// SVG files become compositions; the first one imported is opened).
    @discardableResult
    public func importItems(_ urls: [URL], sequences sequenceURLs: [URL] = [], sequenceRate: FrameRate = .fps30, into folderID: UUID? = nil) async -> [MediaAsset] {
        await runImport(urls, sequences: sequenceURLs, sequenceRate: sequenceRate, into: folderID, opensArtwork: true).assets
    }

    static func isImportable(_ url: URL) -> Bool {
        guard let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType else { return false }
        return MediaLibrary.importableTypes.contains { type.conforms(to: $0) }
    }

    // MARK: Folders and items

    @discardableResult
    public func newFolder(named name: String? = nil, in parentID: UUID? = nil) -> UUID {
        let folder = ProjectFolder(name: name ?? uniqueItemName("Untitled \(project.folders.count + 1)"), parentID: parentID)
        edit("New Folder") { $0.folders.append(folder) }
        selectedItemIDs = [folder.id]
        return folder.id
    }

    /// Renames an asset, a composition or a folder.
    public func renameItem(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        edit("Rename") { project in
            if let i = project.assets.firstIndex(where: { $0.id == id }) { project.assets[i].name = trimmed }
            if let i = project.compositions.firstIndex(where: { $0.id == id }) { project.compositions[i].name = trimmed }
            if let i = project.folders.firstIndex(where: { $0.id == id }) { project.folders[i].name = trimmed }
        }
    }

    /// The name of a project item.
    public func itemName(_ id: UUID) -> String? {
        project.asset(id)?.name ?? project.composition(id)?.name ?? project.folders.first { $0.id == id }?.name
    }

    /// Moves items into `folderID` (nil = the top level). A folder never moves into itself.
    public func moveItems(_ ids: Set<UUID>, into folderID: UUID?) {
        let blocked = folderID.map { target in ids.filter { isFolder($0, insideOrEqual: target) } } ?? []
        let moving = ids.subtracting(blocked)
        guard !moving.isEmpty else { return }
        edit("Move to Folder") { project in
            for i in project.assets.indices where moving.contains(project.assets[i].id) { project.assets[i].folderID = folderID }
            for i in project.compositions.indices where moving.contains(project.compositions[i].id) { project.compositions[i].folderID = folderID }
            for i in project.folders.indices where moving.contains(project.folders[i].id) { project.folders[i].parentID = folderID }
        }
    }

    /// True when `folder` is `ancestor` or inside it.
    func isFolder(_ folder: UUID, insideOrEqual ancestor: UUID) -> Bool {
        var current: UUID? = ancestor
        var steps = 0
        while let id = current, steps <= project.folders.count {
            if id == folder { return true }
            current = project.folders.first { $0.id == id }?.parentID
            steps += 1
        }
        return false
    }

    public func setItemLabel(_ label: LabelColor?, for ids: Set<UUID>) {
        edit("Label") { project in
            for i in project.assets.indices where ids.contains(project.assets[i].id) { project.assets[i].label = label }
            for i in project.compositions.indices where ids.contains(project.compositions[i].id) { project.compositions[i].label = label ?? .violet }
        }
    }

    /// How many layers (in all compositions) show each item; folders count their contents.
    public func usageCount(of id: UUID) -> Int {
        if project.asset(id) != nil { return project.usages(ofAsset: id).count }
        if project.composition(id) != nil {
            return project.compositions.reduce(0) { $0 + $1.layers.filter { $0.source.compositionID == id }.count }
        }
        let inside = project.assets.filter { $0.folderID == id }.map(\.id) + project.compositions.filter { $0.folderID == id }.map(\.id)
            + project.folders.filter { $0.parentID == id }.map(\.id)
        return inside.reduce(0) { $0 + usageCount(of: $1) }
    }

    /// What deleting `ids` would take with it, in one sentence, or nil when nothing uses them.
    public func deleteWarning(for ids: Set<UUID>) -> String? {
        let count = ids.reduce(0) { $0 + usageCount(of: $1) }
        guard count > 0 else { return nil }
        let names = ids.compactMap(itemName).prefix(2).map { "“\($0)”" }.joined(separator: " and ")
        return "\(names)\(ids.count > 2 ? " and others" : "") \(ids.count == 1 ? "is" : "are") used by \(count) \(count == 1 ? "layer" : "layers"), which will be deleted too."
    }

    public func deleteItems(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        edit(ids.count == 1 ? "Delete" : "Delete Items") { project in
            // As After Effects does (and as `deleteWarning` says): a folder goes with everything in
            // it, and layers that showed a deleted file or composition go too.
            var doomed = ids
            var grew = true
            while grew {
                grew = false
                for folder in project.folders where folder.parentID.map(doomed.contains) == true && doomed.insert(folder.id).inserted { grew = true }
            }
            for asset in project.assets where asset.folderID.map(doomed.contains) == true { doomed.insert(asset.id) }
            for composition in project.compositions where composition.folderID.map(doomed.contains) == true { doomed.insert(composition.id) }
            for index in project.compositions.indices where !doomed.contains(project.compositions[index].id) {
                let users = project.compositions[index].layers.filter { layer in
                    (layer.source.assetID.map(doomed.contains) ?? false) || (layer.source.compositionID.map(doomed.contains) ?? false)
                }
                if !users.isEmpty { project.compositions[index].removeLayers(Set(users.map(\.id))) }
            }
            project.removeItems(doomed)
        }
        selectedItemIDs.subtract(ids)
        extras.reconcile(project: project, active: activeCompositionID)
    }

    public var itemProblem: String? { selectedItemIDs.isEmpty ? CommandReason.noItem : nil }

    /// The selected assets, in project order.
    public var selectedAssets: [MediaAsset] { project.assets.filter { selectedItemIDs.contains($0.id) } }
    public var selectedCompositions: [Composition] { project.compositions.filter { selectedItemIDs.contains($0.id) } }

    /// Edit ▸ Duplicate in the Project panel: compositions (with fresh ids) and assets (the same file).
    public func duplicateItems(_ ids: Set<UUID>) {
        var created: Set<UUID> = []
        edit("Duplicate") { project in
            for id in ids {
                if project.composition(id) != nil, let copy = project.duplicateComposition(id) { created.insert(copy) }
                if let index = project.assets.firstIndex(where: { $0.id == id }) {
                    var copy = project.assets[index]
                    copy.id = UUID()
                    copy.name = Project.nextName(copy.name, among: Set(project.assets.map(\.name)))
                    project.assets.insert(copy, at: index + 1)
                    created.insert(copy.id)
                }
            }
        }
        selectedItemIDs = created
    }

    // MARK: Footage

    /// Whether an asset's file is where the project says (missing files are badged and offered relinking).
    public func isMissing(_ asset: MediaAsset) -> Bool {
        if asset.url.pathExtension.isEmpty, (try? asset.url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { return false }
        return !FileManager.default.fileExists(atPath: asset.url.path)
    }

    /// File ▸ Replace Footage (⌘H) and relinking a missing file: the asset reads `url` from now on, and
    /// every layer showing it keeps showing it.
    public func replaceFootage(_ assetID: UUID, with url: URL) async throws {
        guard project.asset(assetID) != nil else { throw PhasmaError("That item isn't footage.") }
        let replacement = try await services.media.importAsset(at: url)
        services.media.forget(assetID: assetID)
        edit("Replace Footage") { $0.replaceFootage(assetID, with: replacement) }
        statusMessage = "“\(replacement.name)” now replaces the footage."
    }

    /// File ▸ Interpret Footage: sets `MediaAsset.interpretation` as one undoable step — the alpha
    /// reading (Media applies it when decoding), the assumed frame rate and loops (Eval applies them
    /// when it maps time) and the colour the file is read as (`primariesOverride`/`transferOverride`;
    /// nil = as the file says; Media tags decoded frames with `effectiveColor`). The file's own
    /// `info.video.color` is never changed. Decoded frames of the file are forgotten so the new
    /// reading shows.
    public func interpretFootage(_ assetID: UUID, _ settings: FootageInterpretation) {
        edit("Interpret Footage") { project in
            guard let i = project.assets.firstIndex(where: { $0.id == assetID }) else { return }
            var reading = settings.interpretation
            reading.primariesOverride = settings.primaries
            reading.transferOverride = settings.transfer
            project.assets[i].interpretation = reading
        }
        services.media.forget(assetID: assetID)
    }

    // MARK: Compositions

    /// Composition ▸ New Composition with these settings; opens it.
    @discardableResult
    public func newComposition(_ settings: CompositionSettings, folder: UUID? = nil) -> UUID? {
        guard settings.problem == nil else {
            statusMessage = settings.problem
            return nil
        }
        var composition = Composition(name: settings.name, size: settings.size, frameRate: settings.frameRate,
                                      duration: settings.frameRate.round(settings.duration), backgroundColor: settings.backgroundColor)
        composition.motionBlur = settings.motionBlur
        composition.motionBlurEnabled = settings.motionBlurEnabled
        composition.blendDomain = settings.blendDomain
        composition.folderID = folder
        extras.reconcile(project: project, active: activeCompositionID)
        let id = addComposition(composition)
        extras.trail = []
        extras.reconcile(project: project, active: activeCompositionID)
        return id
    }

    /// The settings a new composition starts from: the last composition's, numbered.
    public var defaultCompositionSettings: CompositionSettings {
        let base = composition ?? project.compositions.last
        let name = uniqueItemName("Comp \(project.compositions.count + 1)")
        guard let base else { return CompositionSettings(name: name, size: .hd1080, frameRate: .fps30, duration: MediaTime(seconds: 10)) }
        var settings = CompositionSettings(base)
        settings.name = name
        return settings
    }

    /// Composition ▸ Composition Settings (⌘K). Changing the frame rate re-snaps layer in and out
    /// points to the new frames; shortening the length keeps the work area inside it.
    public func applyCompositionSettings(_ settings: CompositionSettings, to id: UUID) {
        guard settings.problem == nil else {
            statusMessage = settings.problem
            return
        }
        edit("Composition Settings") { project in
            project.updateComposition(id) { comp in
                let rateChanged = comp.frameRate != settings.frameRate
                comp.name = settings.name.trimmingCharacters(in: .whitespaces)
                comp.size = settings.size
                comp.frameRate = settings.frameRate
                comp.duration = settings.frameRate.round(settings.duration)
                comp.backgroundColor = settings.backgroundColor
                comp.motionBlur = settings.motionBlur
                comp.motionBlurEnabled = settings.motionBlurEnabled
                comp.blendDomain = settings.blendDomain
                if rateChanged {
                    let rate = comp.frameRate
                    for i in comp.layers.indices {
                        comp.layers[i].inPoint = rate.round(comp.layers[i].inPoint)
                        comp.layers[i].outPoint = max(rate.round(comp.layers[i].outPoint), comp.layers[i].inPoint + rate.frameDuration)
                    }
                }
                let start = min(comp.frameRate.round(comp.workArea.start), comp.duration - comp.frameRate.frameDuration)
                let end = min(max(comp.frameRate.round(comp.workArea.end), start + comp.frameRate.frameDuration), comp.duration)
                comp.workArea = TimeRange(start: start, end: end)
            }
        }
    }

    /// Duplicates compositions; returns the copies.
    @discardableResult
    public func duplicateComposition(_ id: UUID) -> UUID? {
        var copy: UUID?
        edit("Duplicate") { copy = $0.duplicateComposition(id) }
        if let copy { selectedItemIDs = [copy] }
        return copy
    }

    /// File ▸ New Comp from Selection: one composition matching the first selected footage, holding
    /// every selected footage item as layers; opens it.
    @discardableResult
    public func newCompositionFromSelection() -> UUID? {
        let assets = selectedAssets.filter(\.hasVideo) + selectedAssets.filter { !$0.hasVideo }
        let nested = selectedCompositions
        guard let first = assets.first else {
            if let comp = nested.first {
                var settings = CompositionSettings(comp)
                settings.name = uniqueItemName("\(comp.name) Comp")
                guard let id = newComposition(settings) else { return nil }
                addItemsAsLayers(nested.map(\.id), at: .zero)
                return id
            }
            return nil
        }
        var settings = defaultCompositionSettings
        settings.name = uniqueItemName(first.name)
        if let video = first.info.video {
            settings.size = video.displaySize
            settings.frameRate = video.frameRate
        }
        if first.info.duration > .zero { settings.duration = max(first.info.duration, settings.frameRate.frameDuration) }
        guard let id = newComposition(settings) else { return nil }
        addItemsAsLayers(assets.map(\.id) + nested.map(\.id), at: .zero)
        return id
    }

    public var newCompositionFromSelectionProblem: String? {
        selectedAssets.isEmpty && selectedCompositions.isEmpty ? "Select footage or a composition in the Project panel first." : nil
    }

    // MARK: Tabs and the breadcrumb

    /// Opens a composition in the viewer and timeline. `fromNestedLayer` (opening a precomp layer)
    /// remembers where it was opened from, for the breadcrumb.
    public func openComposition(_ id: UUID, fromNestedLayer: Bool = false) {
        guard project.composition(id) != nil else { return }
        extras.reconcile(project: project, active: activeCompositionID)
        if fromNestedLayer, let current = activeCompositionID, current != id {
            if let existing = extras.trail.firstIndex(of: id) {
                extras.trail.removeSubrange(existing...)
            } else {
                extras.trail.append(current)
            }
        } else if !fromNestedLayer {
            if let existing = extras.trail.firstIndex(of: id) { extras.trail.removeSubrange(existing...) } else { extras.trail = [] }
        }
        activateComposition(id)
        extras.reconcile(project: project, active: activeCompositionID)
    }

    /// Opens the nested composition a selected precomp layer shows (Layer ▸ Open Layer Source).
    public func openSelectedLayerSource() {
        guard let layer = leadLayer else { return }
        if let nested = layer.source.compositionID { openComposition(nested, fromNestedLayer: true) }
    }

    /// Goes back along the breadcrumb to `id`.
    public func returnToComposition(_ id: UUID) {
        guard let index = extras.trail.firstIndex(of: id) else { openComposition(id); return }
        extras.trail.removeSubrange(index...)
        activateComposition(id)
        extras.reconcile(project: project, active: activeCompositionID)
    }

    /// Closes a composition's tab. The active one closing activates its neighbour.
    public func closeCompositionTab(_ id: UUID) {
        guard let index = extras.openCompositionIDs.firstIndex(of: id) else { return }
        extras.openCompositionIDs.remove(at: index)
        if activeCompositionID == id, let next = extras.openCompositionIDs[safe: min(index, extras.openCompositionIDs.count - 1)] {
            extras.trail = []
            activateComposition(next)
        }
    }

    /// Layer ▸ Reveal Layer Source in Project: selects the footage or composition a layer shows.
    public func revealLayerSourceInProject() {
        guard let layer = leadLayer else { return }
        if let id = layer.source.assetID ?? layer.source.compositionID { selectedItemIDs = [id] }
    }

    public var revealSourceProblem: String? {
        if let problem = layerProblem, problem != CommandReason.locked { return problem }
        guard let layer = leadLayer else { return CommandReason.noLayer }
        return layer.source.assetID ?? layer.source.compositionID == nil ? "“\(layer.name)” has no source in the project." : nil
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
