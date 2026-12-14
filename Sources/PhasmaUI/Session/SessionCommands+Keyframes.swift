// OWNER: Shell workstream (W8). Properties and keyframes: setting values (typed, scrubbed, relative across
// a multi-selection), the stopwatch, adding and removing keys, J and K, eases and interpolation, keyframe
// velocity, expressions, reset, and the reveal shortcuts the timeline follows.
import Foundation
import PhasmaCore
import PhasmaEngine

extension EditorSession {
    // MARK: Values

    /// Sets `path` to `value` at the playhead on each of `layerIDs` that has it (one undo step).
    @discardableResult
    public func setValue(_ value: PropertyValue, of path: PropertyPath, layers layerIDs: Set<UUID>, actionName: String? = nil) -> Bool {
        let time = currentTime
        let ids = layerIDs.intersection(Set(selectedLayersOrAll(layerIDs).filter { !$0.switches.isLocked }.map(\.id)))
        guard !ids.isEmpty else { return false }
        let name = actionName ?? "Change \(composition?.layer(ids.first!)?.spec(at: path)?.name ?? "Value")"
        return editComposition(name) { comp in
            for id in ids { comp.setValue(value.clamped(to: comp.layer(id)?.spec(at: path)), of: path, layer: id, at: time) }
        }
    }

    private func selectedLayersOrAll(_ ids: Set<UUID>) -> [Layer] {
        composition?.layers.filter { ids.contains($0.id) } ?? []
    }

    /// Adds `delta` (one number per dimension) to `path` on every layer in `layerIDs`, each from its
    /// own value in `base` (a composition from `beginInteractiveEdit`, or the current one): the relative
    /// edit a scrub across a multi-selection makes. Returns the changed composition without committing.
    public func offsetting(_ base: Composition, path: PropertyPath, layers layerIDs: Set<UUID>, by delta: [Double]) -> Composition {
        var changed = base
        let time = currentTime
        for id in layerIDs {
            guard let layer = base.layer(id), !layer.switches.isLocked, let property = layer.property(at: path),
                  let components = property.value(at: layer.layerTime(at: time)).components else { continue }
            let moved = components.enumerated().map { i, v in v + (i < delta.count ? delta[i] : 0) }
            guard let value = PropertyValue.fromComponents(moved, kind: property.kind) else { continue }
            changed.setValue(value.clamped(to: layer.spec(at: path)), of: path, layer: id, at: time)
        }
        return changed
    }

    /// The value of `path` on each layer, or nil where values differ (a mixed multi-selection shows "—").
    public func sharedValue(of path: PropertyPath, layers layerIDs: Set<UUID>) -> PropertyValue?? {
        let values = layerIDs.compactMap { value(of: path, layer: $0) }
        guard let first = values.first else { return .none }
        return values.allSatisfy { $0 == first } ? .some(first) : .some(nil)
    }

    // MARK: Stopwatch and keyframes

    /// The stopwatch on `path` of `layerIDs`: on adds a first key at the playhead, off removes every key.
    public func setAnimated(_ animated: Bool, path: PropertyPath, layers layerIDs: Set<UUID>) {
        let time = currentTime
        editComposition(animated ? "Add Keyframe" : "Remove Keyframes") { comp in
            for id in layerIDs where comp.layer(id)?.switches.isLocked == false { comp.setAnimated(animated, of: path, layer: id, at: time) }
        }
    }

    /// Toggles the stopwatch on every selected property.
    public func toggleStopwatch() {
        let addresses = selectedPropertyAddresses.filter { composition?.layer($0.layerID)?.spec(at: $0.path)?.isAnimatable == true }
        guard let composition, !addresses.isEmpty else { return }
        let turnOn = addresses.contains { composition.property($0.path, of: $0.layerID)?.isAnimated == false }
        let time = currentTime
        editComposition(turnOn ? "Add Keyframe" : "Remove Keyframes") { comp in
            for address in addresses { comp.setAnimated(turnOn, of: address.path, layer: address.layerID, at: time) }
        }
    }

