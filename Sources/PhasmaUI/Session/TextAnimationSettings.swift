// OWNER: Interface workstream (O2, Round 5). The stored choices of a text selector and animator as
// rows: a selector's Based On and Mode (a range's Shape and Randomize Order; a sequence's Anchor,
// Duration, Offset, Order, Response and Direction) and an animator's Grouping and Clip to Line. They
// are plain stored values, not animated properties (no stopwatch, no keys): each change is one
// undoable edit. The timeline shows them as rows under the selector or animator, reached by paths
// whose last component starts with "@" (no Core property id does), and edits them through `set`.
import Foundation
import PhasmaCore

/// The last path component of each stored-choice row.
enum TextSettingID {
    static let mode = "@mode", basedOn = "@basedOn", shape = "@shape", randomize = "@randomizeOrder"
    static let anchor = "@anchor", duration = "@duration", offset = "@offset"
    static let order = "@order", response = "@response", direction = "@direction"
    static let grouping = "@grouping", clip = "@clip"

    static func isSetting(_ path: PropertyPath) -> Bool { path.last?.hasPrefix("@") == true && path.first == "text" }
}

enum TextSettings {
    // MARK: Choices, in menu order (ids from Core, names as the interface says them)

    static let modes: [(id: String, name: String)] = [
        (TextSelectorMode.add, "Add"), (TextSelectorMode.subtract, "Subtract"), (TextSelectorMode.intersect, "Intersect"),
        (TextSelectorMode.min, "Min"), (TextSelectorMode.max, "Max"), (TextSelectorMode.difference, "Difference"),
    ]
    static let units: [(unit: TextSelectorUnit, name: String)] = [
        (.characters, "Characters"), (.charactersExcludingSpaces, "Characters Excluding Spaces"), (.words, "Words"), (.lines, "Lines"),
    ]
    static let shapes: [(shape: TextSelectorShape, name: String)] = [
        (.square, "Square"), (.rampUp, "Ramp Up"), (.rampDown, "Ramp Down"), (.triangle, "Triangle"), (.round, "Round"), (.smooth, "Smooth"),
    ]
    static let orders: [(id: String, name: String)] = [
        (TextSequenceOrder.forward, "Forward"), (TextSequenceOrder.reverse, "Reverse"), (TextSequenceOrder.seeded, "Random"),
    ]
    static let responses: [(id: String, name: String)] = [
        (TextSequenceResponse.linear, "Linear"), (TextSequenceResponse.ease, "Ease"), (TextSequenceResponse.spring, "Spring"),
        (TextSequenceResponse.outCubic, "Ease Out (Cubic)"), (TextSequenceResponse.outQuart, "Ease Out (Quart)"),
        (TextSequenceResponse.outExpo, "Ease Out (Expo)"), (TextSequenceResponse.outBack, "Ease Out with Overshoot"),
        (TextSequenceResponse.inCubic, "Ease In (Cubic)"), (TextSequenceResponse.inQuart, "Ease In (Quart)"),
        (TextSequenceResponse.inExpo, "Ease In (Expo)"), (TextSequenceResponse.inOutCubic, "Ease In and Out (Cubic)"),
        (TextSequenceResponse.inOutQuart, "Ease In and Out (Quart)"), (TextSequenceResponse.inOutExpo, "Ease In and Out (Expo)"),
        (TextSequenceResponse.customBezier, "Custom Curve"),
    ]
    static let directions: [(id: String, name: String)] = [
        (TextSequencePolarity.reveal, "Arrive"), (TextSequencePolarity.apply, "Leave"),
    ]
    static let anchors: [(id: String, name: String)] = [
        (TextSequenceAnchor.layerIn, "Layer In"), (TextSequenceAnchor.layerOut, "Layer Out"), (TextSequenceAnchor.layerTime, "Layer Time"),
        (TextSequenceAnchor.repeat, "Repeat"), (TextSequenceAnchor.manual, "Keyframed Progress"),
    ]
    static let groupings: [(id: String, name: String)] = [
        (TextAnimatorGrouping.character, "Character"), (TextAnimatorGrouping.word, "Word"), (TextAnimatorGrouping.line, "Line"),
    ]

    // MARK: Specs (non-animatable: no stopwatch)

    static func choiceSpec(_ id: String, _ name: String, _ names: [String]) -> PropertySpec {
        PropertySpec.choice(id, name, names)
    }

    static func toggleSpec(_ id: String, _ name: String) -> PropertySpec { PropertySpec.toggle(id, name, default: false) }

