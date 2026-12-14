// OWNER: Shell workstream (W8). The Project panel: a details header for the selection (thumbnail, kind,
// size, rate, length, how many layers use it), search, and a sortable outline of folders, compositions
// and footage with columns (name, type, size, frame rate, duration, in use), missing-file badges with
// relinking, renaming in place, context menus, drags into the timeline and the viewer, drops from the
// Finder, and the panel's few buttons along the bottom as in After Effects.
import AppKit
import PhasmaCore
import PhasmaMedia
import SwiftUI
import UniformTypeIdentifiers

/// One row of the outline (folders hold children).
nonisolated struct ProjectNode: Identifiable, Hashable {
    var item: ProjectItem
    var children: [ProjectNode]?
    /// Nesting depth in the outline (for the flattened rows).
    var depth = 0
    var id: UUID { item.id }
    var name: String { item.name }
    var typeName: String { item.typeName }
    var pixels: Int { (item.size?.width ?? 0) * (item.size?.height ?? 0) }
    var fps: Double { item.frameRate?.fps ?? 0 }
    var seconds: Double { item.duration.seconds }
    var usage: Int { item.usage }

    /// The tree for `items`, filtered by `search` (a search shows matches flat), sorted by `order`.
    static func tree(_ items: [ProjectItem], search: String, order: [KeyPathComparator<ProjectNode>]) -> [ProjectNode] {
        let query = search.trimmingCharacters(in: .whitespaces)
        func sorted(_ nodes: [ProjectNode]) -> [ProjectNode] {
            // Folders first, as After Effects lists them, then the chosen order.
            nodes.sorted { a, b in
                if (a.item.kind == .folder) != (b.item.kind == .folder) { return a.item.kind == .folder }
                for comparator in order {
                    let result = comparator.compare(a, b)
                    if result != .orderedSame { return result == .orderedAscending }
                }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
        }
        if !query.isEmpty {
            return sorted(items.filter { $0.kind != .folder && $0.name.localizedCaseInsensitiveContains(query) }.map { ProjectNode(item: $0, children: nil) })
        }
        let folders = Set(items.filter { $0.kind == .folder }.map(\.id))
        let byParent = Dictionary(grouping: items) { item in item.folderID.flatMap { folders.contains($0) ? $0 : nil } }
        func build(_ parent: UUID?, depth: Int) -> [ProjectNode] {
            sorted((byParent[parent] ?? []).map { item in
                ProjectNode(item: item, children: item.kind == .folder && depth < 32 ? build(item.id, depth: depth + 1) : nil)
            })
        }
        return build(nil, depth: 0)
    }

    /// The rows shown: the tree flattened, folders' contents only when `expanded` names them.
    static func visibleRows(_ nodes: [ProjectNode], expanded: Set<UUID>, depth: Int = 0) -> [ProjectNode] {
        nodes.flatMap { node -> [ProjectNode] in
            var row = node
            row.depth = depth
            guard let children = node.children, expanded.contains(node.id) else { return [row] }
            return [row] + visibleRows(children, expanded: expanded, depth: depth + 1)
        }
    }
}

struct ProjectPanel: View {
    let session: EditorSession
    let facts: ProjectFacts
    let state: WorkspaceState
    let actions: WorkspaceActions
    @State private var sortOrder = [KeyPathComparator(\ProjectNode.name)]
    @State private var renaming: UUID?
    @State private var draftName = ""
    @State private var isDropTarget = false
    @State private var expanded: Set<UUID> = []
    @FocusState private var renameFocused: Bool

    var body: some View {
        let nodes = ProjectNode.tree(facts.items, search: state.projectSearch, order: sortOrder)
        VStack(spacing: 0) {
            if !facts.items.isEmpty {
                ProjectDetails(session: session, item: facts.items.first { session.selectedItemIDs.count == 1 && session.selectedItemIDs.contains($0.id) },
                               count: session.selectedItemIDs.count)
                HLine()
            }
            SearchField(text: Binding(get: { state.projectSearch }, set: { state.projectSearch = $0 }), prompt: "Search the project")
                .padding(.horizontal, Theme.space2)
                .padding(.vertical, Theme.space1)
            if facts.items.isEmpty {
                EmptyState(symbol: "tray.and.arrow.down", title: "Nothing in the project yet",
                           detail: "Import footage (⌘I) or drop files here, then make a composition (⌘N).")
                    .onDrop(of: [.fileURL], isTargeted: $isDropTarget) { providers in drop(providers, into: nil) }
            } else {
                table(nodes)
            }
            HLine()
            bottomBar
        }
        .background(Theme.surface)
        .overlay {
            if isDropTarget { RoundedRectangle(cornerRadius: Theme.radiusSmall).strokeBorder(Theme.accent, lineWidth: 2).padding(2) }
        }
    }

    private func table(_ nodes: [ProjectNode]) -> some View {
        Table(of: ProjectNode.self, selection: Binding(get: { session.selectedItemIDs }, set: { ids in
            if session.selectedItemIDs != ids { session.selectedItemIDs = ids }
            state.focusedPanel = .project
        }), sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { node in nameCell(node).frame(minHeight: Theme.rowHeight - 6) }
                .width(min: 120, ideal: 160)
            TableColumn("Type", value: \.typeName) { node in Text(node.typeName).foregroundStyle(Theme.muted).lineLimit(1) }
                .width(min: 60, ideal: 100)
            TableColumn("Size", value: \.pixels) { node in Text(Format.size(node.item.size)).font(Theme.textData).foregroundStyle(Theme.muted) }
                .width(min: 60, ideal: 84)
            TableColumn("Frame Rate", value: \.fps) { node in
                Text(node.item.frameRate.map { Format.number($0.fps, digits: 3) } ?? "").font(Theme.textData).foregroundStyle(Theme.muted)
            }
            .width(min: 44, ideal: 64)
            TableColumn("Duration", value: \.seconds) { node in
                Text(node.item.duration > .zero ? Format.timecode(node.item.duration, rate: node.item.frameRate ?? .fps30) : "")
                    .font(Theme.textData).foregroundStyle(Theme.muted)
            }
            .width(min: 60, ideal: 84)
            TableColumn("In Use", value: \.usage) { node in
                Text(node.item.kind == .folder ? "" : (node.usage == 0 ? "—" : "\(node.usage)")).font(Theme.textData).foregroundStyle(Theme.muted)
                    .help(node.usage == 0 ? "No layer uses this" : "\(node.usage) \(node.usage == 1 ? "layer uses" : "layers use") this")
            }
            .width(min: 40, ideal: 52)
        } rows: {
            ForEach(ProjectNode.visibleRows(nodes, expanded: state.projectSearch.isEmpty ? expanded : [])) { node in
                TableRow(node).itemProvider { provider(for: node) }
            }
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: UUID.self) { ids in
            contextMenu(ids)
        } primaryAction: { ids in
            open(ids)
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTarget) { providers in drop(providers, into: nil) }
        .onKeyPress(.return) {
            guard renaming == nil, session.selectedItemIDs.count == 1, let id = session.selectedItemIDs.first else { return .ignored }
            beginRename(id)
            return .handled
        }
    }

    private func provider(for node: ProjectNode) -> NSItemProvider? {
        switch node.item.kind {
        case .folder: PhasmaPasteboard.itemProvider(PhasmaPasteboard.folder, node.id.uuidString)
        case .composition: PhasmaPasteboard.itemProvider(PhasmaPasteboard.composition, node.id.uuidString)
        default: PhasmaPasteboard.itemProvider(PhasmaPasteboard.asset, node.id.uuidString)
        }
    }

    @ViewBuilder private func nameCell(_ node: ProjectNode) -> some View {
        // Rows are the house's 28 pt (the table's inset adds the rest), as in the timeline and Effect Controls.
        HStack(spacing: Theme.space1) {
            if node.depth > 0 { Color.clear.frame(width: CGFloat(node.depth) * Theme.space4) }
            if node.item.kind == .folder {
                Button {
                    if expanded.contains(node.id) { expanded.remove(node.id) } else { expanded.insert(node.id) }
                } label: {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(expanded.contains(node.id) ? 90 : 0))
                        .foregroundStyle(Theme.muted).frame(width: 12, height: 16).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded.contains(node.id) ? "Collapse \(node.name)" : "Expand \(node.name)")
            } else {
                LabelChip(label: node.item.label).frame(width: 12)
            }
            Image(systemName: node.item.symbol)
                .font(.system(size: Theme.iconMedium))
                .foregroundStyle(node.id == facts.activeCompositionID ? Theme.accent : Theme.muted)
                .frame(width: 18)
            if renaming == node.id {
                TextField("Name", text: $draftName)
                    .textFieldStyle(.plain)
                    .focused($renameFocused)
                    .onSubmit { commitRename() }
                    .onExitCommand { renaming = nil }
            } else {
                Text(node.name).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(node.item.isMissing ? Theme.danger : Theme.fg)
            }
            ProxyBadge(session: session, assetID: node.id)
            if node.item.isMissing {
                Button {
                    actions.relink(node.id)
                } label: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.danger)
                }
                .buttonStyle(.plain)
                .help("The file is missing. Click to find it.")
                .accessibilityLabel("Missing file: relink")
            }
        }
        .onDrop(of: [UTType(PhasmaPasteboard.asset.rawValue) ?? .data, UTType(PhasmaPasteboard.composition.rawValue) ?? .data,
                     UTType(PhasmaPasteboard.folder.rawValue) ?? .data, .fileURL], isTargeted: nil) { providers in
            node.item.kind == .folder ? drop(providers, into: node.id) : drop(providers, into: node.item.folderID)
        }
    }

    @ViewBuilder private func contextMenu(_ ids: Set<UUID>) -> some View {
        let items = facts.items.filter { ids.contains($0.id) }
        if items.count == 1, let item = items.first {
            if item.kind == .composition {
                Button("Open Composition") { session.openComposition(item.id) }
                Button("Composition Settings…") { state.dialog = .compositionSettings(item.id) }
            } else if item.kind != .folder {
                Button("Add to Composition") { session.addItemsAsLayers([item.id]) }
                    .disabled(because: facts.activeCompositionID == nil ? CommandReason.noComposition : nil)
                Button("Interpret Footage…") { state.dialog = .interpretFootage(item.id) }.disabled(item.kind == .sound)
                Button("Replace Footage…") { actions.replaceFootage(item.id) }
                if item.isMissing { Button("Relink…") { actions.relink(item.id) } }
                Menu("Proxy") {
                    Button("Create Proxy") { session.selectedItemIDs = [item.id]; actions.perform(.createProxy) }
                    Button("Attach Proxy…") { session.selectedItemIDs = [item.id]; actions.perform(.attachProxy) }
                    if session.extras.proxyJobs[item.id] != nil { Button("Stop Making the Proxy") { session.cancelProxy(for: item.id) } }
                    Divider()
                    Button("Detach Proxy") { session.selectedItemIDs = [item.id]; actions.perform(.detachProxy) }
                        .disabled(session.extras.proxyStates[item.id] == nil)
                }
                .disabled(item.kind != .movie)
                Button("Reveal in Finder") { actions.revealInFinder(item.url) }
            }
            Divider()
            Button("Rename") { beginRename(item.id) }
        }
        if !items.isEmpty {
            if items.contains(where: { $0.kind != .folder && $0.kind != .composition }) || items.contains(where: { $0.kind == .composition }) {
                Button("New Comp from Selection") {
                    session.selectedItemIDs = ids
                    session.newCompositionFromSelection()
                }
            }
            Button("Duplicate") { session.duplicateItems(ids) }
            Menu("Label") {
                ForEach(LabelColor.allCases, id: \.self) { label in
                    Button(label.rawValue.capitalized) { session.setItemLabel(label, for: ids) }
                }
            }
            Menu("Move to Folder") {
                Button("Top Level") { session.moveItems(ids, into: nil) }
                Divider()
                ForEach(facts.items.filter { $0.kind == .folder && !ids.contains($0.id) }) { folder in
                    Button(folder.name) { session.moveItems(ids, into: folder.id) }
                }
            }
            Divider()
            Button("Delete") { actions.confirmDelete(ids) }
        } else {
            Button("New Composition…") { state.dialog = .newComposition }
            Button("New Folder") { session.newFolder() }
            Button("Import File…") { actions.perform(.importFile) }
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 0) {
            IconButton(symbol: "square.and.arrow.down", help: "Import file (⌘I)", size: 26) { actions.perform(.importFile) }
            IconButton(symbol: "folder.badge.plus", help: "New folder (⌥⇧⌘N)", size: 26) { session.newFolder() }
            IconButton(symbol: "plus.square.on.square", help: "New composition (⌘N)", size: 26) { state.dialog = .newComposition }
            IconButton(symbol: "slider.horizontal.below.rectangle", help: "Interpret footage (⌥⌘G)", size: 26,
                       disabledReason: interpretProblem) { actions.perform(.interpretFootage) }
            Spacer()
            Text(itemCount).font(Theme.textLabel).foregroundStyle(Theme.muted)
            IconButton(symbol: "trash", help: "Delete", size: 26, disabledReason: session.selectedItemIDs.isEmpty ? CommandReason.noItem : nil) {
                actions.confirmDelete(session.selectedItemIDs)
            }
        }
        .padding(.horizontal, Theme.space1)
        .frame(height: Theme.rowHeight + 4)
    }

    /// From the facts, so the bar doesn't follow every edit.
    private var interpretProblem: String? {
        let chosen = facts.items.filter { session.selectedItemIDs.contains($0.id) }
        guard chosen.count == 1, let item = chosen.first, [.movie, .still, .sequence].contains(item.kind) else {
            return "Select one footage item in the Project panel first."
        }
        return nil
    }

    private var itemCount: String {
        let count = facts.items.filter { $0.kind != .folder }.count
        return count == 1 ? "1 item" : "\(count) items"
    }

    private func open(_ ids: Set<UUID>) {
        guard ids.count == 1, let id = ids.first, let item = facts.items.first(where: { $0.id == id }) else { return }
        switch item.kind {
        case .composition: session.openComposition(id)
        case .folder: break
        default:
            if item.isMissing { actions.relink(id) } else if session.composition != nil { session.addItemsAsLayers([id]) } else { session.newCompositionFromSelection() }
        }
    }

    private func beginRename(_ id: UUID) {
        draftName = session.itemName(id) ?? ""
        renaming = id
        DispatchQueue.main.async { renameFocused = true }
    }

    private func commitRename() {
        if let id = renaming { session.renameItem(id, to: draftName) }
        renaming = nil
    }

    /// Files from the Finder import (into `folder`); project items move into `folder`.
    private func drop(_ providers: [NSItemProvider], into folder: UUID?) -> Bool {
        var handled = false
        for provider in providers {
            for type in [PhasmaPasteboard.asset, PhasmaPasteboard.composition, PhasmaPasteboard.folder] where provider.hasItemConformingToTypeIdentifier(type.rawValue) {
                handled = true
                _ = provider.loadDataRepresentation(forTypeIdentifier: type.rawValue) { data, _ in
                    guard let data, let string = String(data: data, encoding: .utf8), let id = UUID(uuidString: string) else { return }
                    Task { @MainActor in session.moveItems([id], into: folder) }
                }
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in await session.importItems([url], into: folder) }
                }
            }
        }
        return handled
    }
}