    /// Animation ▸ Add Keyframe: a key holding the current value on every selected property, at the playhead.
    public func addKeyframesToSelectedProperties() {
        let addresses = selectedPropertyAddresses.filter { composition?.layer($0.layerID)?.spec(at: $0.path)?.isAnimatable == true }
        guard !addresses.isEmpty else { return }
        let time = playheadFrame
        var added: [KeyframeRef] = []
        editComposition("Add Keyframe") { comp in
            for address in addresses {
                if let key = comp.addKeyframe(at: time, to: address.path, layer: address.layerID) {
                    added.append(KeyframeRef(address: address, keyframeID: key))
                }
            }
        }
        if !added.isEmpty {
            var next = selection
            next.keyframes = Set(added)
            selection = next
        }
    }

    /// Adds or removes the key at the playhead of one property (the effect controls' and the timeline's
    /// keyframe navigator diamond).
    public func toggleKeyframe(at path: PropertyPath, layers layerIDs: Set<UUID>) {
        let time = playheadFrame
        guard let composition else { return }
        let hasKey = layerIDs.contains { id in
            guard let layer = composition.layer(id) else { return false }
            return layer.property(at: path)?.keyframe(at: layer.layerTime(at: time)) != nil
        }
        editComposition(hasKey ? "Delete Keyframe" : "Add Keyframe") { comp in
            for id in layerIDs {
                guard let layer = comp.layer(id), !layer.switches.isLocked else { continue }
                if hasKey {
                    if let key = layer.property(at: path)?.keyframe(at: layer.layerTime(at: time)) {
                        comp.removeKeyframes([KeyframeLocator(layerID: id, path: path, keyframeID: key.id)])
                    }
                } else {
                    comp.addKeyframe(at: time, to: path, layer: id)
                }
            }
        }
    }

    public func removeSelectedKeyframes() {
        let keys = selectedKeyframeLocators
        guard !keys.isEmpty else { return }
        if editComposition(keys.count == 1 ? "Delete Keyframe" : "Delete Keyframes", { $0.removeKeyframes(keys) }) {
            var next = selection
            next.keyframes = []
            selection = next
        }
    }

    /// K / J: the playhead to the next or previous keyframe or marker of the selected layers (every layer
    /// with none selected), and the composition's markers.
    public func goToKeyframe(next: Bool) {
        guard let composition else { return }
        let now = playheadFrame
        let times = navigationTimes(in: composition)
        let target = next ? times.filter({ composition.frameRate.floor($0) > now }).min() : times.filter({ composition.frameRate.floor($0) < now }).max()
        if let target { preview.seek(to: composition.frameRate.floor(min(max(target, .zero), composition.duration - composition.frameRate.frameDuration))) }
    }

    public func keyframeNavigationProblem(next: Bool) -> String? {
        guard let composition else { return CommandReason.noComposition }
        let now = playheadFrame
        let times = navigationTimes(in: composition)
        return (next ? times.contains { composition.frameRate.floor($0) > now } : times.contains { composition.frameRate.floor($0) < now }) ? nil
            : (next ? "There's no keyframe after the playhead." : "There's no keyframe before the playhead.")
    }

    /// What J and K visit: what the timeline shows (`SessionExtras.visibleItemTimes`), or without one
    /// every key of the selected layers (all layers with none selected) and the composition markers.
    private func navigationTimes(in composition: Composition) -> [MediaTime] {
        if let times = extras.visibleItemTimes?() { return times }
        let ids = selectedLayers.isEmpty ? composition.layers.map(\.id) : selectedLayers.map(\.id)
        var times = Set(composition.markers.map(\.time))
        for id in ids { times.formUnion(composition.keyframeTimes(of: id, visibleOnly: nil)) }
        return Array(times)
    }

