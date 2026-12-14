// OWNER: Interface workstream (O2, Round 5). The text animation commands through the real session:
// applying a recipe (one undo step, redo, several layers, refusals with their reasons, the reveal),
// the Animation ▸ Text commands, every stored choice of a selector and an animator, Convert Timing to
// Progress Keys, search by tag, and a saved preset of a sequence animation re-made on another layer.
import AppKit
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
func makeTextSession(_ texts: [String] = ["Title", "Caption"]) throws -> (EditorSession, [UUID]) {
    let session = try makeSession()
    var ids: [UUID] = []
    for text in texts {
        let composition = try #require(session.composition)
        let layer = Layer.text(TextDocument(text: text, style: TextStyle(fontSize: 48)), name: text, in: composition)
        session.addLayer(layer)
        ids.append(layer.id)
    }
    return (session, ids)
}

@MainActor
func textData(_ session: EditorSession, _ id: UUID) -> TextLayerData? {
    guard case .text(let data)? = session.composition?.layer(id)?.source else { return nil }
    return data
}

/// The recipe every test applies: the catalog's first (the library grows; the tests don't depend on which).
var firstRecipe: TextRecipe { TextRecipeCatalog.all[0] }

@MainActor
@Suite struct TextRecipeApplyTests {
    @Test func applyingIsOneUndoStepOnEverySelectedTextLayer() throws {
        let (session, ids) = try makeTextSession()
        session.selectLayers(ids)
        session.goTo(MediaTime(seconds: 1))
        let before = session.project
        #expect(session.applyTextRecipeProblem == nil)
        #expect(!session.applyTextRecipe(firstRecipe.id).isEmpty)
        let after = session.project
        for id in ids {
            let data = try #require(textData(session, id))
            #expect(data.animators.count == firstRecipe.animators.count)
            // New ids: nothing refers back to the recipe.
            #expect(Set(data.animators.map(\.id)).isDisjoint(with: firstRecipe.animators.map(\.id)))
            #expect(data.animators.map(\.name) == firstRecipe.animators.map(\.name))
        }
        #expect(session.undoName == "Apply “\(firstRecipe.name)”")
        session.undo()
        #expect(session.project == before)
        session.redo()
        #expect(session.project == after)
        #expect(session.currentTime == MediaTime(seconds: 1))
    }

    @Test func theNewAnimatorIsRevealedInTheTimeline() throws {
        let (session, ids) = try makeTextSession(["Title"])
        session.selectLayers(ids)
        let added = session.applyTextRecipe(firstRecipe.id)
        let animator = try #require(added.first)
        let request = try #require(session.extras.revealRequest)
        #expect(request.kind == .paths && request.layerIDs == Set(ids))
        #expect(request.paths.allSatisfy { EditorSession.animatorID(in: $0) == animator || $0.components.starts(with: ["text", "outline"]) })
        #expect(!request.paths.isEmpty)
    }

    @Test func theTimelineOpensWhatWasApplied() throws {
        let h = try TimelineHarness()
        let title = h.layer("Title").id
        h.session.selectLayers([title])
        let animator = try #require(h.session.applyTextRecipe(firstRecipe.id).first)
        h.sync()
        let groupPath = PropertyPath(["text", "animators", animator.uuidString])
        #expect(h.panel.rows.contains { $0.layerID == title && $0.kind == .group && $0.path == groupPath && $0.isExpanded })
        #expect(h.panel.rows.contains { $0.layerID == title && $0.kind == .property && $0.path.hasPrefix(groupPath) })
    }

