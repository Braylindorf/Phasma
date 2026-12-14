// OWNER: Interface workstream (U1, Round 5B). What Effects & Presets lists, as plain values (headless,
// so tests check it): the saved animation presets, the recently used effects, then every
// `EffectCatalog` descriptor by category — the text animations first, in their families
// (`EffectDescriptor.group`) as sub-folders, in the library's own order; the other categories in
// After Effects' folder order with their effects by name. A search keeps what every word of it
// matches (name, family, summary or category) and opens every folder.
import Foundation
import PhasmaCore

/// One row of Effects & Presets.
struct EffectsBrowserNode: Hashable, Sendable, Identifiable {
    enum Kind: Hashable, Sendable {
        case folder
        /// An effect, by descriptor id.
        case effect(String)
        /// A saved animation preset.
        case preset(UUID)
    }

    /// Unique in the tree ("folder:Text Animations/Entrances", "effect:blur.gaussian",
    /// "recent:blur.gaussian"): the same effect can show under Recently Used and its category.
    var id: String
    var kind: Kind
    var title: String
    /// One sentence under the name (text animations), or empty.
    var summary: String = ""
    /// Where it lives, shown beside it in search results ("Blur & Sharpen").
    var detail: String = ""
    /// True for a row that plays a moving preview (see `EffectsBrowserTree.previews`).
    var previews: Bool = false
    var children: [EffectsBrowserNode]? = nil

    var effectID: String? { if case .effect(let id) = kind { id } else { nil } }
    var isFolder: Bool { kind == .folder }
    /// Every effect or preset beneath (folders aren't counted).
    var leafCount: Int { children.map { $0.reduce(0) { $0 + ($1.isFolder ? $1.leafCount : 1) } } ?? 0 }
}

enum EffectsBrowserTree {
    static let presetsTitle = "Animation Presets"
    static let recentTitle = "Recently Used"

    /// True when an effect's row plays a preview: text animations always; an effect that draws along
    /// the layer's own paths (Energy) when a text or shape layer is selected.
    static func previews(_ descriptor: EffectDescriptor, pathLayerSelected: Bool) -> Bool {
        descriptor.kind == .text || descriptor.contourInput != nil && pathLayerSelected
    }

    /// The rows for `query`. `descriptors` is the catalog in registration order.
    static func build(query: String, descriptors: [EffectDescriptor], presets: [(id: UUID, name: String)], recent: [String],
                      pathLayerSelected: Bool) -> [EffectsBrowserNode] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let searching = !words.isEmpty
        func matches(_ fields: String...) -> Bool {
            let haystack = fields.joined(separator: " ").lowercased()
            return words.allSatisfy { haystack.contains($0) }
        }
        func row(_ d: EffectDescriptor, prefix: String = "effect") -> EffectsBrowserNode {
            EffectsBrowserNode(id: "\(prefix):\(d.id)", kind: .effect(d.id), title: d.name, summary: d.kind == .text ? d.summary : "",
                               detail: d.group.map { "\(d.category) ▸ \($0)" } ?? d.category,
                               previews: previews(d, pathLayerSelected: pathLayerSelected))
        }
        func descriptorMatches(_ d: EffectDescriptor) -> Bool { matches(d.name, d.category, d.group ?? "", d.summary) }

        var result: [EffectsBrowserNode] = []
        let presetRows = presets.filter { matches($0.name, presetsTitle) }
            .map { EffectsBrowserNode(id: "preset:\($0.id.uuidString)", kind: .preset($0.id), title: $0.name, detail: presetsTitle) }
        // The presets folder stays (empty) while browsing, so it is clear where saved presets go.
        if !presetRows.isEmpty || !searching {
            result.append(EffectsBrowserNode(id: "folder:\(presetsTitle)", kind: .folder, title: presetsTitle, children: presetRows))
        }
        if !searching {
            let byID = Dictionary(descriptors.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let recentRows = recent.compactMap { byID[$0] }.map { row($0, prefix: "recent") }
            if !recentRows.isEmpty {
                result.append(EffectsBrowserNode(id: "folder:\(recentTitle)", kind: .folder, title: recentTitle, children: recentRows))
            }
        }

        // Text animations: families in the order the library first names them, animations in its order.
        let text = descriptors.filter { $0.category == TextEffects.category && descriptorMatches($0) }
        if !text.isEmpty {
            var families: [String] = []
            for d in text where !families.contains(d.group ?? "") { families.append(d.group ?? "") }
            let base = "folder:\(TextEffects.category)"
            let children: [EffectsBrowserNode] = families.flatMap { family -> [EffectsBrowserNode] in
                let rows = text.filter { ($0.group ?? "") == family }.map { row($0) }
                // An animation without a family sits directly in the category.
                if family.isEmpty { return rows }
                return [EffectsBrowserNode(id: "\(base)/\(family)", kind: .folder, title: family, children: rows)]
            }
            result.append(EffectsBrowserNode(id: base, kind: .folder, title: TextEffects.category, children: children))
        }

        let others = descriptors.filter { $0.category != TextEffects.category && descriptorMatches($0) }
        let byCategory = Dictionary(grouping: others, by: \.category)
        for category in byCategory.keys.sorted(by: categoryOrder) {
            let rows = (byCategory[category] ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map { row($0) }
            result.append(EffectsBrowserNode(id: "folder:\(category)", kind: .folder, title: category, children: rows))
        }
        return result
    }

    /// Every row in reading order with every folder open (search results; tests).
    static func flattened(_ nodes: [EffectsBrowserNode]) -> [EffectsBrowserNode] {
        nodes.flatMap { [$0] + flattened($0.children ?? []) }
    }

    /// After Effects' folder order, then anything else alphabetically.
    static let knownOrder = ["Audio", "Blur & Sharpen", "Channel", "Color Correction", "Distort", "Expression Controls", "Generate", "Keying", "Matte",
                             "Noise & Grain", "Perspective", "Simulation", "Stylize", "Text", "Time", "Transition", "Utility"]

    static func categoryOrder(_ a: String, _ b: String) -> Bool {
        let ia = knownOrder.firstIndex(of: a) ?? Int.max, ib = knownOrder.firstIndex(of: b) ?? Int.max
        return ia == ib ? a < b : ia < ib
    }
}