    /// The previous and next key times of one property around the playhead, and whether a key sits
    /// on it (the keyframe navigator's arrows and diamond).
    public func keyframeNeighbours(of path: PropertyPath, layer layerID: UUID) -> (previous: MediaTime?, atPlayhead: Bool, next: MediaTime?) {
        guard let layer = composition?.layer(layerID), let property = layer.property(at: path), property.isAnimated else { return (nil, false, nil) }
        let a = layer.layerTime(at: playheadFrame)
        let previous = property.keyframes.last { $0.time < a }.map { $0.time + layer.startTime }
        let next = property.keyframes.first { $0.time > a }.map { $0.time + layer.startTime }
        return (previous, property.keyframe(at: a) != nil, next)
    }

    // MARK: Interpolation

    /// F9, ⇧F9, ⇧⌘F9 and the interpolation kinds, on the selected keyframes.
    func applyEase(_ kind: EaseKind) {
        let keys = selectedKeyframeLocators
        guard !keys.isEmpty else { return }
        let name = switch kind {
        case .easyEase: "Easy Ease"
        case .easyEaseIn: "Easy Ease In"
        case .easyEaseOut: "Easy Ease Out"
        case .linear: "Linear Interpolation"
        case .hold: "Hold Keyframe"
        case .autoBezier: "Auto Bezier"
        }
        editComposition(name) { $0.applyEase(kind, to: keys) }
    }

    /// ⌥⌘H: hold when any selected key isn't held, otherwise back to linear.
    public func toggleHoldKeyframes() {
        let keys = selectedKeyframeLocators
        guard let composition, !keys.isEmpty else { return }
        let allHeld = keys.allSatisfy { key in composition.property(key.path, of: key.layerID)?.keyframe(id: key.keyframeID)?.interpolationOut == .hold }
        editComposition("Toggle Hold Keyframe") { $0.setInterpolation(keys, in: nil, out: allHeld ? .linear : .hold) }
    }

    /// The Keyframe Interpolation dialog.
    public func setKeyframeInterpolation(in interpolationIn: KeyInterpolation?, out interpolationOut: KeyInterpolation?, roving: Bool? = nil) {
        let keys = selectedKeyframeLocators
        guard !keys.isEmpty else { return }
        editComposition("Keyframe Interpolation") { comp in
            comp.setInterpolation(keys, in: interpolationIn, out: interpolationOut)
            if let roving {
                for key in keys {
                    comp.updateLayer(key.layerID) { layer in
                        layer.updateProperty(at: key.path) { property in
                            if let i = property.keyframes.firstIndex(where: { $0.id == key.keyframeID }) { property.keyframes[i].isRoving = roving }
                        }
                    }
                }
            }
        }
    }

    /// The Keyframe Velocity dialog: speed (units per second) and influence (0…1) on each side.
    public func setKeyframeVelocity(incoming: TemporalEase?, outgoing: TemporalEase?) {
        let keys = selectedKeyframeLocators
        guard !keys.isEmpty else { return }
        editComposition("Keyframe Velocity") { $0.setEase(keys, easeIn: incoming.map { [$0] }, easeOut: outgoing.map { [$0] }) }
    }

    /// The first selected keyframe, for the velocity and interpolation dialogs to start from.
    public var firstSelectedKeyframe: (key: Keyframe, spec: PropertySpec?)? {
        guard let composition, let locator = selectedKeyframeLocators.first,
              let layer = composition.layer(locator.layerID), let key = layer.property(at: locator.path)?.keyframe(id: locator.keyframeID) else { return nil }
        return (key, layer.spec(at: locator.path))
    }

    /// Animation ▸ Keyframe Assistant ▸ Time-Reverse Keyframes: the selected keys of each property mirror
    /// in time within their own span.
    public func timeReverseSelectedKeyframes() {
        let keys = selectedKeyframeLocators
        guard keys.count > 1 else { return }
        editComposition("Time-Reverse Keyframes") { $0.timeReverseKeyframes(keys) }
    }

    public var keyframeProblem: String? {
        guard composition != nil else { return CommandReason.noComposition }
        return selectedKeyframeLocators.isEmpty ? CommandReason.noKeyframe : nil
    }

    public var propertyProblem: String? {
        guard composition != nil else { return CommandReason.noComposition }
        return selectedPropertyAddresses.isEmpty ? CommandReason.noProperty : nil
    }

