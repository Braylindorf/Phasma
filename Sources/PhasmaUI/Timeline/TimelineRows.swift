// OWNER: Timeline workstream. The outline as a flat list of rows: layers top first, and under each open
// layer the groups and properties of `Layer.propertyTree()` that are twirled open, revealed by a shortcut
// (P S R T A U E M L F) or matched by the search field. The rows are the one list the outline, the time
// area, the graph editor, hit-testing, accessibility and snapshots all index.
import CoreGraphics
import Foundation
import PhasmaCore

/// What one outline row shows.
enum TimelineRowKind: Hashable, Sendable {
    case layer
    /// A group of properties (Transform, Masks, one mask, an effect, a shape group, a text animator).
    case group
    case property
    /// The expression editor under a property that has an expression.
    case expression
}

struct TimelineRow: Hashable, Sendable, Identifiable {
    var kind: TimelineRowKind
    var layerID: UUID
    /// The layer's index in `composition.layers` (0 = top), so drawing never searches for it.
    var layerIndex: Int
    /// Empty for layer rows.
    var path: PropertyPath
    var name: String
    /// 0 for layer rows; a top-level group is 1.
    var depth: Int
    var spec: PropertySpec?
    /// For layer and group rows: open (its children follow). Always false for properties.
    var isExpanded: Bool
    /// For layer and group rows: there is something to twirl open.
    var hasChildren: Bool
    /// False for a disabled effect, mask, shape item or animator, and everything inside it (shown dimmed).
    var isEnabled: Bool
    /// Group rows: every property path beneath, for the summary keys drawn on the row.
    var descendants: [PropertyPath]
    var height: CGFloat

    struct ID: Hashable, Sendable {
        var kind: TimelineRowKind
        var layerID: UUID
        var path: PropertyPath
    }

    var id: ID { ID(kind: kind, layerID: layerID, path: path) }
}

/// A group row's identity, for its twirl state.
struct GroupKey: Hashable, Sendable {
    var layerID: UUID
    var path: PropertyPath
}

/// What a reveal shortcut asked to show for one layer: only these properties (and the groups that hold
/// them). `flat` = the properties sit directly under the layer, as After Effects shows P, S, R, T and A.
struct RevealFilter: Hashable, Sendable {
    var paths: Set<PropertyPath>
    var flat: Bool
}

/// The outline's twirl and reveal state: view state, not part of the document.
struct OutlineState: Hashable, Sendable {
    var expandedLayers: Set<UUID> = []
    var expandedGroups: Set<GroupKey> = []
    /// Layers showing only what a reveal shortcut asked for. Twirling such a layer closed clears it.
    var reveal: [UUID: RevealFilter] = [:]
    /// Expression rows twirled closed (they show by default under a property with an expression).
    var collapsedExpressions: Set<GroupKey> = []
    /// The search field: properties (and layers) whose names contain it, case-insensitively.
    var search = ""
}

/// Property trees are rebuilt only for layers that changed (`Layer` equality is cheap for unchanged
/// layers: their arrays share storage).
final class PropertyTreeCache {
    private var entries: [UUID: (layer: Layer, tree: [PropertyNode])] = [:]
    private(set) var builds = 0

    func tree(for layer: Layer) -> [PropertyNode] {
        if let entry = entries[layer.id], entry.layer == layer { return entry.tree }
        let tree = WaveformRows.adding(to: TextSettings.adding(to: TextPathRows.adding(to: layer.propertyTree(), for: layer), for: layer), for: layer)
        builds += 1
        entries[layer.id] = (layer, tree)
        return tree
    }

    /// Forgets layers that are gone.
    func prune(keeping ids: Set<UUID>) {
        if entries.count > ids.count * 2 + 16 { entries = entries.filter { ids.contains($0.key) } }
    }
}

/// Each layer's rows, kept while the layer and its part of the outline state are unchanged, so an edit
/// (a key drag, a scrub) rebuilds only the rows of the layer it touched.
final class RowCache {
    struct Key: Equatable {
        var expanded: Bool
        var reveal: RevealFilter?
        var groups: Set<PropertyPath>
        var collapsedExpressions: Set<PropertyPath>
        var search: String
    }

    fileprivate var entries: [UUID: (layer: Layer, key: Key, rows: [TimelineRow])] = [:]
    /// The outline state revision the entries were built for: while it holds, only layers are compared.
    fileprivate var stateRevision = -1
    private(set) var builds = 0

    fileprivate func noteBuild() { builds += 1 }

    func prune(keeping ids: Set<UUID>) {
        if entries.count > ids.count * 2 + 16 { entries = entries.filter { ids.contains($0.key) } }
    }
}