    /// A time in frames of the composition, shown as timecode and scrubbed a frame at a time.
    static func framesSpec(_ id: String, _ name: String, minimum: Double?) -> PropertySpec {
        var spec = PropertySpec.number(id, name, default: 0, min: minimum, unit: .frames)
        spec.isAnimatable = false
        return spec
    }

    static let modeSpec = choiceSpec(TextSettingID.mode, "Mode", modes.map(\.name))
    static let basedOnSpec = choiceSpec(TextSettingID.basedOn, "Based On", units.map(\.name))
    static let shapeSpec = choiceSpec(TextSettingID.shape, "Shape", shapes.map(\.name))
    static let randomizeSpec = toggleSpec(TextSettingID.randomize, "Randomize Order")
    static let anchorSpec = choiceSpec(TextSettingID.anchor, "Anchor", anchors.map(\.name))
    static let durationSpec = framesSpec(TextSettingID.duration, "Duration", minimum: 1)
    static let offsetSpec = framesSpec(TextSettingID.offset, "Offset", minimum: nil)
    static let orderSpec = choiceSpec(TextSettingID.order, "Order", orders.map(\.name))
    static let responseSpec = choiceSpec(TextSettingID.response, "Response", responses.map(\.name))
    static let directionSpec = choiceSpec(TextSettingID.direction, "Direction", directions.map(\.name))
    static let groupingSpec = choiceSpec(TextSettingID.grouping, "Grouping", groupings.map(\.name))
    static let clipSpec = toggleSpec(TextSettingID.clip, "Clip to Line")

    /// The stored-choice rows a selector shows, in order. None for a selector this version can't draw.
    static func specs(for selector: TextRangeSelector) -> [PropertySpec] {
        guard selector.isSupported else { return [] }
        switch selector.kindID {
        case TextSelectorKind.sequence:
            return [basedOnSpec, modeSpec, anchorSpec, durationSpec, offsetSpec, orderSpec, responseSpec, directionSpec]
        case TextSelectorKind.range:
            return [basedOnSpec, modeSpec, shapeSpec, randomizeSpec]
        default:
            return [basedOnSpec, modeSpec]
        }
    }

    static let animatorSpecs: [PropertySpec] = [groupingSpec, clipSpec]

    // MARK: The tree

    /// Core's tree with the stored-choice rows added under every selector and animator, and selectors
    /// this version can't draw marked disabled (shown dimmed, with nothing to edit).
    static func adding(to tree: [PropertyNode], for layer: Layer) -> [PropertyNode] {
        guard case .text(let data) = layer.source, !data.animators.isEmpty else { return tree }
        return tree.map { node in
            guard node.path == PropertyPath(["text"]) else { return node }
            var text = node
            text.children = text.children.map { child in
                guard let animatorID = EditorSession.animatorID(in: child.path), child.path.components.count == 3,
                      let animator = data.animators.first(where: { $0.id == animatorID }) else { return child }
                var group = child
                group.children = group.children.map { row in
                    guard row.isGroup, let ids = EditorSession.selectorIDs(in: row.path), row.path.components.count == 5,
                          let selector = animator.selectors.first(where: { $0.id == ids.selector }) else { return row }
                    var selectorNode = row
                    if !selector.isSupported {
                        selectorNode.isEnabled = false
                        selectorNode.children = []
                        return selectorNode
                    }
                    let settings = specs(for: selector).map { spec in
                        PropertyNode(path: row.path.appending(spec.id), name: spec.name, content: .property(spec))
                    }
                    selectorNode.children = settings + row.children
                    return selectorNode
                }
                let settings = animatorSpecs.map { spec in
                    PropertyNode(path: child.path.appending(spec.id), name: spec.name, content: .property(spec),
                                 isEnabled: spec.id == TextSettingID.clip ? data.pathOptions == nil : true)
                }
                group.children = settings + group.children
                return group
            }
            return text
        }
    }

    // MARK: Values

