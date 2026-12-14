// OWNER: Interface workstream (O2, Round 5). The text animation commands: apply a built-in recipe
// (`Composition.applyTextRecipe`) to every selected text layer in one undo step and reveal what it
// added; Animation ▸ Text ▸ Add Sequence Selector, Add Wiggly Selector, Add Outline, Remove Outline and
// Convert Timing to Progress Keys; and the stored choices of selectors and animators (mode, unit,
// order, response, direction, anchor, duration, offset, grouping, clip) that the timeline edits.
import Foundation
import PhasmaCore

enum TextAnimationReason {
    static let noText = "Select a text layer to apply an animation."
    static let noTextLayer = "Select a text layer first."
    static let pathClip = "Text on a path can't clip to its line."
    static let unsupportedSelector = "Made by a newer version of Phasma. It is kept but not drawn."
    static let noOutline = "The selected text has no outline."
    static let hasOutline = "The selected text already has an outline."
    static let noSequence = "The selected text has no sequence selector to convert."
}

/// A selector or animator located by ids (the timeline's rows and the commands name them this way).
public struct TextSelectorRef: Hashable, Sendable {
    public var layerID: UUID
    public var animatorID: UUID
    public var selectorID: UUID

    public init(layerID: UUID, animatorID: UUID, selectorID: UUID) {
        self.layerID = layerID
        self.animatorID = animatorID
        self.selectorID = selectorID
    }
}

extension EditorSession {
    // MARK: Targets

    /// The selected text layers (locked ones included), top first.
    var selectedTextLayersIncludingLocked: [Layer] { selectedLayers.filter { $0.source.text != nil } }

    /// Why a text recipe can't be applied to the selection now, or nil.
    public var applyTextRecipeProblem: String? {
        guard composition != nil else { return CommandReason.noComposition }
        let text = selectedTextLayersIncludingLocked
        guard !text.isEmpty else { return TextAnimationReason.noText }
        return text.allSatisfy(\.switches.isLocked) ? CommandReason.locked : nil
    }

    /// Applies the built-in recipe `recipeID` to `layerIDs` (default: every editable selected text
    /// layer) at the playhead, in one undo step named after the recipe, then reveals what it added.
    /// Locked and non-text layers are left alone. Returns the ids of the animators added.
    @discardableResult
    public func applyTextRecipe(_ recipeID: String, to layerIDs: Set<UUID>? = nil) -> [UUID] {
        guard let recipe = TextRecipeCatalog.recipe(recipeID) else {
            statusMessage = "That text animation isn't available."
            return []
        }
        guard let composition else { statusMessage = CommandReason.noComposition; return [] }
        let candidates: [Layer]
        if let layerIDs {
            candidates = composition.layers.filter { layerIDs.contains($0.id) }
        } else {
            if let problem = applyTextRecipeProblem { statusMessage = problem; return [] }
            candidates = selectedLayers
        }
        let targets = candidates.filter { $0.source.text != nil && !$0.switches.isLocked }
        guard !targets.isEmpty else {
            statusMessage = candidates.contains { $0.source.text != nil } ? CommandReason.locked : "“\(recipe.name)” animates text. \(TextAnimationReason.noText)"
            return []
        }
        let before: [UUID: Set<UUID>] = Dictionary(uniqueKeysWithValues: targets.map { ($0.id, Set($0.source.text?.animators.map(\.id) ?? [])) })
        let time = playheadFrame
        var failure: String?
        let ok = editComposition("Apply “\(recipe.name)”") { comp in
            for layer in targets {
                do { try comp.applyTextRecipe(recipe, to: layer.id, at: time) } catch { failure = "\(error)" }
            }
        }
        guard ok else {
            if let failure { statusMessage = failure }
            return []
        }
        // What was added, for the reveal: the new animators' rows, and the outline when the recipe sets one.
        var added: [UUID] = []
        var paths: Set<PropertyPath> = []
        for layer in targets {
            guard case .text(let data)? = self.composition?.layer(layer.id)?.source else { continue }
            for animator in data.animators where !(before[layer.id]?.contains(animator.id) ?? false) {
                added.append(animator.id)
                paths.formUnion(Self.revealPaths(of: animator))
            }
            if recipe.outline != nil { paths.formUnion(TextOutlineAppearance.specs.map { PropertyPath(["text", "outline", $0.id]) }) }
        }
        var next = selection
        next.layerIDs = Set(targets.map(\.id))
        if next != selection { selection = next }
        revealTextPaths(paths, layers: Set(targets.map(\.id)))
        statusMessage = targets.count == 1 ? "Applied “\(recipe.name)” to “\(targets[0].name)”." : "Applied “\(recipe.name)” to \(targets.count) text layers."
        return added
    }

    /// The rows that show an animator in the timeline: its selectors' properties and its own.
    static func revealPaths(of animator: TextAnimator) -> Set<PropertyPath> {
        let base = PropertyPath(["text", "animators", animator.id.uuidString])
        var paths = Set(animator.properties.keys.map { base.appending($0) })
        for selector in animator.selectors {
            let selectorBase = base.appending("selectors").appending(selector.id.uuidString)
            paths.formUnion(selector.specs.map { selectorBase.appending($0.id) })
        }
        if paths.isEmpty { paths.insert(base.appending(TextSettingID.grouping)) }
        return paths
    }