    // MARK: Expressions

    /// Sets (or with nil removes) the expression on every selected property (or `addresses`).
    public func setExpression(_ text: String?, on addresses: [PropertyAddress]? = nil) {
        let targets = addresses ?? selectedPropertyAddresses
        guard !targets.isEmpty else { return }
        let source = text.map { ExpressionSource($0) }
        let existing = targets.contains { composition?.property($0.path, of: $0.layerID)?.expression != nil }
        editComposition(text == nil ? "Remove Expression" : (existing ? "Edit Expression" : "Add Expression")) { comp in
            for address in targets { comp.setExpression(source, on: address.path, layer: address.layerID) }
        }
    }

    /// Turns the selected properties' expressions on or off (they are kept).
    public func toggleExpressionEnabled() {
        let targets = selectedPropertyAddresses.filter { composition?.property($0.path, of: $0.layerID)?.expression != nil }
        guard let composition, !targets.isEmpty else { return }
        let enable = targets.contains { composition.property($0.path, of: $0.layerID)?.expression?.isEnabled == false }
        editComposition(enable ? "Enable Expression" : "Disable Expression") { comp in
            for address in targets {
                comp.updateLayer(address.layerID) { $0.updateProperty(at: address.path) { $0.expression?.isEnabled = enable } }
            }
        }
    }

    /// Animation ▸ Keyframe Assistant ▸ Convert Expression to Keyframes: a key on every frame of the
    /// work area holding what the expression gives, and the expression turned off (kept).
    public func convertExpressionsToKeyframes() {
        guard let composition, let compositionID = activeCompositionID else { return }
        let targets = selectedPropertyAddresses.filter { composition.property($0.path, of: $0.layerID)?.hasExpression == true }
        guard !targets.isEmpty else { return }
        let evaluator = preview.evaluator
        let rate = composition.frameRate
        let first = rate.frameIndex(at: composition.workArea.start), last = rate.frameIndex(at: composition.workArea.end)
        editComposition("Convert Expression to Keyframes") { comp in
            for address in targets {
                guard let layer = comp.layer(address.layerID), var property = layer.property(at: address.path) else { continue }
                var keys: [Keyframe] = []
                for index in first..<max(last, first + 1) {
                    let t = rate.time(ofFrame: index)
                    guard let value = evaluator.value(of: PropertyAddress(compositionID: compositionID, layerID: address.layerID, path: address.path), at: t),
                          value.kind == property.kind else { continue }
                    keys.append(Keyframe(time: layer.layerTime(at: t), value: value))
                }
                property.keyframes = keys
                property.expression?.isEnabled = false
                comp.updateLayer(address.layerID) { $0.setProperty(property, at: address.path) }
            }
        }
    }

    public var expressionProblem: String? {
        if let problem = propertyProblem { return problem }
        return selectedPropertyAddresses.contains { composition?.property($0.path, of: $0.layerID)?.expression != nil } ? nil
            : "The selected properties have no expression."
    }

    // MARK: Reset

    /// Puts `path` back to its spec's default on `layerIDs`: keys and expression go.
    public func resetProperty(_ path: PropertyPath, layers layerIDs: Set<UUID>) {
        guard let composition, let spec = layerIDs.lazy.compactMap({ composition.layer($0)?.spec(at: path) }).first else { return }
        editComposition("Reset \(spec.name)") { comp in
            for id in layerIDs {
                comp.updateLayer(id) { layer in
                    guard !layer.switches.isLocked, let current = layer.property(at: path) else { return }
                    var fresh = (layer.spec(at: path) ?? spec).makeProperty()
                    fresh.isSpatial = current.isSpatial
                    if path.first == "transform", let transformDefault = self.defaultTransformValue(path, for: layer, in: composition) {
                        fresh.base = transformDefault
                    }
                    layer.setProperty(fresh, at: path)
                }
            }
        }
    }

