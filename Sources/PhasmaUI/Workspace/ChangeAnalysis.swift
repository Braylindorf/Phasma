// OWNER: Viewer and timeline workstream (B1). What one `SessionChange` means for the views that draw the
// active composition: which layers changed, and whether a layer changed only in the values of some
// properties (a scrub, a key drag) or in anything else (timing, switches, names, structure) — so the
// viewer, the timeline and the session observer redraw only what a change can have touched.
import Foundation
import PhasmaCore

/// How one layer differs between the composition shown before a change and the one shown after.
enum LayerEdit: Equatable {
    /// The same layer.
    case none
    /// Only these properties differ (keyframes, values or expressions); everything else — timing,
    /// switches, name, source structure, masks and effects as lists — is the same.
    case properties(Set<PropertyPath>)
    /// Something other than property values changed (or the layer appeared or went).
    case other

    /// Compares `old` and `new`, given the properties the change set lists for the layer. Exact: it
    /// writes the listed properties' new values into a copy of `old` and compares the result with
    /// `new`, so a change it calls `.properties` really touched nothing else.
    static func of(old: Layer?, new: Layer?, properties: Set<PropertyPath>) -> LayerEdit {
        guard let old, let new else { return old == nil && new == nil ? .none : .other }
        if old == new { return .none }
        guard !properties.isEmpty else { return .other }
        var patched = old
        for path in properties {
            guard let property = new.property(at: path), patched.setProperty(property, at: path) else { return .other }
        }
        return patched == new ? .properties(properties) : .other
    }
}

/// The active composition's part of a change, as the views read it.
struct CompositionDamage {
    /// True when the views should treat everything as changed: a different composition, a structural
    /// change, re-interpreted media, or a change set that couldn't be narrowed.
    var isEverything: Bool
    /// Each changed layer and how it changed (empty when `isEverything`).
    var layers: [UUID: LayerEdit]

    static let nothing = CompositionDamage(isEverything: false, layers: [:])
    static let everything = CompositionDamage(isEverything: true, layers: [:])

    var isEmpty: Bool { !isEverything && layers.isEmpty }

    /// The properties of `layerID` that changed, when only properties changed on it; nil when the layer
    /// changed in other ways or `isEverything`.
    func changedProperties(of layerID: UUID) -> Set<PropertyPath>? {
        guard !isEverything else { return nil }
        switch layers[layerID] {
        case .none?, nil: return []
        case .properties(let paths)?: return paths
        case .other?: return nil
        }
    }

    /// True when `layerID` changed in any way (or everything may have).
    func touches(_ layerID: UUID) -> Bool { isEverything || (layers[layerID].map { $0 != .none } ?? false) }

    /// The damage of `change` between the composition shown before (`old`) and after (`new`).
    /// `compositionChanged` adds what the change set can't say: whether `old` and `new` differ in their
    /// own settings (work area, markers, size…), which the views draw too.
    @MainActor
    static func of(_ change: SessionChange, old: Composition?, new: Composition?) -> CompositionDamage {
        // The viewer, the timeline and the session observer each ask about the same change (they are
        // all up to date with the same composition): the answer is worked out once.
        if let last = memo, last.change == change.changes, last.old == old, last.new == new { return last.damage }
        let damage = compute(change, old: old, new: new)
        memo = (change.changes, old, new, damage)
        return damage
    }

    @MainActor private static var memo: (change: ChangeSet, old: Composition?, new: Composition?, damage: CompositionDamage)?

    private static func compute(_ change: SessionChange, old: Composition?, new: Composition?) -> CompositionDamage {
        guard let old, let new, old.id == new.id else { return old == nil && new == nil ? .nothing : .everything }
        if change.changes.isEverything { return .everything }
        guard let part = change.changes.compositions[new.id] else {
            // The change set says this composition wasn't touched; media it shows may still have been.
            return new.layers.contains(where: { $0.source.assetID.map(change.changes.assetIDs.contains) ?? false }) ? .everything : .nothing
        }
        if part.isStructural || old.layers.count != new.layers.count { return .everything }
        if !change.changes.assetIDs.isEmpty,
           new.layers.contains(where: { $0.source.assetID.map(change.changes.assetIDs.contains) ?? false }) { return .everything }
        var settings = old
        settings.layers = new.layers
        if settings != new { return .everything }
        var byLayer: [UUID: Set<PropertyPath>] = [:]
        for address in part.properties { byLayer[address.layerID, default: []].insert(address.path) }
        var layers: [UUID: LayerEdit] = [:]
        for id in part.layerIDs {
            guard let index = new.layerIndex(id), old.layers.indices.contains(index), old.layers[index].id == id else { return .everything }
            let edit = LayerEdit.of(old: old.layers[index], new: new.layers[index], properties: byLayer[id] ?? [])
            if edit != .none { layers[id] = edit }
            // A nested composition's layer is listed when what it shows changed inside: its picture and
            // sound did, though the layer itself is the same.
            else if new.layers[index].source.compositionID != nil { layers[id] = .other }
        }
        return CompositionDamage(isEverything: false, layers: layers)
    }
}

extension Composition {
    /// `ids` and every layer they are parented to, up the chain.
    func withAncestors(_ ids: Set<UUID>) -> Set<UUID> {
        var result = ids
        var pending = Array(ids)
        while let id = pending.popLast() {
            guard let parent = layer(id)?.parentID, result.insert(parent).inserted else { continue }
            pending.append(parent)
        }
        return result
    }
}

extension Layer {
    /// True when any property of the layer has an expression (its value can depend on other layers).
    /// Remembered per layer value (an unchanged layer is compared by its shared storage).
    @MainActor var hasAnyExpression: Bool {
        if let known = ExpressionFlags.known[id], known.layer == self { return known.flag }
        let flag = animatedProperties().contains { $0.property.expression != nil }
        if ExpressionFlags.known.count > 4096 { ExpressionFlags.known.removeAll() }
        ExpressionFlags.known[id] = (self, flag)
        return flag
    }
}

@MainActor private enum ExpressionFlags {
    static var known: [UUID: (layer: Layer, flag: Bool)] = [:]
}
