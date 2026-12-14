// OWNER: Interface workstream (U2, Round 5B). Energy's Look row with the real looks (Core's
// `EnergyLooks`: Classic, Neon, Electric, Fire, Plasma, Laser, Portal), which write Composite too (a
// look made of light alone shows the light without the layer's fill): each look is written in one
// undoable edit and the row says its name; any value changed makes it "Custom"; undo brings the look
// back; a fresh Energy is Classic; and each menu item's help is that look's one-line summary.
import AppKit
import Foundation
import Testing
import PhasmaCore
import PhasmaEngine
@testable import PhasmaUI

@MainActor
@Suite struct EnergyLookTests {
    @Test func everyRealLookWritesInOneEditIsRecognisedAndUndoes() throws {
        registerTestEffects()
        let (session, ids) = try makeTextSession(["Glow"])
        session.selectLayers(ids)
        let effect = try #require(session.applyEffect(energyEffectID).first)
        let observer = SessionObserver(session: session)
        observer.refreshAll()
        let section = try #require(observer.effectControls.sections.first { $0.effectID == effect })
        #expect(section.looks.map(\.name) == EnergyLooks.all.map(\.name))
        #expect(section.looks.map(\.summary) == EnergyLooks.all.map(\.summary))
        let cell = observer.effectControls.lookCell(effect)
        // A fresh Energy has the defaults: Classic.
        #expect(cell.current == "Classic")
        for look in section.looks {
            let before = session.project
            session.applyEffectLook(look, to: effect, of: ids[0])
            #expect(cell.current == look.name, "after choosing \(look.name)")
            let wrote = session.project != before
            // One undo step (none when the values were the look's already: Classic on a fresh Energy).
            if wrote { #expect(session.undoName == "Look: \(look.name)") }
            let applied = try #require(session.composition?.layer(ids[0])?.effects.first { $0.id == effect })
            for (id, value) in look.values {
                #expect(applied.params[id]?.base == value, "\(look.name) wrote \(id)")
            }
            // Composite is part of the look (light-only looks show the light alone).
            #expect(look.values["composite"] != nil)
            // Any value of the look changed by hand: Custom.
            let core = PropertyPath(["effects", effect.uuidString, "coreSize"])
            let size = applied.params["coreSize"]?.base.number ?? 3
            session.editComposition("Change Core Size") { $0.setValue(.number(size + 1), of: core, layer: ids[0], at: .zero) }
            #expect(cell.current == nil, "\(look.name) changed by hand is Custom")
            session.undo()
            #expect(cell.current == look.name)
            if wrote {
                session.undo()
                #expect(session.project == before)
                session.redo()
                #expect(cell.current == look.name)
            }
        }
    }

    @Test func theMenuSaysEachLooksSummaryAndCustomWhenNoneMatches() throws {
        registerTestEffects()
        let looks = EffectLooks.looks(for: energyEffectID)
        #expect(looks.count == 7)
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        LookPopUp.fill(button, looks: looks, current: "Neon")
        #expect(button.itemTitles == EnergyLooks.all.map(\.name))
        #expect(button.titleOfSelectedItem == "Neon")
        for (item, look) in zip(button.itemArray, EnergyLooks.all) { #expect(item.toolTip == look.summary) }
        // No look matches: Custom first, selected, then the looks.
        LookPopUp.fill(button, looks: looks, current: nil)
        #expect(button.itemArray.first?.title == LookPopUp.customTitle && button.itemArray[1].isSeparatorItem)
        #expect(button.titleOfSelectedItem == LookPopUp.customTitle)
        #expect(Array(button.itemArray.dropFirst(2)).map(\.title) == EnergyLooks.all.map(\.name))
        // Choosing a look through the popup asks for that look, once.
        var chosen: [String] = []
        let popUp = LookPopUp(looks: looks, current: nil) { chosen.append($0.name) }
        let coordinator = popUp.makeCoordinator()
        button.selectItem(withTitle: "Fire")
        coordinator.chose(button)
        button.selectItem(withTitle: LookPopUp.customTitle)
        coordinator.chose(button)
        #expect(chosen == ["Fire"])
    }
}