    /// The row's value (frames for the two times), or nil when the path isn't a stored-choice row of
    /// this layer.
    static func value(of path: PropertyPath, in layer: Layer, rate: FrameRate) -> PropertyValue? {
        guard TextSettingID.isSetting(path), case .text(let data) = layer.source,
              let animatorID = EditorSession.animatorID(in: path), let animator = data.animators.first(where: { $0.id == animatorID }),
              let id = path.last else { return nil }
        if path.components.count == 4 {
            switch id {
            case TextSettingID.grouping: return .choice(groupings.firstIndex { $0.id == animator.groupingID } ?? -1)
            case TextSettingID.clip: return .bool(animator.clipID == TextAnimatorClip.originalLine)
            default: return nil
            }
        }
        guard path.components.count == 6, let ids = EditorSession.selectorIDs(in: path),
              let selector = animator.selectors.first(where: { $0.id == ids.selector }), selector.isSupported else { return nil }
        let timing = selector.timing ?? TextSequenceTiming()
        func frames(_ time: MediaTime) -> Double { Double(time.ticks) / Double(rate.frameDuration.ticks) }
        switch id {
        case TextSettingID.mode: return .choice(modes.firstIndex { $0.id == selector.modeID } ?? -1)
        case TextSettingID.basedOn: return .choice(units.firstIndex { $0.unit == selector.unit } ?? -1)
        case TextSettingID.shape: return .choice(shapes.firstIndex { $0.shape == selector.shape } ?? -1)
        case TextSettingID.randomize: return .bool(selector.randomizeOrder)
        case TextSettingID.anchor: return .choice(anchors.firstIndex { $0.id == timing.anchorID } ?? -1)
        case TextSettingID.duration: return .number(frames(timing.duration))
        case TextSettingID.offset: return .number(frames(timing.offset))
        case TextSettingID.order: return .choice(orders.firstIndex { $0.id == selector.orderID } ?? -1)
        case TextSettingID.response: return .choice(responses.firstIndex { $0.id == selector.responseID } ?? -1)
        case TextSettingID.direction: return .choice(directions.firstIndex { $0.id == selector.polarityID } ?? -1)
        default: return nil
        }
    }

    /// The spec of a stored-choice row.
    static func spec(for path: PropertyPath) -> PropertySpec? {
        guard let id = path.last else { return nil }
        return ([modeSpec, basedOnSpec, shapeSpec, randomizeSpec, anchorSpec, durationSpec, offsetSpec, orderSpec, responseSpec,
                 directionSpec] + animatorSpecs).first { $0.id == id }
    }

    /// Why the row can't be changed now, or nil.
    static func problem(setting path: PropertyPath, in layer: Layer) -> String? {
        if layer.switches.isLocked { return CommandReason.locked }
        if path.last == TextSettingID.clip, layer.source.text?.pathOptions != nil { return TextAnimationReason.pathClip }
        return nil
    }

    /// Sets a stored-choice row. Times are frames, rounded to whole frames (a duration at least one).
    /// Returns false when nothing changed.
    @discardableResult
    static func set(_ value: PropertyValue, of path: PropertyPath, in layer: inout Layer, rate: FrameRate) -> Bool {
        guard problem(setting: path, in: layer) == nil, case .text(var data) = layer.source, let id = path.last,
              let animatorID = EditorSession.animatorID(in: path), let a = data.animators.firstIndex(where: { $0.id == animatorID }) else { return false }
        let before = data
        func pick<T>(_ list: [T]) -> T? { value.choice.flatMap { list.indices.contains($0) ? list[$0] : nil } }
        if path.components.count == 4 {
            switch id {
            case TextSettingID.grouping: if let g = pick(groupings) { data.animators[a].groupingID = g.id }
            case TextSettingID.clip: data.animators[a].clipID = value.bool == true ? TextAnimatorClip.originalLine : TextAnimatorClip.none
            default: return false
            }
        } else {
            guard let ids = EditorSession.selectorIDs(in: path), let s = data.animators[a].selectors.firstIndex(where: { $0.id == ids.selector }),
                  data.animators[a].selectors[s].isSupported else { return false }
            var selector = data.animators[a].selectors[s]
            var timing = selector.timing ?? TextSequenceTiming()
            func ticks(_ frames: Double) -> MediaTime { MediaTime(ticks: Int64(frames.rounded()) * rate.frameDuration.ticks) }
            switch id {
            case TextSettingID.mode: if let m = pick(modes) { selector.modeID = m.id }
            case TextSettingID.basedOn: if let u = pick(units) { selector.unit = u.unit }
            case TextSettingID.shape: if let shape = pick(shapes) { selector.shape = shape.shape }
            case TextSettingID.randomize: selector.randomizeOrder = value.bool ?? false
            case TextSettingID.anchor: if let anchor = pick(anchors) { timing.anchorID = anchor.id }
            case TextSettingID.duration: if let n = value.number, n.isFinite { timing.duration = ticks(max(n, 1)) }
            case TextSettingID.offset: if let n = value.number, n.isFinite { timing.offset = ticks(n) }
            case TextSettingID.order: if let o = pick(orders) { selector.orderID = o.id }
            case TextSettingID.response: if let r = pick(responses) { selector.responseID = r.id }
            case TextSettingID.direction: if let d = pick(directions) { selector.polarityID = d.id }
            default: return false
            }
            if selector.kindID == TextSelectorKind.sequence, [TextSettingID.anchor, TextSettingID.duration, TextSettingID.offset].contains(id) {
                selector.timing = timing
            }
            data.animators[a].selectors[s] = selector
        }
        guard data != before else { return false }
        layer.source = .text(data)
        return true
    }