enum TimelineRowBuilder {
    /// The rows for `composition` as `state` shows it. With a `cache`, layers whose rows can't have
    /// changed reuse them.
    static func rows(for composition: Composition, state: OutlineState, trees: PropertyTreeCache, cache: RowCache? = nil,
                     stateRevision: Int = -1) -> [TimelineRow] {
        var rows: [TimelineRow] = []
        rows.reserveCapacity(composition.layers.count + 16)
        let search = state.search.trimmingCharacters(in: .whitespaces).lowercased()
        var groupsByLayer: [UUID: Set<PropertyPath>] = [:], collapsedByLayer: [UUID: Set<PropertyPath>] = [:]
        let stateUnchanged = stateRevision >= 0 && cache?.stateRevision == stateRevision
        defer { cache?.stateRevision = stateRevision }
        if cache != nil && !stateUnchanged {
            for key in state.expandedGroups { groupsByLayer[key.layerID, default: []].insert(key.path) }
            for key in state.collapsedExpressions { collapsedByLayer[key.layerID, default: []].insert(key.path) }
        }
        for (index, layer) in composition.layers.enumerated() {
            if composition.hidesShyLayers && layer.switches.isShy { continue }
            guard let cache else {
                layerRows(layer, index: index, state: state, search: search, trees: trees, into: &rows)
                continue
            }
            if stateUnchanged, let entry = cache.entries[layer.id], entry.rows.first?.layerIndex == index, entry.layer == layer {
                rows.append(contentsOf: entry.rows)
                continue
            }
            let key = RowCache.Key(expanded: state.expandedLayers.contains(layer.id), reveal: state.reveal[layer.id],
                                   groups: groupsByLayer[layer.id] ?? [], collapsedExpressions: collapsedByLayer[layer.id] ?? [], search: search)
            if let entry = cache.entries[layer.id], entry.key == key, entry.layer == layer {
                if entry.rows.first?.layerIndex == index {
                    rows.append(contentsOf: entry.rows)
                } else {
                    // The layer moved in the stack: same rows, new index.
                    var moved = entry.rows
                    for i in moved.indices { moved[i].layerIndex = index }
                    cache.entries[layer.id] = (layer, key, moved)
                    rows.append(contentsOf: moved)
                }
                continue
            }
            var own: [TimelineRow] = []
            layerRows(layer, index: index, state: state, search: search, trees: trees, into: &own)
            cache.noteBuild()
            cache.entries[layer.id] = (layer, key, own)
            rows.append(contentsOf: own)
        }
        return rows
    }

    /// One layer's rows (none when a search hides it).
    static func layerRows(_ layer: Layer, index: Int, state: OutlineState, search: String, trees: PropertyTreeCache,
                                  into rows: inout [TimelineRow]) {
        let rowHeight = Theme.Timeline.rowHeight
        do {
            let filter: RevealFilter?
            if search.isEmpty {
                filter = state.reveal[layer.id].map { followingPosition($0, on: layer) }
            } else {
                // Searching shows every property whose name matches, under every layer.
                let tree = trees.tree(for: layer)
                let matches = Set(allNodes(tree).filter { $0.name.lowercased().contains(search) }.map(\.path))
                if matches.isEmpty && !layer.name.lowercased().contains(search) { return }
                filter = RevealFilter(paths: matches, flat: false)
            }
            let expanded = state.expandedLayers.contains(layer.id) || filter.map { !$0.paths.isEmpty } ?? false
            rows.append(TimelineRow(kind: .layer, layerID: layer.id, layerIndex: index, path: PropertyPath([]), name: layer.name,
                                    depth: 0, spec: nil, isExpanded: expanded, hasChildren: true, isEnabled: true,
                                    descendants: [], height: rowHeight))
            guard expanded else { return }
            let tree = trees.tree(for: layer)
            if let filter, filter.flat {
                for node in allNodes(tree) where node.spec != nil && filter.paths.contains(node.path) {
                    appendProperty(node, layer: layer, index: index, depth: 1, enabled: true, state: state, to: &rows)
                }
            } else {
                for node in tree {
                    append(node, layer: layer, index: index, depth: 1, enabled: true, filter: filter, state: state, to: &rows)
                }
            }
        }
    }

    /// A reveal that named Position as it was stored before Separate Dimensions changed it (P showed
    /// Position, then it was separated; or X and Y, then joined) shows Position as it is stored now.
    static func followingPosition(_ filter: RevealFilter, on layer: Layer) -> RevealFilter {
        let dimensions: Set<PropertyPath> = [.xPosition, .yPosition, .zPosition]
        var result = filter
        if layer.isPositionSeparated, result.paths.remove(.position) != nil {
            result.paths.formUnion(layer.positionPaths)
        } else if !layer.isPositionSeparated, !result.paths.isDisjoint(with: dimensions) {
            result.paths.subtract(dimensions)
            result.paths.insert(.position)
        }
        return result
    }

