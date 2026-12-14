// OWNER: Interface workstream (U1, Round 5B). Effect Controls on a text layer, headless: a text
// animation's section (its parameters, before picture effects, Convert to Animators and its refusal),
// a Phase A recipe's stored animators (their properties, their selectors' properties and stored
// choices, editable and undoable), the outline's section, effects reordering only among their own
// kind, an effect's Look written in one edit and "Custom" after, a saved layout naming the retired
// Text Animations panel, and text effects in the timeline (the fx switch, U).
import AppKit
import Foundation
import Testing
import PhasmaCore
import PhasmaEngine
@testable import PhasmaUI

@MainActor
private func observed(_ session: EditorSession) -> SessionObserver {
    let observer = SessionObserver(session: session)
    observer.refreshAll()
    return observer
}

@MainActor
@Suite struct EffectControlsTextTests {
    @Test func aTextAnimationShowsItsParametersBeforePictureEffects() throws {
        registerTestEffects()
        let (session, ids) = try makeTextSession(["Title"])
        session.selectLayers(ids)
        // The picture effect first in the list; the text animation after it.
        session.applyEffect("channel.invert")
        session.applyEffect(sampleTextEffectID)
        let observer = observed(session)
        let sections = observer.effectControls.sections
        #expect(sections.map(\.kind) == [.textEffect, .effect])
        let text = try #require(sections.first)
        let descriptor = try #require(EffectCatalog.descriptor(for: sampleTextEffectID))
        #expect(text.name == descriptor.name && text.rows.map(\.spec.id) == descriptor.parameters.map(\.id))
        #expect(text.rows.allSatisfy { $0.path.components.first == "effects" && $0.path.components[1] == text.effectID.uuidString })
        // Its values are the parameters' defaults, and edit like any effect's (one undo step).
        let duration = try #require(text.rows.first { $0.spec.id == "duration" })
        #expect(observer.effectControls.cell(duration.path).value == duration.spec.defaultValue)
        let editor = ParameterEditor(session: session)
        #expect(editor.set(.number(1.2), path: duration.path, layers: text.layerIDs, leadID: ids[0], name: "Change Duration"))
        #expect(observer.effectControls.cell(duration.path).value == .number(1.2))
        session.undo()
        #expect(observer.effectControls.cell(duration.path).value == duration.spec.defaultValue)
        // The empty state of a text layer says where text animations are.
        session.editComposition("Clear") { $0.updateLayer(ids[0]) { $0.effects = [] } }
        observer.refreshAll()
        #expect(observer.effectControls.sections.isEmpty && observer.effectControls.isTextLayer)
    }

