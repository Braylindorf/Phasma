// OWNER: Shell workstream (W8). How a parameter row changes the document: a scrub is one interactive
// edit (previewed on every move, one undo step on release, Escape restores) that adds the drag's total to
// each selected layer's own value; a typed or picked value sets every selected layer to it. Each other
// layer's matching parameter is its effect at the same position (see `EffectControlsModel`). Headless.
import Foundation
import PhasmaCore

@MainActor
public final class ParameterEditor {
    public let session: EditorSession
    private var base: Composition?

    public init(session: EditorSession) { self.session = session }

    /// Every (layer, path) a row edits: the lead layer's own path and the matching path on each other
    /// layer of `layerIDs`.
    func targets(_ path: PropertyPath, layers layerIDs: Set<UUID>, leadID: UUID?) -> [(layerID: UUID, path: PropertyPath)] {
        guard let composition = session.composition else { return [] }
        guard path.first == "effects", let leadID, let lead = composition.layer(leadID) else {
            return layerIDs.compactMap { id in composition.layer(id).map { _ in (id, path) } }
        }
        var result: [(UUID, PropertyPath)] = [(leadID, path)]
        for id in layerIDs where id != leadID {
            guard let layer = composition.layer(id), let matching = EffectControlsModel.matchingPath(path, lead: lead, in: layer) else { continue }
            result.append((id, matching))
        }
        return result.filter { composition.layer($0.0)?.switches.isLocked == false }
    }

    // MARK: Scrubbing

    public func beginScrub() {
        base = session.beginInteractiveEdit()
    }

    /// Adds `delta` to component `index` (nil = every component, for one-number properties) of each
    /// target's value in the composition as it was when the scrub began.
    public func scrub(_ path: PropertyPath, layers layerIDs: Set<UUID>, leadID: UUID?, component index: Int?, by delta: Double) {
        guard let base else { return }
        let time = session.currentTime
        var changed = base
        if TextSettingID.isSetting(path) {
            // A stored choice (a sequence's Duration or Offset, in frames) on the lead layer.
            guard let leadID, var layer = base.layer(leadID), let current = TextSettings.value(of: path, in: layer, rate: base.frameRate)?.number else { return }
            if TextSettings.set(.number(current + delta), of: path, in: &layer, rate: base.frameRate) {
                changed.updateLayer(leadID) { $0 = layer }
            }
            session.previewInteractiveEdit(changed)
            return
        }
        for target in targets(path, layers: layerIDs, leadID: leadID) {
            guard let layer = base.layer(target.layerID), let property = layer.property(at: target.path),
                  let components = property.value(at: layer.layerTime(at: time)).components else { continue }
            let moved = components.enumerated().map { i, v in (index == nil || index == i) ? v + delta : v }
            guard let value = PropertyValue.fromComponents(moved, kind: property.kind) else { continue }
            changed.setValue(value.clamped(to: layer.spec(at: target.path)), of: target.path, layer: target.layerID, at: time)
        }
        session.previewInteractiveEdit(changed)
    }

    /// Sets each target to `value` while a drag is in progress (sliders, dials, gradient stops).
    public func preview(_ value: PropertyValue, path: PropertyPath, layers layerIDs: Set<UUID>, leadID: UUID?) {
        guard let base else { return }
        let time = session.currentTime
        var changed = base
        for target in targets(path, layers: layerIDs, leadID: leadID) {
            changed.setValue(value.clamped(to: base.layer(target.layerID)?.spec(at: target.path)), of: target.path, layer: target.layerID, at: time)
        }
        session.previewInteractiveEdit(changed)
    }

    public func endScrub(name: String) {
        base = nil
        session.commitInteractiveEdit(name)
    }

    public func cancelScrub() {
        base = nil
        session.cancelInteractiveEdit()
    }

    // MARK: Setting

    /// Sets every target to `value` at the playhead, one undo step.
    @discardableResult
    public func set(_ value: PropertyValue, path: PropertyPath, layers layerIDs: Set<UUID>, leadID: UUID?, name: String) -> Bool {
        if TextSettingID.isSetting(path) {
            guard let leadID else { return false }
            return session.setTextSetting(value, of: path, layers: [leadID])
        }
        let time = session.currentTime
        let targets = targets(path, layers: layerIDs, leadID: leadID)
        guard !targets.isEmpty else { return false }
        return session.editComposition(name) { comp in
            for target in targets {
                comp.setValue(value.clamped(to: comp.layer(target.layerID)?.spec(at: target.path)), of: target.path, layer: target.layerID, at: time)
            }
        }
    }