    private static func append(_ node: PropertyNode, layer: Layer, index: Int, depth: Int, enabled: Bool, filter: RevealFilter?,
                               state: OutlineState, to rows: inout [TimelineRow]) {
        let isEnabled = enabled && node.isEnabled
        if node.spec != nil {
            if let filter, !filter.paths.contains(node.path) { return }
            appendProperty(node, layer: layer, index: index, depth: depth, enabled: isEnabled, state: state, to: &rows)
            return
        }
        let key = GroupKey(layerID: layer.id, path: node.path)
        var expanded = state.expandedGroups.contains(key)
        if let filter {
            let shownBelow = node.children.contains { contains($0, any: filter.paths) }
            guard shownBelow || filter.paths.contains(node.path) else { return }
            // A group a reveal named itself stays closed until twirled; one that holds revealed rows opens.
            expanded = expanded || shownBelow
        }
        rows.append(TimelineRow(kind: .group, layerID: layer.id, layerIndex: index, path: node.path, name: node.name, depth: depth,
                                spec: nil, isExpanded: expanded, hasChildren: !node.children.isEmpty, isEnabled: isEnabled,
                                descendants: node.properties.map(\.path), height: Theme.Timeline.rowHeight))
        guard expanded else { return }
        // Inside a group the reveal named itself, everything shows.
        let inner = filter.flatMap { $0.paths.contains(node.path) ? nil : $0 }
        for child in node.children {
            append(child, layer: layer, index: index, depth: depth + 1, enabled: isEnabled, filter: inner, state: state, to: &rows)
        }
    }

    private static func appendProperty(_ node: PropertyNode, layer: Layer, index: Int, depth: Int, enabled: Bool,
                                       state: OutlineState, to rows: inout [TimelineRow]) {
        rows.append(TimelineRow(kind: .property, layerID: layer.id, layerIndex: index, path: node.path, name: node.name, depth: depth,
                                spec: node.spec, isExpanded: false, hasChildren: false, isEnabled: enabled, descendants: [],
                                height: node.path == WaveformRows.picture ? WaveformRows.height : Theme.Timeline.rowHeight))
        guard let expression = layer.property(at: node.path)?.expression,
              !state.collapsedExpressions.contains(GroupKey(layerID: layer.id, path: node.path)) else { return }
        rows.append(TimelineRow(kind: .expression, layerID: layer.id, layerIndex: index, path: node.path, name: "Expression: \(node.name)",
                                depth: depth + 1, spec: node.spec, isExpanded: false, hasChildren: false, isEnabled: enabled && expression.isEnabled,
                                descendants: [], height: expressionHeight(expression.text)))
    }

    /// An expression row is as tall as its text (up to eight lines), and never shorter than a row.
    static func expressionHeight(_ text: String) -> CGFloat {
        let lines = min(max(text.split(separator: "\n", omittingEmptySubsequences: false).count, 1), 8)
        return max(Theme.Timeline.rowHeight, CGFloat(lines) * Theme.Timeline.expressionLineHeight + Theme.space2)
    }

    static func allNodes(_ nodes: [PropertyNode]) -> [PropertyNode] {
        nodes.flatMap { [$0] + allNodes($0.children) }
    }

    static func contains(_ node: PropertyNode, any paths: Set<PropertyPath>) -> Bool {
        paths.contains(node.path) || node.children.contains { contains($0, any: paths) }
    }
}

// MARK: - Reveal shortcuts

/// After Effects' property reveal keys.
enum RevealKind: Hashable, Sendable {
    /// P S R T A, and ⇧ to add to what is shown.
    case position, scale, rotation, opacity, anchorPoint
    /// U: properties with keyframes or an expression. UU: properties changed from their defaults.
    case animated, changed
    /// E: the effects. M: mask paths. MM: every mask property. L: audio levels. F: mask feather.
    case effects, maskPaths, masks, audioLevels, maskFeather

    /// True for the transform reveals, which show their property directly under the layer.
    var isFlat: Bool {
        switch self {
        case .position, .scale, .rotation, .opacity, .anchorPoint, .audioLevels: true
        default: false
        }
    }

    /// The paths this reveal shows on `layer` (nil when the layer has none of them).
    func paths(on layer: Layer, tree: [PropertyNode]) -> Set<PropertyPath> {
        switch self {
        case .position: return Set(layer.positionPaths)
        case .scale: return [.scale]
        case .rotation:
            return layer.switches.is3D ? [.rotation, .orientation, .xRotation, .yRotation] : [.rotation]
        case .opacity: return [.opacity]
        case .anchorPoint: return [.anchorPoint]
        case .audioLevels: return layer.hasAudioProperties ? [.audioLevels] : []
        case .animated:
            return Set(layer.animatedProperties().map(\.path))
        case .changed:
            return Set(TimelineRowBuilder.allNodes(tree).compactMap { node -> PropertyPath? in
                guard let spec = node.spec, let property = layer.property(at: node.path) else { return nil }
                return property.isAnimated || property.expression != nil || property.base != spec.defaultValue ? node.path : nil
            })
        case .effects:
            return Set(layer.effects.map { PropertyPath(["effects"]).appending($0.id) })
        case .maskPaths:
            return Set(layer.masks.map { PropertyPath(["masks"]).appending($0.id).appending("path") })
        case .masks:
            return Set(layer.masks.flatMap { mask in Mask.specs.map { PropertyPath(["masks"]).appending(mask.id).appending($0.id) } })
        case .maskFeather:
            return Set(layer.masks.map { PropertyPath(["masks"]).appending($0.id).appending("feather") })
        }
    }
}