    // MARK: The sequence window (drawn on the selector's row in the time area)

    /// Where a sequence selector's gesture sits, in composition time: its first unit starting to its
    /// last settling. Nil for a keyframed-progress selector (its keys show it) and for non-sequences.
    /// Follows the layer's trims for the edge anchors, exactly as `TextSequenceMath.progress` does.
    static func window(of selector: TextRangeSelector, on layer: Layer, rate: FrameRate) -> TimeRange? {
        guard selector.kindID == TextSelectorKind.sequence, selector.isSupported else { return nil }
        let timing = selector.timing ?? TextSequenceTiming()
        let first = layer.inPoint.ticks - layer.startTime.ticks
        let last = layer.outPoint.ticks - rate.frameDuration.ticks - layer.startTime.ticks
        let duration = max(timing.duration.ticks, 1), offset = timing.offset.ticks
        let start: Int64, length: Int64
        switch timing.anchorID {
        case TextSequenceAnchor.layerIn:
            length = min(duration, max(0, last - first))
            start = first + offset
        case TextSequenceAnchor.layerOut:
            length = min(duration, max(0, last - first))
            start = last + offset - length
        case TextSequenceAnchor.layerTime, TextSequenceAnchor.repeat:
            length = duration
            start = offset
        default:
            return nil
        }
        return TimeRange(start: MediaTime(ticks: start + layer.startTime.ticks), duration: MediaTime(ticks: max(length, 0)))
    }

    /// A drag of the window: `.body` moves the offset, `.start`/`.end` change the duration (the far end
    /// stays put; for the edge anchors the offset moves with the near end). `delta` is in frames.
    static func dragWindow(_ part: SequenceWindowPart, by frames: Int, timing: TextSequenceTiming, rate: FrameRate) -> TextSequenceTiming {
        var next = timing
        let step = rate.frameDuration.ticks
        let d = Int64(frames) * step
        let minimum = step
        switch part {
        case .body:
            next.offset = MediaTime(ticks: timing.offset.ticks + d)
        case .end:
            next.duration = MediaTime(ticks: max(timing.duration.ticks + d, minimum))
            // An out-anchored gesture ends on the out point (+ offset): moving its end moves the offset.
            if timing.anchorID == TextSequenceAnchor.layerOut {
                next.offset = MediaTime(ticks: timing.offset.ticks + (next.duration.ticks - timing.duration.ticks))
            }
        case .start:
            next.duration = MediaTime(ticks: max(timing.duration.ticks - d, minimum))
            let grew = next.duration.ticks - timing.duration.ticks
            if timing.anchorID != TextSequenceAnchor.layerOut { next.offset = MediaTime(ticks: timing.offset.ticks - grew) }
        }
        return next
    }
}

/// Which part of a sequence window a drag holds.
enum SequenceWindowPart: Hashable, Sendable { case start, body, end }

extension EditorSession {
    /// Sets one stored-choice row on `layerIDs` (the row's own layer first; others that have the same
    /// animator and selector are changed too), one undo step. Says why in the status bar when refused.
    @discardableResult
    func setTextSetting(_ value: PropertyValue, of path: PropertyPath, layers layerIDs: [UUID]) -> Bool {
        guard let composition, let spec = TextSettings.spec(for: path) else { return false }
        if let first = layerIDs.first.flatMap(composition.layer), let problem = TextSettings.problem(setting: path, in: first) {
            statusMessage = problem
            return false
        }
        let rate = composition.frameRate
        var changed = false
        let ok = editComposition("Change \(spec.name)") { comp in
            for id in layerIDs {
                comp.updateLayer(id) { layer in if TextSettings.set(value, of: path, in: &layer, rate: rate) { changed = true } }
            }
        }
        return ok && changed
    }
}
