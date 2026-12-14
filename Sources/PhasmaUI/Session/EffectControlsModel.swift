// OWNER: Shell workstream (W8). The Effect Controls panel's rows, derived entirely from `PropertySpec`s:
// which control each parameter gets, the group headings, and which rows are shared by every selected
// layer (a multi-selection edits them all). Pure and headless, so tests check it for every `ValueKind`.
import Foundation
import PhasmaCore

/// The control a parameter row shows.
public enum ParameterControl: Hashable, Sendable {
    /// A number with a slider over `range` and a scrub field.
    case slider(ClosedRange<Double>)
    /// A number with only a scrub field (no bounded slider range).
    case number
    /// Degrees: a dial and a scrub field.
    case angle
    /// A position (2 or 3 numbers in pixels) with "pick in viewer".
    case point(dimensions: Int)
    /// Several numbers without a place in the picture (scale, feather).
    case vector(dimensions: Int)
    case color
    case checkbox
    case popup([String])
    /// Another layer of the composition.
    case layerPicker
    case curve
    case gradient
    case text
    /// Edited in the viewer (mask and shape paths).
    case pathInViewer
    /// Edited in the viewer and the Character panel (source text).
    case sourceText

    /// Picks the control for `spec`.
    public init(_ spec: PropertySpec) {
        switch spec.kind {
        case .number:
            if spec.unit == .degrees { self = .angle }
            else if let range = spec.sliderRange, range.upperBound > range.lowerBound, range.upperBound.isFinite, range.lowerBound.isFinite { self = .slider(range) }
            else { self = .number }
        case .vec2, .vec3:
            let dimensions = spec.kind == .vec2 ? 2 : 3
            let id = spec.id.lowercased()
            let namesAPlace = id.contains("point") || id.contains("center") || id.contains("position")
            self = spec.isSpatial || (spec.unit == .pixels && namesAPlace) ? .point(dimensions: dimensions) : .vector(dimensions: dimensions)
        case .color: self = .color
        case .bool: self = .checkbox
        case .choice: self = .popup(spec.choices)
        case .layer: self = .layerPicker
        case .curve: self = .curve
        case .gradient: self = .gradient
        case .string: self = .text
        case .path: self = .pathInViewer
        case .text: self = .sourceText
        }
    }

    /// True for controls that drag a number (scrub fields, sliders, dials).
    public var scrubs: Bool {
        switch self {
        case .slider, .number, .angle, .point, .vector: true
        default: false
        }
    }
}

/// One parameter row.
public struct ParameterRow: Hashable, Sendable, Identifiable {
    public var path: PropertyPath
    public var spec: PropertySpec
    public var control: ParameterControl
    /// The heading this row sits under ("Shadow"), nil for rows at the top of their effect.
    public var group: String?
    public var id: PropertyPath { path }
}

/// What a section of the panel is.
public enum EffectSectionKind: Hashable, Sendable {
    /// An effect of kind `.text` (a text animation): it acts on the characters, before any picture effect.
    case textEffect
    /// One of a text layer's stored animators (`TextLayerData.animators`): a Phase A recipe or a
    /// hand-made animator. `effectID` is the animator's id.
    case animator
    /// The text layer's outline (`TextLayerData.outline`). `effectID` is the layer's id.
    case outline
    /// Any other effect (picture, sound, expression control).
    case effect

    /// Text effects, animators and the outline act on the text itself: they come first.
    public var actsOnText: Bool { self != .effect }
}

/// One section of the panel: an effect, a stored text animator or the outline.
public struct EffectSection: Hashable, Sendable, Identifiable {
    /// The effect's id (the animator's for `.animator`, the layer's for `.outline`).
    public var effectID: UUID
    public var typeID: String
    public var name: String
    public var isEnabled: Bool
    /// False when this version doesn't know the effect: its stored values are kept, not shown.
    public var isKnown: Bool
    public var rows: [ParameterRow]
    /// The selected layers that have this effect at the same position (edits apply to all of them).
    public var layerIDs: Set<UUID>
    public var kind: EffectSectionKind = .effect
    /// The effect's looks (`EffectLooks`): a Look row shows at the top of the section when any.
    var looks: [EffectLook] = []
    public var id: UUID { effectID }

    /// Rows grouped under their headings, in order: (nil, top rows), ("Shadow", rows), … A heading
    /// shows once: rows of a group that comes back later join it where it first appears.
    public var groupedRows: [(group: String?, rows: [ParameterRow])] {
        var result: [(String?, [ParameterRow])] = []
        for row in rows {
            if let last = result.last, last.0 == row.group {
                result[result.count - 1].1.append(row)
            } else if let group = row.group, let index = result.firstIndex(where: { $0.0 == group }) {
                result[index].1.append(row)
            } else {
                result.append((row.group, [row]))
            }
        }
        return result
    }
}