    @Test func refusalsSayWhy() throws {
        // A non-text selection.
        let session = try makeSession(layers: 1)
        let solid = try #require(session.composition?.layers.first?.id)
        session.selectLayers([solid])
        #expect(session.applyTextRecipeProblem == "Select a text layer to apply an animation.")
        #expect(session.applyTextRecipe(firstRecipe.id).isEmpty)
        #expect(!session.canUndo || session.undoName != "Apply “\(firstRecipe.name)”")
        // Nothing selected.
        session.selectLayers([])
        #expect(session.applyTextRecipeProblem == "Select a text layer to apply an animation.")
        // A locked text layer.
        let (texts, ids) = try makeTextSession(["Locked"])
        texts.editComposition("Lock") { $0.updateLayer(ids[0]) { $0.switches.isLocked = true } }
        texts.selectLayers(ids)
        let before = texts.project
        #expect(texts.applyTextRecipeProblem == CommandReason.locked)
        #expect(texts.applyTextRecipe(firstRecipe.id).isEmpty)
        #expect(texts.project == before && texts.statusMessage == CommandReason.locked)
        // A drop on a non-text layer says the recipe animates text.
        #expect(session.applyTextRecipe(firstRecipe.id, to: [solid]).isEmpty)
        #expect(session.statusMessage?.contains("animates text") == true)
        // An unknown recipe.
        #expect(texts.applyTextRecipe("no.suchRecipe").isEmpty && texts.statusMessage == "That text animation isn't available.")
    }

    @Test func aLockedLayerAmongOthersIsLeftAlone() throws {
        let (session, ids) = try makeTextSession()
        session.editComposition("Lock") { $0.updateLayer(ids[1]) { $0.switches.isLocked = true } }
        session.selectLayers(ids)
        session.applyTextRecipe(firstRecipe.id)
        #expect(textData(session, ids[0])?.animators.isEmpty == false)
        #expect(textData(session, ids[1])?.animators.isEmpty == true)
    }
}

@MainActor
@Suite struct TextAnimationMenuCommandTests {
    @Test func addSequenceAndWigglySelectors() throws {
        let (session, ids) = try makeTextSession(["Title"])
        session.selectLayers([])
        #expect(session.problem(for: .addSequenceSelector) == CommandReason.noLayer)
        session.selectLayers(ids)
        // No animator yet: one is made, fading in.
        let made = session.addTextSelector(kind: TextSelectorKind.sequence)
        #expect(made.count == 1 && session.undoName == "Add Sequence Selector")
        var data = try #require(textData(session, ids[0]))
        #expect(data.animators.count == 1 && data.animators[0].selectors.map(\.kindID) == [TextSelectorKind.sequence])
        #expect(data.animators[0].selectors[0].name == "Sequence Selector 1" && data.animators[0].properties["opacity"] != nil)
        // The next goes on the same animator.
        #expect(session.perform(.addWigglySelector))
        data = try #require(textData(session, ids[0]))
        #expect(data.animators.count == 1 && data.animators[0].selectors.map(\.kindID) == [TextSelectorKind.sequence, TextSelectorKind.wiggly])
        #expect(data.animators[0].selectors[1].name == "Wiggly Selector 1")
        session.undo()
        #expect(textData(session, ids[0])?.animators[0].selectors.count == 1)
    }

    @Test func outlineAddAndRemove() throws {
        let (session, ids) = try makeTextSession(["Title"])
        session.selectLayers(ids)
        #expect(session.problem(for: .removeTextOutline) == "The selected text has no outline.")
        #expect(session.perform(.addTextOutline))
        #expect(textData(session, ids[0])?.outline != nil && session.undoName == "Add Outline")
        #expect(session.problem(for: .addTextOutline) == "The selected text already has an outline.")
        #expect(session.extras.revealRequest?.paths.contains(PropertyPath(["text", "outline", "widthEm"])) == true)
        #expect(session.perform(.removeTextOutline))
        #expect(textData(session, ids[0])?.outline == nil)
        session.undo()
        #expect(textData(session, ids[0])?.outline != nil)
    }