    /// Sets component `index` of each target (the others keep their own values): a typed x or y.
    @discardableResult
    public func setComponent(_ index: Int, to number: Double, path: PropertyPath, layers layerIDs: Set<UUID>, leadID: UUID?, name: String) -> Bool {
        let time = session.currentTime
        let targets = targets(path, layers: layerIDs, leadID: leadID)
        guard !targets.isEmpty else { return false }
        return session.editComposition(name) { comp in
            for target in targets {
                guard let layer = comp.layer(target.layerID), let property = layer.property(at: target.path),
                      var components = property.value(at: layer.layerTime(at: time)).components, components.indices.contains(index) else { continue }
                components[index] = number
                guard let value = PropertyValue.fromComponents(components, kind: property.kind) else { continue }
                comp.setValue(value.clamped(to: layer.spec(at: target.path)), of: target.path, layer: target.layerID, at: time)
            }
        }
    }

    /// The stopwatch for one row on every target.
    public func setAnimated(_ animated: Bool, path: PropertyPath, layers layerIDs: Set<UUID>, leadID: UUID?) {
        let time = session.currentTime
        let targets = targets(path, layers: layerIDs, leadID: leadID)
        session.editComposition(animated ? "Add Keyframe" : "Remove Keyframes") { comp in
            for target in targets { comp.setAnimated(animated, of: target.path, layer: target.layerID, at: time) }
        }
    }

    /// The keyframe navigator's diamond: adds or removes the key at the playhead on every target.
    public func toggleKey(path: PropertyPath, layers layerIDs: Set<UUID>, leadID: UUID?) {
        let targets = targets(path, layers: layerIDs, leadID: leadID)
        guard let composition = session.composition else { return }
        let time = session.playheadFrame
        let hasKey = targets.contains { t in
            guard let layer = composition.layer(t.layerID) else { return false }
            return layer.property(at: t.path)?.keyframe(at: layer.layerTime(at: time)) != nil
        }
        session.editComposition(hasKey ? "Delete Keyframe" : "Add Keyframe") { comp in
            for t in targets {
                guard let layer = comp.layer(t.layerID) else { continue }
                if hasKey, let key = layer.property(at: t.path)?.keyframe(at: layer.layerTime(at: time)) {
                    comp.removeKeyframes([KeyframeLocator(layerID: t.layerID, path: t.path, keyframeID: key.id)])
                } else if !hasKey {
                    comp.addKeyframe(at: time, to: t.path, layer: t.layerID)
                }
            }
        }
    }

    /// The navigator's arrows: the playhead to the lead layer's previous or next key of this property.
    public func goToKey(path: PropertyPath, leadID: UUID?, next: Bool) {
        guard let leadID else { return }
        let neighbours = session.keyframeNeighbours(of: path, layer: leadID)
        if let time = next ? neighbours.next : neighbours.previous { session.goTo(time) }
    }

    /// Parses typed text for `spec`: numbers with or without units ("50%", "12px", "90°"), simple
    /// arithmetic on the current value ("+10", "*2"), as After Effects accepts.
    public static func parse(_ text: String, current: Double?) -> Double? {
        var s = text.trimmingCharacters(in: .whitespaces).lowercased()
        for suffix in ["%", "px", "°", "deg", "db", "s", "f"] where s.hasSuffix(suffix) { s = String(s.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces) }
        s = s.replacingOccurrences(of: ",", with: ".")
        if let current, let first = s.first, "+*/".contains(first) || (first == "-" && s.count > 1 && s.dropFirst().first == " ") {
            let operand = Double(s.dropFirst().trimmingCharacters(in: .whitespaces))
            guard let operand else { return nil }
            switch first {
            case "+": return current + operand
            case "-": return current - operand
            case "*": return current * operand
            case "/": return operand == 0 ? nil : current / operand
            default: return nil
            }
        }
        guard let value = Double(s), value.isFinite else { return nil }
        return value
    }

    /// How a number reads in its unit ("50.0%", "90.0°", "12.0").
    public static func format(_ value: Double, unit: PropertyUnit) -> String {
        let number = String(format: abs(value) >= 1000 ? "%.0f" : "%.1f", value)
        switch unit {
        case .percent: return number + "%"
        case .degrees: return number + "°"
        case .decibels: return number + " dB"
        case .seconds: return number + " s"
        case .frames: return String(format: "%.0f f", value.rounded())
        default: return number
        }
    }

    /// Units per point of drag for `spec`: a 200-point drag covers a bounded slider's range; otherwise
    /// one unit per point (a tenth for small ranges).
    public static func step(for spec: PropertySpec) -> Double {
        if let range = spec.sliderRange, range.upperBound > range.lowerBound {
            let span = range.upperBound - range.lowerBound
            return span <= 2 ? span / 200 : max(span / 400, 0.1)
        }
        return 1
    }
}