public enum EffectControlsModel {
    /// The sections for `lead` (the panel's layer). On a text layer: its text effects, its stored
    /// animators, its outline, then the other effects (text animations act on the characters before
    /// any picture effect, so they are listed first whatever their place in the effect list). An
    /// effect also matches in each other selected layer that has an effect of the same type at the
    /// same position, so a change applies to all of them. Animators and the outline are the lead's.
    public static func sections(lead: Layer, others: [Layer] = []) -> [EffectSection] {
        let effects: [EffectSection] = lead.effects.enumerated().map { index, effect in
            let descriptor = EffectCatalog.descriptor(for: effect.typeID)
            let base = PropertyPath(["effects", effect.id.uuidString])
            let rows = (descriptor?.parameters ?? []).map { spec in
                ParameterRow(path: base.appending(spec.id), spec: spec, control: ParameterControl(spec), group: spec.group)
            }
            var ids: Set<UUID> = [lead.id]
            for other in others where other.id != lead.id && other.effects.indices.contains(index) && other.effects[index].typeID == effect.typeID {
                ids.insert(other.id)
            }
            return EffectSection(effectID: effect.id, typeID: effect.typeID, name: effect.name.isEmpty ? (descriptor?.name ?? effect.typeID) : effect.name,
                                 isEnabled: effect.isEnabled, isKnown: descriptor != nil, rows: rows, layerIDs: ids,
                                 kind: isTextEffect(effect) ? .textEffect : .effect, looks: EffectLooks.looks(for: effect.typeID))
        }
        guard case .text(let data) = lead.source else { return effects }
        var text = effects.filter { $0.kind == .textEffect }
        text += data.animators.map { animatorSection($0, in: data, layer: lead.id) }
        if data.outline != nil {
            let base = PropertyPath(["text", "outline"])
            text.append(EffectSection(effectID: lead.id, typeID: "text.outline", name: "Outline", isEnabled: true, isKnown: true,
                                      rows: TextOutlineAppearance.specs.map { ParameterRow(path: base.appending($0.id), spec: $0, control: ParameterControl($0), group: nil) },
                                      layerIDs: [lead.id], kind: .outline))
        }
        return text + effects.filter { $0.kind == .effect }
    }

    /// A stored animator: its stored choices (Grouping, Clip to Line) and its properties, then each
    /// selector under its own heading with its stored choices and properties. A selector this version
    /// can't draw shows nothing to edit.
    static func animatorSection(_ animator: TextAnimator, in data: TextLayerData, layer layerID: UUID) -> EffectSection {
        let base = PropertyPath(["text", "animators", animator.id.uuidString])
        func row(_ spec: PropertySpec, _ path: PropertyPath, group: String?) -> ParameterRow {
            var spec = spec
            // Stored choices are plain values: no stopwatch.
            if TextSettingID.isSetting(path) { spec.isAnimatable = false }
            return ParameterRow(path: path, spec: spec, control: ParameterControl(spec), group: group)
        }
        var rows = TextSettings.animatorSpecs.filter { $0.id != TextSettingID.clip || data.pathOptions == nil }
            .map { row($0, base.appending($0.id), group: nil) }
        rows += TextAnimator.specs.filter { animator.properties[$0.id] != nil }.map { row($0, base.appending($0.id), group: nil) }
        for selector in animator.selectors where selector.isSupported {
            let selectorBase = base.appending("selectors").appending(selector.id.uuidString)
            let heading = selector.name.isEmpty ? "Selector" : selector.name
            rows += TextSettings.specs(for: selector).map { row($0, selectorBase.appending($0.id), group: heading) }
            rows += selector.specs.map { row($0, selectorBase.appending($0.id), group: heading) }
        }
        return EffectSection(effectID: animator.id, typeID: "text.animator", name: animator.name.isEmpty ? "Animator" : animator.name,
                             isEnabled: animator.isEnabled, isKnown: true, rows: rows, layerIDs: [layerID], kind: .animator)
    }

    /// True for an effect of kind `.text` (by its descriptor; an unknown id is not).
    static func isTextEffect(_ effect: EffectInstance) -> Bool { EffectCatalog.descriptor(for: effect.typeID)?.kind == .text }

    /// Where `moving` goes in `effects` (the layer's whole list) when dropped on `target`'s header:
    /// the target's place when both are of the same kind; otherwise the edge of the moving effect's
    /// own kind nearest the target (a picture effect to the top of the picture effects, a text effect
    /// to the end of the text effects). Nil when nothing moves.
    static func reorderIndex(moving: UUID, onto target: UUID, in effects: [EffectInstance]) -> Int? {
        guard moving != target, let from = effects.firstIndex(where: { $0.id == moving }),
              let to = effects.firstIndex(where: { $0.id == target }) else { return nil }
        let isText = isTextEffect(effects[from])
        if isTextEffect(effects[to]) == isText { return to }
        var rest = effects
        rest.remove(at: from)
        let same = rest.indices.filter { isTextEffect(rest[$0]) == isText }
        if isText {
            // After the last text effect (or at the top when it is the only one).
            return (same.last.map { $0 + 1 }) ?? 0
        }
        // Before the first picture effect (or at the end when it is the only one).
        return same.first ?? rest.count
    }

    /// The path of the same parameter on `layer` (its effect at the same position), for multi-layer edits.
    public static func matchingPath(_ path: PropertyPath, lead: Layer, in layer: Layer) -> PropertyPath? {
        guard path.components.count == 3, path.first == "effects",
              let index = lead.effects.firstIndex(where: { $0.id.uuidString == path.components[1] }),
              layer.effects.indices.contains(index), layer.effects[index].typeID == lead.effects[index].typeID else { return nil }
        return PropertyPath(["effects", layer.effects[index].id.uuidString, path.components[2]])
    }
}