/// The details header: what the one selected item is.
private struct ProjectDetails: View {
    let session: EditorSession
    let item: ProjectItem?
    let count: Int
    @State private var thumbnail: CGImage?

    var body: some View {
        HStack(alignment: .top, spacing: Theme.space3) {
            ZStack {
                RoundedRectangle(cornerRadius: Theme.radiusSmall).fill(Theme.stage)
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 2).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSmall))
                } else {
                    Image(systemName: item?.symbol ?? "tray").font(.system(size: 18, weight: .light)).foregroundStyle(Theme.muted)
                }
            }
            .frame(width: Theme.thumbnailHeight * 16 / 9, height: Theme.thumbnailHeight)
            VStack(alignment: .leading, spacing: 2) {
                if let item {
                    Text(item.name).font(Theme.textHeading).lineLimit(1).truncationMode(.middle)
                    Text(detailLine(item)).font(Theme.textLabel).foregroundStyle(Theme.muted).lineLimit(2)
                    Text(usageLine(item)).font(Theme.textLabel).foregroundStyle(item.isMissing ? Theme.danger : Theme.muted).lineLimit(1)
                } else {
                    Text(count > 1 ? "\(count) items selected" : "No item selected").font(Theme.textHeading).foregroundStyle(Theme.muted)
                    Text("Double-click a composition to open it.").font(Theme.textLabel).foregroundStyle(Theme.muted)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Theme.space2)
        .frame(height: Theme.thumbnailHeight + Theme.space2 * 2)
        .task(id: item?.id) { await loadThumbnail() }
    }

    private func detailLine(_ item: ProjectItem) -> String {
        var parts: [String] = [item.typeName]
        if let size = item.size { parts.append("\(size.width) × \(size.height)") }
        if let rate = item.frameRate, item.kind != .still { parts.append(rate.title) }
        if item.duration > .zero { parts.append(Format.timecode(item.duration, rate: item.frameRate ?? .fps30)) }
        if item.fileSize > 0 { parts.append(Format.bytes(item.fileSize)) }
        return parts.joined(separator: " · ")
    }

    private func usageLine(_ item: ProjectItem) -> String {
        if item.isMissing { return "The file is missing — relink it from its context menu." }
        if item.kind == .folder { return "" }
        return item.usage == 0 ? "Not used in any composition" : "Used \(item.usage) \(item.usage == 1 ? "time" : "times")"
    }

    private func loadThumbnail() async {
        thumbnail = nil
        guard let item, let asset = session.project.asset(item.id), asset.hasVideo, !item.isMissing else { return }
        let middle = asset.info.duration.scaled(by: 0.25)
        thumbnail = await session.services.media.thumbnail(for: asset, at: middle, maxPixelHeight: Int(Theme.thumbnailHeight * 2))
    }
}