    @Test func convertTimingThenUndo() throws {
        let (session, ids) = try makeTextSession(["Title"])
        session.selectLayers(ids)
        #expect(session.problem(for: .convertSequenceTiming) == TextAnimationReason.noSequence)
        let ref = try #require(session.addTextSelector(kind: TextSelectorKind.sequence).first)
        let before = session.project
        #expect(session.problem(for: .convertSequenceTiming) == nil)
        #expect(session.perform(.convertSequenceTiming))
        #expect(session.undoName == "Convert Timing to Progress Keys")
        let selector = try #require(session.selector(ref))
        #expect(selector.timing?.anchorID == TextSequenceAnchor.manual)
        #expect(selector.properties["progress"]?.keyframes.count == 2)
        // Progress is now an ordinary keyframed property, selected, ready for the graph editor.
        let progress = PropertyPath(["text", "animators", ref.animatorID.uuidString, "selectors", ref.selectorID.uuidString, "progress"])
        #expect(session.selection.properties.contains { $0.path == progress })
        #expect(session.composition?.layer(ids[0])?.animatedProperties().contains { $0.path == progress } == true)
        #expect(session.problem(for: .convertSequenceTiming)?.contains("already takes its timing from Progress") == true)
        session.undo()
        #expect(session.project == before)
    }

    @Test func everyCommandHasItsMenuItem() {
        let menu = MainMenu.build()
        let animation = menu.items.first { $0.title == "Animation" }?.submenu
        // The separate Text Animations browser is gone: text animations are in Effects & Presets.
        #expect(animation?.items.contains { $0.title.contains("Text Animations") } == false)
        let text = animation?.items.first { $0.title == "Text" }?.submenu
        let actions = Set(text?.items.compactMap(\.action) ?? [])
        for command in [Command.addSequenceSelector, .addWigglySelector, .addTextOutline, .removeTextOutline, .convertSequenceTiming] {
            #expect(actions.contains(command.selector), "\(command)")
        }
    }
}