    @Test func aPhaseARecipeShowsItsAnimatorsAndTheyEditAndUndo() throws {
        let (session, ids) = try makeTextSession(["Close Set"])
        session.selectLayers(ids)
        let recipe = try #require(TextRecipeCatalog.all.first { !$0.animators.isEmpty && $0.animators.contains { !$0.selectors.isEmpty } })
        #expect(!session.applyTextRecipe(recipe.id).isEmpty)
        let observer = observed(session)
        let sections = observer.effectControls.sections
        let animators = sections.filter { $0.kind == .animator }
        let data = try #require(textData(session, ids[0]))
        #expect(animators.map(\.effectID) == data.animators.map(\.id))
        let first = try #require(animators.first)
        let animator = try #require(data.animators.first)
        let selector = try #require(animator.selectors.first)
        // Grouping (and Clip to Line), the animator's own properties, then each selector under its heading.
        #expect(first.rows.first?.path.last == TextSettingID.grouping)
        for id in animator.properties.keys { #expect(first.rows.contains { $0.path.last == id && $0.group == nil }, "\(id)") }
        let selectorRows = first.rows.filter { $0.group == selector.name }
        #expect(selectorRows.contains { $0.path.last == TextSettingID.basedOn })
        for spec in selector.specs { #expect(selectorRows.contains { $0.path.last == spec.id }, "\(spec.id)") }
        // Stored choices have no stopwatch; properties do.
        #expect(first.rows.filter { TextSettingID.isSetting($0.path) }.allSatisfy { !$0.spec.isAnimatable })
        // An animator property edits through the same editor, one undo step.
        let editor = ParameterEditor(session: session)
        let property = try #require(first.rows.first { !TextSettingID.isSetting($0.path) && $0.spec.kind == .number })
        let before = session.project
        let value = PropertyValue.number((observer.effectControls.cell(property.path).value?.number ?? 0) + 10)
        #expect(editor.set(value, path: property.path, layers: first.layerIDs, leadID: ids[0], name: "Change \(property.spec.name)"))
        #expect(observer.effectControls.cell(property.path).value == value.clamped(to: property.spec))
        session.undo()
        #expect(session.project == before)
        // A stored choice (the selector's Based On) edits through it too, and shows its new value.
        let basedOn = try #require(selectorRows.first { $0.path.last == TextSettingID.basedOn })
        let current = observer.effectControls.cell(basedOn.path).value?.choice ?? 0
        let next = (current + 1) % TextSettings.units.count
        #expect(editor.set(.choice(next), path: basedOn.path, layers: first.layerIDs, leadID: ids[0], name: "Change Based On"))
        observer.refreshAll()
        #expect(observer.effectControls.cell(basedOn.path).value == .choice(next))
        #expect(textData(session, ids[0])?.animators.first?.selectors.first?.unit == TextSettings.units[next].unit)
        session.undo()
        #expect(session.project == before)
        // A sequence's Duration scrubs as one undo step.
        if let duration = selectorRows.first(where: { $0.path.last == TextSettingID.duration }) {
            let frames = observer.effectControls.cell(duration.path).value?.number ?? 0
            editor.beginScrub()
            editor.scrub(duration.path, layers: first.layerIDs, leadID: ids[0], component: nil, by: 6)
            editor.endScrub(name: "Change Duration")
            observer.refreshAll()
            #expect(observer.effectControls.cell(duration.path).value == .number(frames + 6))
            session.undo()
            #expect(session.project == before)
        }
        // The animator's switch and removal are one step each.
        session.setTextAnimatorEnabled(animator.id, of: ids[0], enabled: false)
        #expect(textData(session, ids[0])?.animators.first?.isEnabled == false)
        session.undo()
        session.removeTextAnimator(animator.id, from: ids[0])
        #expect(textData(session, ids[0])?.animators.count == data.animators.count - 1)
        session.undo()
        #expect(session.project == before)
    }

    @Test func theOutlineHasItsOwnSection() throws {
        let (session, ids) = try makeTextSession(["Title"])
        session.selectLayers(ids)
        session.addTextOutline()
        let observer = observed(session)
        let outline = try #require(observer.effectControls.sections.first { $0.kind == .outline })
        #expect(outline.rows.map(\.path) == TextOutlineAppearance.specs.map { PropertyPath(["text", "outline", $0.id]) })
        #expect(observer.effectControls.cell(PropertyPath(["text", "outline", "widthEm"])).value == .number(0.04))
        session.removeTextOutline(from: ids[0])
        #expect(textData(session, ids[0])?.outline == nil)
    }

    @Test func effectsReorderOnlyAmongTheirOwnKind() throws {
        registerTestEffects()
        let (session, ids) = try makeTextSession(["Title"])
        session.selectLayers(ids)
        let p1 = try #require(session.applyEffect("channel.invert").first)
        let t1 = try #require(session.applyEffect(sampleTextEffectID).first)
        let p2 = try #require(session.applyEffect("channel.invert").first)
        let t2 = try #require(session.applyEffect(sampleTextEffectID).first)
        func order() -> [UUID] { session.composition?.layer(ids[0])?.effects.map(\.id) ?? [] }
        func shown() -> [UUID] { EffectControlsModel.sections(lead: session.composition!.layer(ids[0])!).map(\.effectID) }
        #expect(order() == [p1, t1, p2, t2])
        #expect(shown() == [t1, t2, p1, p2])
        // Text onto text: takes its place.
        session.moveEffect(t2, of: ids[0], onto: t1)
        #expect(shown() == [t2, t1, p1, p2])
        // A picture effect dropped on a text animation stays in the picture section, at its top.
        session.moveEffect(p2, of: ids[0], onto: t2)
        #expect(shown() == [t2, t1, p2, p1])
        // A text animation dropped on a picture effect goes to the end of the text animations.
        session.moveEffect(t2, of: ids[0], onto: p1)
        #expect(shown() == [t1, t2, p2, p1])
        // Move Up / Move Down step within the kind; the edges stay.
        session.moveEffectWithinKind(p1, of: ids[0], by: -1)
        #expect(shown() == [t1, t2, p1, p2])
        session.moveEffectWithinKind(t1, of: ids[0], by: -1)
        #expect(shown() == [t1, t2, p1, p2])
        // Pure: the index for each case.
        let effects = try #require(session.composition?.layer(ids[0])?.effects)
        #expect(EffectControlsModel.reorderIndex(moving: t1, onto: t1, in: effects) == nil)
    }

    @Test func convertToAnimatorsAndItsRefusal() throws {
        registerTestEffects()
        let (session, ids) = try makeTextSession(["Title"])
        session.selectLayers(ids)
        let effect = try #require(session.applyEffect(sampleTextEffectID).first)
        let path = PropertyPath(["effects", effect.uuidString, "duration"])
        session.editComposition("Animate") { $0.setAnimated(true, of: path, layer: ids[0], at: .zero) }
        let before = session.project
        let refusal = try #require(session.convertTextEffectToAnimators(effect, of: ids[0]))
        #expect(refusal.contains("is animated"))
        #expect(session.project == before)
        session.editComposition("Still") { $0.setAnimated(false, of: path, layer: ids[0], at: .zero) }
        let still = session.project
        #expect(session.convertTextEffectToAnimators(effect, of: ids[0]) == nil)
        let layer = try #require(session.composition?.layer(ids[0]))
        #expect(layer.effects.isEmpty && layer.source.text?.animators.isEmpty == false)
        #expect(session.undoName == "Convert “Baseline Rise” to Animators")
        // The animators it made are Effect Controls' sections now.
        let observer = observed(session)
        #expect(observer.effectControls.sections.map(\.kind).allSatisfy { $0 == .animator })
        session.undo()
        #expect(session.project == still)
    }

    @Test func aLookWritesItsValuesInOneEditThenSaysCustom() throws {
        registerTestEffects()
        let neon = EffectLook(name: "Neon", values: ["coreSize": .number(4), "glowSpread": .number(96), "glowColor": .color(RGBAColor(red: 1, green: 0.2, blue: 0.6))])
        let fire = EffectLook(name: "Fire", values: ["coreSize": .number(6), "glowSpread": .number(64)])
        let saved = EffectLooks.provider
        EffectLooks.provider = { $0 == energyEffectID ? [neon, fire] : [] }
        defer { EffectLooks.provider = saved }
        let (session, ids) = try makeTextSession(["Title"])
        session.selectLayers(ids)
        let effect = try #require(session.applyEffect(energyEffectID).first)
        let observer = observed(session)
        let section = try #require(observer.effectControls.sections.first { $0.effectID == effect })
        #expect(section.looks.map(\.name) == ["Neon", "Fire"] && section.kind == .effect)
        #expect(observer.effectControls.lookCell(effect).current == nil) // the defaults are no look: "Custom"
        // Energy's four glows sit under "Glow Layers", which opens closed.
        #expect(section.groupedRows.contains { $0.group == "Glow Layers" && $0.rows.count == 8 })
        #expect(Theme.EffectControls.collapsedGroups.contains("Glow Layers"))
        let before = session.project
        session.applyEffectLook(neon, to: effect, of: ids[0])
        #expect(session.undoName == "Look: Neon")
        let params = try #require(session.composition?.layer(ids[0])?.effects.first?.params)
        #expect(params["coreSize"]?.base == .number(4) && params["glowSpread"]?.base == .number(96))
        observer.refreshAll()
        #expect(observer.effectControls.lookCell(effect).current == "Neon")
        // One value changed by hand: "Custom".
        let editor = ParameterEditor(session: session)
        editor.set(.number(5), path: PropertyPath(["effects", effect.uuidString, "coreSize"]), layers: [ids[0]], leadID: ids[0], name: "Change Core Size")
        #expect(observer.effectControls.lookCell(effect).current == nil)
        session.undo()
        session.undo()
        #expect(session.project == before)
        // Without looks (Energy's aren't written yet), no Look row.
        EffectLooks.provider = { _ in [] }
        let lead = try #require(session.composition?.layer(ids[0]))
        #expect(EffectControlsModel.sections(lead: lead).allSatisfy { $0.looks.isEmpty })
    }
}

@MainActor
@Suite struct RetiredTextAnimationsPanelTests {
    @Test func aSavedLayoutWithTheOldPanelOpensWithEffectsAndPresets() throws {
        let suite = "phasma.tests.layout.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // Round 5's Text workspace as it was saved: the browser first in the left column, and Effects
        // & Presets elsewhere too.
        var layout = WorkspaceLayout.defaults(for: .text)
        layout.slots[.left] = [.effectControls, .project]
        layout.selected[.left] = .effectControls
        var json = try #require(String(data: JSONEncoder().encode(layout), encoding: .utf8))
        #expect(json.contains("\"effectControls\",\"project\""))
        json = json.replacingOccurrences(of: "\"effectControls\",\"project\"", with: "\"textAnimations\",\"effectControls\",\"project\"")
        json = json.replacingOccurrences(of: "\"selected\":[\"left\",\"effectControls\"", with: "\"selected\":[\"left\",\"textAnimations\"")
        defaults.set(Data(json.utf8), forKey: WorkspaceState.layoutKey(.text))
        defaults.set(WorkspacePreset.text.rawValue, forKey: WorkspaceState.presetKey)
        let state = WorkspaceState(defaults: defaults)
        #expect(state.preset == .text)
        // It opened (not the default), with Effects & Presets once, where the browser was.
        #expect(state.layout.panels(in: .left) == [.effectsPresets, .effectControls, .project])
        let all = PanelSlot.allCases.flatMap { state.layout.panels(in: $0) }
        #expect(all.filter { $0 == .effectsPresets }.count == 1)
        #expect(!PanelKind.allCases.map(\.rawValue).contains("textAnimations"))
    }

    @Test func theTextWorkspacePairsEffectsAndPresetsWithEffectControls() {
        let layout = WorkspaceLayout.defaults(for: .text)
        #expect(layout.slot(of: .effectControls) == .left && layout.slot(of: .effectsPresets) != nil && layout.slot(of: .effectsPresets) != .left)
        let menu = MainMenu.build()
        let window = menu.items.first { $0.title == "Window" }?.submenu
        func titles(_ menu: NSMenu?) -> [String] { (menu?.items ?? []).flatMap { [$0.title] + titles($0.submenu) } }
        #expect(!titles(window).contains("Text Animations"))
        #expect(!titles(menu.items.first { $0.title == "Animation" }?.submenu).contains { $0.hasPrefix("Text Animations") })
    }
}

@MainActor
@Suite struct TimelineTextEffectTests {
    @Test func textEffectsShowUnderEffectsWithTheFxSwitchAndU() throws {
        registerTestEffects()
        let h = try TimelineHarness()
        let composition = h.composition
        let text = Layer.text(TextDocument(text: "Title", style: TextStyle(fontSize: 48)), name: "Title", in: composition)
        h.session.addLayer(text)
        h.session.selectLayers([text.id])
        let effect = try #require(h.session.applyEffect(sampleTextEffectID).first)
        let path = PropertyPath(["effects", effect.uuidString, "distanceEm"])
        h.session.editComposition("Animate") { $0.setAnimated(true, of: path, layer: text.id, at: .zero) }
        h.sync()
        let layer = try #require(h.session.composition?.layer(text.id))
        // The fx switch means something for a layer whose only effect is a text animation.
        #expect(TimelineSwitch.effects.applies(to: layer))
        // U reveals the keyed parameter under Effects ▸ Baseline Rise.
        h.session.selectLayers([text.id])
        h.session.perform(.revealAnimated)
        #expect(h.session.extras.revealRequest?.paths.contains(path) == true)
        h.sync()
        #expect(h.panel.rows.contains { $0.layerID == text.id && $0.kind == .property && $0.path == path })
        #expect(h.panel.rows.contains { $0.layerID == text.id && $0.kind == .group && $0.path == PropertyPath(["effects", effect.uuidString]) })
    }
}