/// A footage row's proxy mark: a P when it has a proxy (filled while proxies are in use), a warning
/// colour when the proxy's file is missing, a spinner-free hourglass while one is being made. Reads
/// only `SessionExtras`' narrow proxy facts.
struct ProxyBadge: View {
    let session: EditorSession
    let assetID: UUID

    var body: some View {
        let extras = session.extras
        if extras.proxyJobs[assetID] != nil {
            Image(systemName: "hourglass")
                .font(.system(size: Theme.iconSmall))
                .foregroundStyle(Theme.muted)
                .help("Making a proxy")
                .accessibilityLabel("Making a proxy")
        } else if let state = extras.proxyStates[assetID] {
            let inUse = extras.usesProxies && state == .attached
            Image(systemName: inUse ? "p.square.fill" : "p.square")
                .font(.system(size: Theme.iconSmall))
                .foregroundStyle(state == .missing ? Theme.danger : (inUse ? Theme.accent : Theme.muted))
                .help(state == .missing ? "The proxy's file is missing: the original is shown."
                      : inUse ? "Editing with its proxy (exports use the original)." : "Has a proxy (File ▸ Proxy ▸ Use Proxies to edit with it).")
                .accessibilityLabel(state == .missing ? "Proxy missing" : inUse ? "Proxy in use" : "Has a proxy")
        }
    }
}