@MainActor
@Suite struct TextSettingTests {
    /// A text layer with one animator holding a sequence selector and a range selector.
    func scene() throws -> (EditorSession, UUID, TextSelectorRef, TextSelectorRef) {
        let (session, ids) = try makeTextSession(["Title"])
        session.selectLayers(ids)
        let sequence = try #require(session.addTextSelector(kind: TextSelectorKind.sequence).first)
        session.editComposition("Range") { c in
            c.updateLayer(ids[0]) { l in
                guard case .text(var data) = l.source else { return }
                data.animators[0].selectors.append(TextRangeSelector(name: "Range Selector 1"))
                l.source = .text(data)
            }
        }
        let range = try #require(textData(session, ids[0])?.animators[0].selectors.last.map {
            TextSelectorRef(layerID: ids[0], animatorID: sequence.animatorID, selectorID: $0.id)
        })
        return (session, ids[0], sequence, range)
    }

    func path(_ ref: TextSelectorRef, _ id: String) -> PropertyPath {
        PropertyPath(["text", "animators", ref.animatorID.uuidString, "selectors", ref.selectorID.uuidString, id])
    }

    @Test func eachSelectorChoiceEditsAndUndoes() throws {
        let (session, layer, sequence, range) = try scene()
        let rate = try #require(session.composition?.frameRate)
        func check(_ ref: TextSelectorRef, _ id: String, _ value: PropertyValue, name: String, _ read: (TextRangeSelector) -> Bool) throws {
            let before = session.project
            #expect(session.setTextSetting(value, of: path(ref, id), layers: [layer]), "\(id)")
            let selector = try #require(session.selector(ref))
            #expect(read(selector), "\(id)")
            #expect(session.undoName == "Change \(name)")
            // The row reads back what was set.
            let edited = try #require(session.composition?.layer(layer))
            #expect(TextSettings.value(of: path(ref, id), in: edited, rate: rate) == value, "\(id)")
            session.undo()
            #expect(session.project == before, "\(id)")
            session.redo()
        }
        try check(sequence, TextSettingID.mode, .choice(2), name: "Mode") { $0.modeID == TextSelectorMode.intersect }
        try check(sequence, TextSettingID.basedOn, .choice(2), name: "Based On") { $0.unit == .words }
        try check(sequence, TextSettingID.order, .choice(2), name: "Order") { $0.orderID == TextSequenceOrder.seeded }
        try check(sequence, TextSettingID.response, .choice(2), name: "Response") { $0.responseID == TextSequenceResponse.spring }
        try check(sequence, TextSettingID.direction, .choice(1), name: "Direction") { $0.polarityID == TextSequencePolarity.apply }
        try check(sequence, TextSettingID.anchor, .choice(3), name: "Anchor") { $0.timing?.anchorID == TextSequenceAnchor.repeat }
        try check(sequence, TextSettingID.duration, .number(12), name: "Duration") { $0.timing?.duration == rate.time(ofFrame: 12) }
        try check(sequence, TextSettingID.offset, .number(-3), name: "Offset") { $0.timing?.offset == MediaTime(ticks: -3 * rate.frameDuration.ticks) }
        try check(range, TextSettingID.shape, .choice(1), name: "Shape") { $0.shape == .rampUp }
        try check(range, TextSettingID.randomize, .bool(true), name: "Randomize Order") { $0.randomizeOrder }
        // Changing the anchor never changes the direction (Core's rule).
        let polarity = try #require(session.selector(sequence)?.polarityID)
        session.setTextSetting(.choice(1), of: path(sequence, TextSettingID.anchor), layers: [layer])
        #expect(session.selector(sequence)?.polarityID == polarity)
        // A duration is at least a frame.
        session.setTextSetting(.number(0), of: path(sequence, TextSettingID.duration), layers: [layer])
        #expect(session.selector(sequence)?.timing?.duration == rate.frameDuration)
    }

    @Test func groupingAndClipEditAndClipIsRefusedOnAPath() throws {
        let (session, layer, sequence, _) = try scene()
        let base = PropertyPath(["text", "animators", sequence.animatorID.uuidString])
        #expect(session.setTextSetting(.choice(1), of: base.appending(TextSettingID.grouping), layers: [layer]))
        #expect(textData(session, layer)?.animators[0].groupingID == TextAnimatorGrouping.word && session.undoName == "Change Grouping")
        #expect(session.setTextSetting(.bool(true), of: base.appending(TextSettingID.clip), layers: [layer]))
        #expect(textData(session, layer)?.animators[0].clipID == TextAnimatorClip.originalLine)
        session.undo()
        #expect(textData(session, layer)?.animators[0].clipID == TextAnimatorClip.none)
        // On a path: refused, with the reason.
        let mask = Mask(name: "Arc", path: .ellipse(in: Rect(x: 0, y: 0, width: 200, height: 100)), mode: .none)
        session.editComposition("Path") { c in
            c.updateLayer(layer) { l in
                l.masks.append(mask)
                guard case .text(var data) = l.source else { return }
                data.pathOptions = TextPathOptions(maskID: mask.id)
                l.source = .text(data)
            }
        }
        let before = session.project
        #expect(!session.setTextSetting(.bool(true), of: base.appending(TextSettingID.clip), layers: [layer]))
        #expect(session.statusMessage == "Text on a path can't clip to its line." && session.project == before)
    }

    @Test func theSequenceWindowFollowsTrimsAndDragsInFrames() throws {
        let (session, layer, sequence, _) = try scene()
        let composition = try #require(session.composition)
        let rate = composition.frameRate
        var l = try #require(composition.layer(layer))
        let selector = try #require(session.selector(sequence))
        let window = try #require(TextSettings.window(of: selector, on: l, rate: rate))
        #expect(window.start == l.inPoint && window.duration == (selector.timing ?? TextSequenceTiming()).duration)
        // Trimming the in point moves an in-anchored window.
        l.inPoint = rate.time(ofFrame: 10)
        #expect(TextSettings.window(of: selector, on: l, rate: rate)?.start == rate.time(ofFrame: 10))
        // Dragging: the body moves the offset, the end lengthens, the start keeps the end in place.
        let timing = TextSequenceTiming(anchorID: TextSequenceAnchor.layerIn, duration: rate.time(ofFrame: 20), offset: .zero)
        #expect(TextSettings.dragWindow(.body, by: 5, timing: timing, rate: rate).offset == rate.time(ofFrame: 5))
        #expect(TextSettings.dragWindow(.end, by: 5, timing: timing, rate: rate).duration == rate.time(ofFrame: 25))
        let fromStart = TextSettings.dragWindow(.start, by: 5, timing: timing, rate: rate)
        #expect(fromStart.duration == rate.time(ofFrame: 15) && fromStart.offset == rate.time(ofFrame: 5))
        #expect(TextSettings.dragWindow(.end, by: -40, timing: timing, rate: rate).duration == rate.frameDuration)
        // A keyframed-progress selector has no window: its keys show it.
        var manual = selector
        manual.timing = TextSequenceTiming(anchorID: TextSequenceAnchor.manual)
        #expect(TextSettings.window(of: manual, on: l, rate: rate) == nil)
    }
}