    /// Asks the timeline to open exactly these rows of these layers.
    func revealTextPaths(_ paths: Set<PropertyPath>, layers: Set<UUID>) {
        guard !paths.isEmpty else { return }
        extras.revealSerial += 1
        extras.revealRequest = PropertyRevealRequest(kind: .paths, layerIDs: layers, paths: paths, adding: true, serial: extras.revealSerial)
    }

    // MARK: Animation ▸ Text

    /// The animators a selector command adds to: per editable selected text layer, the animators whose
    /// rows are selected, else its last animator; nil for a layer with none (one is made).
    private var targetAnimators: [(layerID: UUID, animatorID: UUID?)] {
        var result: [(layerID: UUID, animatorID: UUID?)] = []
        let rows = selectedRowAddresses
        for layer in selectedTextLayers {
            guard case .text(let data) = layer.source else { continue }
            let chosen = Set(rows.filter { $0.layerID == layer.id }.compactMap { Self.animatorID(in: $0.path) })
            let existing = data.animators.map(\.id).filter(chosen.contains)
            if existing.isEmpty { result.append((layer.id, data.animators.last?.id)) } else { result += existing.map { (layer.id, $0) } }
        }
        return result
    }

    /// The selected outline rows of the active composition (stored-choice rows included, which
    /// `selectedPropertyAddresses` leaves out because they aren't animated properties).
    var selectedRowAddresses: [PropertyAddress] {
        guard let id = activeCompositionID else { return [] }
        return selection.properties.filter { $0.compositionID == id }
    }

    /// `text/animators/<id>/…` → the animator id.
    nonisolated static func animatorID(in path: PropertyPath) -> UUID? {
        let c = path.components
        guard c.count >= 3, c[0] == "text", c[1] == "animators" else { return nil }
        return UUID(uuidString: c[2])
    }

    /// `text/animators/<a>/selectors/<s>/…` → the selector's ids.
    nonisolated static func selectorIDs(in path: PropertyPath) -> (animator: UUID, selector: UUID)? {
        let c = path.components
        guard c.count >= 5, c[0] == "text", c[1] == "animators", c[3] == "selectors",
              let a = UUID(uuidString: c[2]), let s = UUID(uuidString: c[4]) else { return nil }
        return (a, s)
    }

    public var addTextSelectorProblem: String? { textOnPathProblem }

    /// Animation ▸ Text ▸ Add Sequence Selector / Add Wiggly Selector: a new selector of `kindID` on the
    /// target animators (a new animator — fading in for a sequence, a small drift for a wiggle — on a
    /// text layer that has none). Returns the new selectors.
    @discardableResult
    public func addTextSelector(kind kindID: String) -> [TextSelectorRef] {
        if let problem = addTextSelectorProblem { statusMessage = problem; return [] }
        let targets = targetAnimators
        let label = kindID == TextSelectorKind.wiggly ? "Wiggly Selector" : kindID == TextSelectorKind.sequence ? "Sequence Selector" : "Range Selector"
        var made: [TextSelectorRef] = []
        var reveal: Set<PropertyPath> = []
        editComposition("Add \(label)") { comp in
            for target in targets {
                comp.updateLayer(target.layerID) { layer in
                    guard case .text(var data) = layer.source else { return }
                    var index = target.animatorID.flatMap { id in data.animators.firstIndex { $0.id == id } }
                    if index == nil {
                        let properties: [String: AnimatedProperty] = kindID == TextSelectorKind.wiggly
                            ? ["positionEm": AnimatedProperty(.vec2(Vec2(0.04, 0.04)))]
                            : ["opacity": AnimatedProperty(.number(0))]
                        data.animators.append(TextAnimator(name: "Animator \(data.animators.count + 1)", selectors: [], properties: properties))
                        index = data.animators.count - 1
                    }
                    guard let i = index else { return }
                    let selector = Self.newSelector(kind: kindID, in: data.animators[i])
                    data.animators[i].selectors.append(selector)
                    made.append(TextSelectorRef(layerID: layer.id, animatorID: data.animators[i].id, selectorID: selector.id))
                    reveal.formUnion(Self.revealPaths(of: data.animators[i]))
                    layer.source = .text(data)
                }
            }
        }
        revealTextPaths(reveal, layers: Set(targets.map(\.layerID)))
        return made
    }

    /// A selector of `kindID` named after the selectors of its kind the animator already has.
    static func newSelector(kind kindID: String, in animator: TextAnimator) -> TextRangeSelector {
        let same = animator.selectors.filter { $0.kindID == kindID }.count + 1
        switch kindID {
        case TextSelectorKind.sequence: return .sequence(name: "Sequence Selector \(same)")
        case TextSelectorKind.wiggly: return .wiggly(name: "Wiggly Selector \(same)")
        default: return TextRangeSelector(name: "Range Selector \(same)")
        }
    }

