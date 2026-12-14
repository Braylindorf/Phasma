// OWNER: Shell. Helpers the session's commands use on top of Core's editing operations, and the saved
// animation presets the Effects & Presets panel lists. (This began as the Shell's Round 1 stand-ins for
// Core; the operations and types Core now provides were replaced by Core's at the merge.)
import Foundation
import PhasmaCore

/// An animation preset as the Effects & Presets panel keeps it: Core's `AnimationPreset` (what is
/// applied, by `AnimationPreset.apply`), plus an id to list and delete it by. Saved in the app's
/// settings, shared by every project.
nonisolated struct SavedAnimationPreset: Hashable, Sendable, Codable, Identifiable {
    var id: UUID
    var preset: AnimationPreset
    /// A text layer's whole animators and outline (Round 5). Nil in presets saved before, and when
    /// the source wasn't text.
    var text: SavedTextAnimation?

    var name: String { preset.name }

    init(id: UUID = UUID(), preset: AnimationPreset, text: SavedTextAnimation? = nil) {
        self.id = id
        self.preset = preset
        self.text = text
    }
}

// MARK: - Internals used above

extension Layer {
    /// New ids for masks, effects, shape items and keyframes (so a copy shares none with its original).
    mutating func refreshIDs() {
        for m in masks.indices { masks[m].id = UUID() }
        for e in effects.indices { effects[e].id = UUID() }
        if case .shape(var data) = source {
            func renew(_ items: inout [ShapeItem]) {
                for i in items.indices {
                    items[i].id = UUID()
                    renew(&items[i].items)
                }
            }
            renew(&data.contents)
            source = .shape(data)
        }
        mapAnimatedProperties { property in
            for k in property.keyframes.indices { property.keyframes[k].id = UUID() }
        }
    }

    /// Calls `body` on every stored property of the layer that can carry keyframes.
    mutating func mapAnimatedProperties(_ body: (inout AnimatedProperty) -> Void) {
        for node in propertyTree().flatMap(\.properties) {
            guard let property = property(at: node.path), property.isAnimated || property.expression != nil else { continue }
            var copy = property
            body(&copy)
            if copy != property { setProperty(copy, at: node.path) }
        }
        if isTimeRemapEnabled == false, timeRemap.isAnimated { body(&timeRemap) }
    }
}

extension Project {
    /// "Comp 1" → "Comp 2", "Title" → "Title 2": the next name of that form not in `names`.
    static func nextName(_ name: String, among names: Set<String>) -> String {
        var parts = name.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        var number = 2
        if parts.count > 1, let last = parts.last, let n = Int(last) {
            number = n + 1
            parts.removeLast()
        }
        let base = parts.joined(separator: " ")
        while names.contains("\(base) \(number)") { number += 1 }
        return "\(base) \(number)"
    }
}