@MainActor
@Suite struct TextAnimationPresetTests {
    @Test func aSavedSequenceAnimationIsRemadeOnAnotherLayer() throws {
        let (session, ids) = try makeTextSession(["Title", "Caption"])
        session.selectLayers([ids[0]])
        session.applyTextRecipe(firstRecipe.id)
        session.addTextOutline()
        #expect(session.problem(for: .saveAnimationPreset) == nil)
        let preset = try #require(session.saveAnimationPreset(named: "Rise"))
        let saved = try #require(session.extras.presets.first { $0.id == preset })
        #expect(saved.text?.animators.count == firstRecipe.animators.count && saved.text?.outline != nil)
        // Animator paths don't travel by id.
        #expect(!saved.preset.properties.keys.contains { $0.components.starts(with: ["text", "animators"]) })
        session.selectLayers([ids[1]])
        session.goTo(MediaTime(seconds: 1))
        session.perform(.applyAnimationPreset, argument: preset.uuidString)
        let source = try #require(textData(session, ids[0]))
        let target = try #require(textData(session, ids[1]))
        #expect(target.animators.count == source.animators.count && target.outline == source.outline)
        #expect(Set(target.animators.map(\.id)).isDisjoint(with: source.animators.map(\.id)))
        for (a, b) in zip(target.animators, source.animators) {
            #expect(a.name == b.name && a.groupingID == b.groupingID && a.clipID == b.clipID && a.properties == b.properties)
            #expect(a.selectors.map(\.kindID) == b.selectors.map(\.kindID) && a.selectors.map(\.timing) == b.selectors.map(\.timing))
            #expect(Set(a.selectors.map(\.id)).isDisjoint(with: b.selectors.map(\.id)))
        }
        // It survives the settings store.
        let reloaded = SessionExtras.loadPresets(from: session.extras.presetStore)
        #expect(reloaded.first { $0.id == preset }?.text == saved.text)
    }

    /// A preset as Round 4 wrote it: an id and Core's preset, nothing else.
    struct RoundFourPreset: Codable { var id: UUID; var preset: AnimationPreset }

    @Test func oldPresetsWithoutATextPartStillLoad() throws {
        let fade = AnimationPreset(name: "Old", properties: [.opacity: AnimatedProperty(.number(0), keyframes: [Keyframe(time: .zero, value: .number(0))])])
        let old = try JSONEncoder().encode([RoundFourPreset(id: UUID(), preset: fade)])
        #expect(!(String(data: old, encoding: .utf8) ?? "").contains("\"text\""))
        let decoded = try JSONDecoder().decode([SavedAnimationPreset].self, from: old)
        #expect(decoded.count == 1 && decoded[0].name == "Old" && decoded[0].text == nil)
    }
}
