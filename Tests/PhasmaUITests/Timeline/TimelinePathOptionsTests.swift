// OWNER: Timeline workstream (B1). Text on a path in the outline: the Path Options group, the Path menu
// of the layer's masks (None takes the text off its path), the three switches and Core's margins.
import AppKit
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
@Suite struct TimelinePathOptionsTests {
    func scene() throws -> (TimelineHarness, UUID, UUID) {
        let h = try TimelineHarness()
        let title = h.layer("Title").id
        var mask = Mask(name: "Arc", path: .ellipse(in: Rect(x: 0, y: 0, width: 400, height: 200)), mode: .none)
        mask.name = "Arc"
        h.session.editComposition("Mask") { $0.updateLayer(title) { $0.masks.append(mask) } }
        h.panel.outline.expandedLayers.insert(title)
        h.panel.outline.expandedGroups.insert(GroupKey(layerID: title, path: PropertyPath(["text"])))
        h.panel.outline.expandedGroups.insert(GroupKey(layerID: title, path: TextPathRows.group))
        h.panel.outlineDidChange()
        h.sync()
        return (h, title, mask.id)
    }

    func rowIndex(_ h: TimelineHarness, _ path: PropertyPath, _ layer: UUID) -> Int? {
        h.panel.rows.firstIndex { $0.layerID == layer && $0.path == path }
    }

    @Test func thePathMenuPutsTextOnAMaskAndNoneTakesItOff() throws {
        let (h, title, mask) = try scene()
        // Off a path: the group shows only the Path row, reading None.
        let pathRow = try #require(rowIndex(h, TextPathRows.path, title))
        #expect(h.panel.rows.contains { $0.layerID == title && $0.path == TextPathRows.group && $0.kind == .group })
        #expect(rowIndex(h, TextPathRows.reversed, title) == nil)
        #expect(TextPathRows.value(of: TextPathRows.path, in: h.layer("Title")) == .choice(0))
        var shown: NSMenu?
        h.panel.menuPresenter = { menu, _ in shown = menu }
        h.panel.showValueMenu(row: pathRow, at: .zero)
        let menu = try #require(shown)
        #expect(menu.items.map(\.title) == ["None", "Arc"])
        let arc = menu.items[1]
        _ = arc.target?.perform(arc.action, with: arc)
        h.sync()
        #expect(h.layer("Title").source.text?.pathOptions?.maskID == mask)
        #expect(h.session.undoName == "Set Text Path")
        // On a path: the switches and the margins show.
        for (path, _) in TextPathRows.switches { #expect(rowIndex(h, path, title) != nil) }
        #expect(rowIndex(h, TextPathRows.group.appending("firstMargin"), title) != nil)
        #expect(rowIndex(h, TextPathRows.group.appending("lastMargin"), title) != nil)
        // Each switch toggles its option.
        let reverse = try #require(rowIndex(h, TextPathRows.reversed, title))
        h.panel.toggleBoolValue(row: reverse)
        #expect(h.layer("Title").source.text?.pathOptions?.isReversed == true)
        let perpendicular = try #require(rowIndex(h, TextPathRows.perpendicular, title))
        h.panel.toggleBoolValue(row: perpendicular)
        #expect(h.layer("Title").source.text?.pathOptions?.isPerpendicular == false)
        let force = try #require(rowIndex(h, TextPathRows.forcesAlignment, title))
        h.panel.toggleBoolValue(row: force)
        #expect(h.layer("Title").source.text?.pathOptions?.forcesAlignment == true)
        // None takes it off.
        shown = nil
        h.panel.showValueMenu(row: try #require(rowIndex(h, TextPathRows.path, title)), at: .zero)
        let none = try #require(shown?.items.first)
        _ = none.target?.perform(none.action, with: none)
        h.sync()
        #expect(h.layer("Title").source.text?.pathOptions == nil)
        #expect(rowIndex(h, TextPathRows.reversed, title) == nil)
        // The rows draw (offscreen) without trouble.
        _ = h.panel.measureFrame()
    }
}

@MainActor
@Suite struct TimelineFrameBlendingTests {
    @Test func footageLayersHaveAFrameBlendingSwitchBesideMotionBlur() throws {
        var composition = TimelineDemo.makeComposition()
        let footage = Layer(name: "Plate", source: .footage(assetID: UUID()), outPoint: composition.duration)
        composition.insertLayer(footage)
        let h = try TimelineHarness(composition)
        let columns = h.panel.columns
        let blend = try #require(columns.switchCell(.frameBlend)), blur = try #require(columns.switchCell(.motionBlur))
        #expect(blend.upperBound <= blur.lowerBound + 0.5)
        #expect(TimelineSwitch.frameBlend.applies(to: footage) && !TimelineSwitch.frameBlend.applies(to: h.layer("Title")))
        let row = try #require(h.row(of: "Plate"))
        h.click(h.outlinePoint(x: (blend.lowerBound + blend.upperBound) / 2, row: row))
        #expect(h.layer("Plate").switches.blendsFrames)
        // A solid's cell is empty: a click there changes nothing.
        let bar = try #require(h.row(of: "Bar 1"))
        h.click(h.outlinePoint(x: (blend.lowerBound + blend.upperBound) / 2, row: bar))
        #expect(!h.layer("Bar 1").switches.blendsFrames)
        _ = h.panel.measureFrame()
    }
}