    public var addTextOutlineProblem: String? {
        if let problem = textOnPathProblem { return problem }
        return selectedTextLayers.allSatisfy { $0.source.text?.outline != nil } ? TextAnimationReason.hasOutline : nil
    }

    public var removeTextOutlineProblem: String? {
        if let problem = textOnPathProblem { return problem }
        return selectedTextLayers.contains { $0.source.text?.outline != nil } ? nil : TextAnimationReason.noOutline
    }

    /// Animation ▸ Text ▸ Add Outline: a contour accent a twenty-fifth of an em wide on every selected
    /// text layer without one, then its rows are shown.
    public func addTextOutline() {
        if let problem = addTextOutlineProblem { statusMessage = problem; return }
        let ids = Set(selectedTextLayers.filter { $0.source.text?.outline == nil }.map(\.id))
        editComposition("Add Outline") { comp in
            for id in ids {
                comp.updateLayer(id) { layer in
                    guard case .text(var data) = layer.source else { return }
                    data.outline = TextOutlineAppearance(properties: ["widthEm": AnimatedProperty(.number(0.04))])
                    layer.source = .text(data)
                }
            }
        }
        revealTextPaths(Set(TextOutlineAppearance.specs.map { PropertyPath(["text", "outline", $0.id]) }), layers: ids)
    }

    /// Animation ▸ Text ▸ Remove Outline.
    public func removeTextOutline() {
        if let problem = removeTextOutlineProblem { statusMessage = problem; return }
        let ids = Set(selectedTextLayers.filter { $0.source.text?.outline != nil }.map(\.id))
        editComposition("Remove Outline") { comp in
            for id in ids {
                comp.updateLayer(id) { layer in
                    guard case .text(var data) = layer.source else { return }
                    data.outline = nil
                    layer.source = .text(data)
                }
            }
        }
    }

    /// The sequence selectors Convert Timing to Progress Keys works on: those whose rows are selected,
    /// else every sequence selector on the editable selected text layers.
    var convertTimingTargets: [TextSelectorRef] {
        var chosen: [TextSelectorRef] = []
        var all: [TextSelectorRef] = []
        let selected = selectedRowAddresses
        for layer in selectedTextLayers {
            guard case .text(let data) = layer.source else { continue }
            let picked = Set(selected.filter { $0.layerID == layer.id }.compactMap { Self.selectorIDs(in: $0.path)?.selector })
            for animator in data.animators {
                for selector in animator.selectors where selector.kindID == TextSelectorKind.sequence {
                    let ref = TextSelectorRef(layerID: layer.id, animatorID: animator.id, selectorID: selector.id)
                    all.append(ref)
                    if picked.contains(selector.id) { chosen.append(ref) }
                }
            }
        }
        return chosen.isEmpty ? all : chosen
    }

    public var convertTimingProblem: String? {
        if let problem = textOnPathProblem { return problem }
        let targets = convertTimingTargets
        guard !targets.isEmpty else { return TextAnimationReason.noSequence }
        let convertible = targets.filter { ref in (selector(ref)?.timing?.anchorID ?? TextSequenceAnchor.layerIn) != TextSequenceAnchor.manual }
        if convertible.isEmpty, let first = targets.first.flatMap(selector) { return "“\(first.name)” already takes its timing from Progress." }
        return nil
    }

    func selector(_ ref: TextSelectorRef) -> TextRangeSelector? {
        guard case .text(let data)? = composition?.layer(ref.layerID)?.source else { return nil }
        return data.animators.first { $0.id == ref.animatorID }?.selectors.first { $0.id == ref.selectorID }
    }

    /// Animation ▸ Text ▸ Convert Timing to Progress Keys (`Composition.convertSequenceTimingToProgressKeys`)
    /// on the target selectors, in one undo step; their Progress rows are then shown and selected.
    @discardableResult
    public func convertSequenceTiming(_ refs: [TextSelectorRef]? = nil) -> Bool {
        if refs == nil, let problem = convertTimingProblem { statusMessage = problem; return false }
        let targets = (refs ?? convertTimingTargets).filter { ref in
            (selector(ref)?.timing?.anchorID ?? TextSequenceAnchor.layerIn) != TextSequenceAnchor.manual
        }
        guard !targets.isEmpty, let compositionID = activeCompositionID else { return false }
        var failure: String?
        let ok = editComposition("Convert Timing to Progress Keys") { comp in
            for ref in targets {
                do { try comp.convertSequenceTimingToProgressKeys(selector: ref.selectorID, animator: ref.animatorID, layer: ref.layerID) }
                catch { failure = "\(error)" }
            }
        }
        if let failure { statusMessage = failure }
        guard ok else { return false }
        let paths = targets.map { ref in
            (ref.layerID, PropertyPath(["text", "animators", ref.animatorID.uuidString, "selectors", ref.selectorID.uuidString, "progress"]))
        }
        var next = selection
        next.properties = Set(paths.map { PropertyAddress(compositionID: compositionID, layerID: $0.0, path: $0.1) })
        selection = next
        revealTextPaths(Set(paths.map(\.1)), layers: Set(targets.map(\.layerID)))
        return true
    }
}