    private func defaultTransformValue(_ path: PropertyPath, for layer: Layer, in composition: Composition) -> PropertyValue? {
        let fresh = freshTransform(for: layer, in: composition)
        let value: PropertyValue? = switch path.last {
        case "anchorPoint": fresh.anchorPoint.base
        case "position": fresh.position.base
        // Position's dimensions while separated reset to the fresh Position's.
        case "xPosition": fresh.position.base.components.map { .number($0[0]) }
        case "yPosition": fresh.position.base.components.map { .number($0[1]) }
        case "zPosition": .number(0)
        default: nil
        }
        guard let value, layer.switches.is3D, let v = value.vec3 else { return value }
        return .vec3(v)
    }

    // MARK: Reveal

    /// P S R T A U UU E M: asks the timeline to show these properties of the selected layers (all layers
    /// with none selected). `adding` keeps what's already shown (⇧).
    public func reveal(_ kind: PropertyRevealRequest.Kind, adding: Bool = false, paths explicit: Set<PropertyPath> = []) {
        guard let composition else { return }
        let layers = selectedLayers.isEmpty ? composition.layers : selectedLayers
        var paths = explicit
        for layer in layers {
            switch kind {
            case .position: paths.formUnion(layer.positionPaths)
            case .scale: paths.insert(.scale)
            case .rotation: paths.formUnion(layer.switches.is3D ? [.rotation, .orientation, .xRotation, .yRotation] : [.rotation])
            case .opacity: paths.insert(.opacity)
            case .anchorPoint: paths.insert(.anchorPoint)
            case .animated: paths.formUnion(layer.animatedProperties().map(\.path))
            case .modified:
                for node in layer.propertyTree().flatMap(\.properties) {
                    guard let property = layer.property(at: node.path), let spec = node.spec else { continue }
                    let reference: PropertyValue = node.path.first == "transform"
                        ? (defaultTransformValue(node.path, for: layer, in: composition) ?? spec.defaultValue) : spec.defaultValue
                    if property.isAnimated || property.expression != nil || property.base.vec3 != reference.vec3 || (property.base.vec3 == nil && property.base != reference) {
                        paths.insert(node.path)
                    }
                }
            case .effects: paths.formUnion(layer.effects.map { PropertyPath(["effects", $0.id.uuidString]) })
            case .masks: paths.formUnion(layer.masks.flatMap { mask in Mask.specs.map { PropertyPath(["masks", mask.id.uuidString, $0.id]) } })
            case .maskPaths: paths.formUnion(layer.masks.map { PropertyPath(["masks", $0.id.uuidString, "path"]) })
            case .maskFeather: paths.formUnion(layer.masks.map { PropertyPath(["masks", $0.id.uuidString, "feather"]) })
            case .audioLevels: if layer.hasAudioProperties { paths.insert(.audioLevels) }
            case .paths: break
            }
        }
        extras.revealSerial += 1
        extras.revealRequest = PropertyRevealRequest(kind: kind, layerIDs: Set(layers.map(\.id)), paths: paths, adding: adding, serial: extras.revealSerial)
    }

    /// Reveals one property of one layer in the timeline and selects it (Effect Controls ▸ Reveal in Timeline).
    public func revealInTimeline(_ path: PropertyPath, layer layerID: UUID) {
        guard let compositionID = activeCompositionID else { return }
        var next = Selection()
        next.layerIDs = [layerID]
        next.properties = [PropertyAddress(compositionID: compositionID, layerID: layerID, path: path)]
        selection = next
        reveal(.paths, paths: [path])
    }
}

extension PropertyValue {
    /// The value held inside `spec`'s legal range (numbers, each component of a vector).
    func clamped(to spec: PropertySpec?) -> PropertyValue {
        guard let range = spec?.range else { return self }
        func c(_ v: Double) -> Double { min(max(v, range.lowerBound), range.upperBound) }
        switch self {
        case .number(let v): return .number(c(v))
        case .vec2(let v): return .vec2(Vec2(c(v.x), c(v.y)))
        case .vec3(let v): return .vec3(Vec3(c(v.x), c(v.y), c(v.z)))
        default: return self
        }
    }
}
