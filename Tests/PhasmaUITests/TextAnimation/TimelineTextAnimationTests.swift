// OWNER: Interface workstream (O2, Round 5). Text animation in the timeline outline: selector rows
// named by kind with their own properties and stored choices, each choice changed from its row (by
// pointer and by Return), typed frame fields, the sequence window dragged in the time area, the
// animator's Grouping and Clip to Line, the Add ▸ Selector menu, and a selector from a newer version
// shown dimmed with nothing to edit.
import AppKit
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
@Suite struct TimelineTextAnimationTests {
    /// The demo's Title with one animator holding a sequence selector, everything twirled open.
    func scene() throws -> (TimelineHarness, UUID, TextSelectorRef) {
        let h = try TimelineHarness()
        let title = h.layer("Title").id
        h.session.selectLayers([title])
        let ref = try #require(h.session.addTextSelector(kind: TextSelectorKind.sequence).first)
        h.sync()
        open(h, ref)
        return (h, title, ref)
    }

    func open(_ h: TimelineHarness, _ ref: TextSelectorRef) {
        let animator = PropertyPath(["text", "animators", ref.animatorID.uuidString])
        h.panel.outline.expandedLayers.insert(ref.layerID)
        for path in [PropertyPath(["text"]), animator, animator.appending("selectors").appending(ref.selectorID.uuidString)] {
            h.panel.outline.expandedGroups.insert(GroupKey(layerID: ref.layerID, path: path))
        }
        h.panel.outlineDidChange()
        h.sync()
    }

    func selectorPath(_ ref: TextSelectorRef) -> PropertyPath {
        PropertyPath(["text", "animators", ref.animatorID.uuidString, "selectors", ref.selectorID.uuidString])
    }

    func row(_ h: TimelineHarness, _ path: PropertyPath) -> Int? { h.panel.rows.firstIndex { $0.path == path } }

    @Test func selectorRowsShowTheirKindAndTheirOwnProperties() throws {
        let (h, _, ref) = try scene()
        let group = try #require(row(h, selectorPath(ref)))
        #expect(h.panel.rows[group].name == "Sequence Selector 1" && h.panel.rows[group].kind == .group)
        let names = h.panel.rows.filter { $0.path.parent == selectorPath(ref) }.map(\.name)
        #expect(names == ["Based On", "Mode", "Anchor", "Duration", "Offset", "Order", "Response", "Direction"]
                + TextRangeSelector.sequenceSpecs.map(\.name))
        // Stored choices have no stopwatch.
        let mode = try #require(row(h, selectorPath(ref).appending(TextSettingID.mode)))
        #expect(h.panel.rows[mode].spec?.isAnimatable == false)
        // The animator shows Grouping and Clip to Line first.
        let animatorRows = h.panel.rows.filter { $0.path.parent == PropertyPath(["text", "animators", ref.animatorID.uuidString]) }.map(\.name)
        #expect(Array(animatorRows.prefix(2)) == ["Grouping", "Clip to Line"])
        _ = h.panel.measureFrame()
    }

    @Test func choicesChangeFromTheirMenusAndUndo() throws {
        let (h, title, ref) = try scene()
        var shown: NSMenu?
        h.panel.menuPresenter = { menu, _ in shown = menu }
        func choose(_ id: String, _ title: String) throws {
            let index = try #require(row(h, selectorPath(ref).appending(id)))
            shown = nil
            h.panel.showValueMenu(row: index, at: .zero)
            let item = try #require(shown?.items.first { $0.title == title }, "\(id) has \(shown?.items.map(\.title) ?? [])")
            _ = item.target?.perform(item.action, with: item)
            h.sync()
        }
        try choose(TextSettingID.mode, "Subtract")
        #expect(h.session.selector(ref)?.modeID == TextSelectorMode.subtract && h.session.undoName == "Change Mode")
        try choose(TextSettingID.basedOn, "Lines")
        #expect(h.session.selector(ref)?.unit == .lines)
        try choose(TextSettingID.order, "Reverse")
        #expect(h.session.selector(ref)?.orderID == TextSequenceOrder.reverse)
        try choose(TextSettingID.response, "Spring")
        #expect(h.session.selector(ref)?.responseID == TextSequenceResponse.spring)
        try choose(TextSettingID.direction, "Leave")
        #expect(h.session.selector(ref)?.polarityID == TextSequencePolarity.apply)
        try choose(TextSettingID.anchor, "Layer Out")
        #expect(h.session.selector(ref)?.timing?.anchorID == TextSequenceAnchor.layerOut)
        #expect(shown?.items.map(\.title) == ["Layer In", "Layer Out", "Layer Time", "Repeat", "Keyframed Progress"])
        h.session.undo()
        h.sync()
        #expect(h.session.selector(ref)?.timing?.anchorID == TextSequenceAnchor.layerIn)
        // The animator's grouping, and Clip to Line as a switch.
        let animator = PropertyPath(["text", "animators", ref.animatorID.uuidString])
        let grouping = try #require(row(h, animator.appending(TextSettingID.grouping)))
        h.panel.showValueMenu(row: grouping, at: .zero)
        let word = try #require(shown?.items.first { $0.title == "Word" })
        _ = word.target?.perform(word.action, with: word)
        h.sync()
        #expect(textData(h.session, title)?.animators[0].groupingID == TextAnimatorGrouping.word)
        let clip = try #require(row(h, animator.appending(TextSettingID.clip)))
        h.panel.toggleBoolValue(row: clip)
        h.sync()
        #expect(textData(h.session, title)?.animators[0].clipID == TextAnimatorClip.originalLine && h.session.undoName == "Change Clip to Line")
    }

    @Test func returnOpensAChoiceAndTypedFramesSetTheTimes() throws {
        let (h, _, ref) = try scene()
        var shown: NSMenu?
        h.panel.menuPresenter = { menu, _ in shown = menu }
        // Keyboard: focus the Order row and press Return.
        let order = try #require(row(h, selectorPath(ref).appending(TextSettingID.order)))
        h.panel.focusedRow = order
        h.key("\r", code: 36)
        #expect(shown?.items.map(\.title) == ["Forward", "Reverse", "Random"])
        // Duration and Offset are time fields in frames.
        let rate = h.composition.frameRate
        let duration = try #require(row(h, selectorPath(ref).appending(TextSettingID.duration)))
        h.panel.applyTypedValue("15", row: h.panel.rows[duration], dimension: 0)
        h.sync()
        #expect(h.session.selector(ref)?.timing?.duration == rate.time(ofFrame: 15) && h.session.undoName == "Change Duration")
        let offset = try #require(row(h, selectorPath(ref).appending(TextSettingID.offset)))
        h.panel.applyTypedValue("-0:00:00:04", row: h.panel.rows[offset], dimension: 0)
        h.sync()
        #expect(h.session.selector(ref)?.timing?.offset == MediaTime(ticks: -4 * rate.frameDuration.ticks))
        // Shown as timecode.
        let spec = TextSettings.offsetSpec
        #expect(ValueFormat.format(-4, spec: spec, rate: rate).hasPrefix("-") && ValueFormat.parse("12", spec: spec, rate: rate) == 12)
    }

    @Test func theSequenceWindowDragsOffsetAndDuration() throws {
        let (h, _, ref) = try scene()
        let rate = h.composition.frameRate
        h.session.setTextSetting(.number(30), of: selectorPath(ref).appending(TextSettingID.duration), layers: [ref.layerID])
        h.sync()
        let group = try #require(row(h, selectorPath(ref)))
        let layer = h.layer("Title")
        let window = try #require(h.panel.sequenceWindow(of: h.panel.rows[group], layer: layer))
        #expect(window.start == layer.inPoint && window.duration == rate.time(ofFrame: 30))
        // The body: Offset moves by whole frames.
        let middle = h.timePoint(window.start + rate.time(ofFrame: 15), row: group)
        #expect(h.panel.hit(middle) == .sequenceWindow(row: group, .body))
        let tenLater = h.timePoint(window.start + rate.time(ofFrame: 25), row: group)
        h.drag(from: middle, to: tenLater)
        #expect(h.session.selector(ref)?.timing?.offset == rate.time(ofFrame: 10) && h.session.undoName == "Change Offset")
        // The end: Duration.
        let moved = try #require(h.panel.sequenceWindow(of: h.panel.rows[group], layer: h.layer("Title")))
        let end = h.timePoint(moved.end, row: group)
        #expect(h.panel.hit(end) == .sequenceWindow(row: group, .end))
        h.drag(from: end, to: h.timePoint(moved.end + rate.time(ofFrame: 6), row: group))
        #expect(h.session.selector(ref)?.timing?.duration == rate.time(ofFrame: 36) && h.session.undoName == "Change Duration")
        h.session.undo()
        h.sync()
        #expect(h.session.selector(ref)?.timing?.duration == rate.time(ofFrame: 30))
        _ = h.panel.measureFrame()
    }

    /// The rows and the window drawn, dark and light; PNGs with PHASMA_TIMELINE_SNAPSHOTS=<dir>.
    @Test func theRowsAndTheWindowDraw() throws {
        let (h, _, ref) = try scene()
        h.session.setTextSetting(.number(24), of: selectorPath(ref).appending(TextSettingID.duration), layers: [ref.layerID])
        h.session.setTextSetting(.number(6), of: selectorPath(ref).appending(TextSettingID.offset), layers: [ref.layerID])
        h.sync()
        if let group = row(h, selectorPath(ref)) { h.panel.scroll(toY: h.panel.metrics.rowTops[max(group - 4, 0)]) }
        let dir = ProcessInfo.processInfo.environment["PHASMA_TIMELINE_SNAPSHOTS"].map { URL(fileURLWithPath: $0) }
        for dark in [true, false] {
            h.panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let image = try #require(h.panel.snapshotImage(scale: 2))
            #expect(image.width > 0)
            if let dir {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                    .write(to: dir.appendingPathComponent("timeline-text-selector-\(dark ? "dark" : "light").png"))
            }
        }
    }

    @Test func theAddMenuOffersEveryKindOfSelector() throws {
        let (h, title, ref) = try scene()
        let animatorRow = try #require(row(h, PropertyPath(["text", "animators", ref.animatorID.uuidString])))
        let menu = NSMenu()
        h.panel.addGroupItems(to: menu, row: animatorRow)
        let add = try #require(menu.items.first { $0.title == "Add" }?.submenu)
        #expect(add.items.contains { $0.title == "Position (em)" })
        let selectors = try #require(add.items.first { $0.title == "Selector" }?.submenu)
        #expect(selectors.items.map(\.title) == ["Range", "Sequence", "Wiggly"])
        let wiggly = selectors.items[2]
        _ = wiggly.target?.perform(wiggly.action, with: wiggly)
        h.sync()
        #expect(textData(h.session, title)?.animators[0].selectors.last?.kindID == TextSelectorKind.wiggly)
        #expect(menu.items.contains { $0.title == "Grouping" } && menu.items.contains { $0.title == "Clip to Line" })
        // The Animate menu has Position (em).
        let layerMenu = NSMenu()
        h.panel.addAnimateMenu(to: layerMenu, layer: h.layer("Title"))
        #expect(layerMenu.items.first { $0.title == "Animate" }?.submenu?.items.contains { $0.title == "Position (em)" } == true)
        // A selector's own menu has its choices and Convert Timing.
        let selectorMenu = NSMenu()
        #expect(h.panel.addSelectorItems(to: selectorMenu, row: try #require(row(h, selectorPath(ref)))))
        #expect(["Based On", "Mode", "Anchor", "Order", "Response", "Direction", "Convert Timing to Progress Keys", "Delete Selector"]
            .allSatisfy { title in selectorMenu.items.contains { $0.title == title } })
        let convert = try #require(selectorMenu.items.first { $0.title == "Convert Timing to Progress Keys" })
        _ = convert.target?.perform(convert.action, with: convert)
        h.sync()
        #expect(h.session.selector(ref)?.timing?.anchorID == TextSequenceAnchor.manual)
        // Progress is now keyed, and its keys draw on its row like any property's.
        let progress = try #require(row(h, selectorPath(ref).appending("progress")))
        #expect(h.layer("Title").property(at: h.panel.rows[progress].path)?.keyframes.count == 2)
    }

    @Test func clipToLineOnAPathIsDisabledAndSaysWhy() throws {
        let (h, title, ref) = try scene()
        let mask = Mask(name: "Arc", path: .ellipse(in: Rect(x: 0, y: 0, width: 400, height: 200)), mode: .none)
        h.session.editComposition("Path") { c in
            c.updateLayer(title) { l in
                l.masks.append(mask)
                guard case .text(var data) = l.source else { return }
                data.pathOptions = TextPathOptions(maskID: mask.id)
                l.source = .text(data)
            }
        }
        h.sync()
        let clip = try #require(row(h, PropertyPath(["text", "animators", ref.animatorID.uuidString, TextSettingID.clip])))
        #expect(!h.panel.rows[clip].isEnabled)
        #expect(h.panel.help(forRow: clip) == "Text on a path can't clip to its line.")
        let before = h.session.project
        h.panel.toggleBoolValue(row: clip)
        #expect(h.session.project == before && h.session.statusMessage == "Text on a path can't clip to its line.")
    }

    @Test func aSelectorFromANewerVersionIsDimmedAndInert() throws {
        let h = try TimelineHarness()
        let title = h.layer("Title").id
        var future = TextRangeSelector(name: "Orbit Selector 1")
        future.kindID = "orbit"
        let animator = TextAnimator(name: "Animator 1", selectors: [future], properties: ["opacity": AnimatedProperty(.number(0))])
        h.session.editComposition("Future") { c in
            c.updateLayer(title) { l in
                guard case .text(var data) = l.source else { return }
                data.animators = [animator]
                l.source = .text(data)
            }
        }
        h.sync()
        let ref = TextSelectorRef(layerID: title, animatorID: animator.id, selectorID: future.id)
        open(h, ref)
        let group = try #require(row(h, selectorPath(ref)))
        #expect(h.panel.rows[group].name == "Orbit Selector 1" && !h.panel.rows[group].isEnabled && !h.panel.rows[group].hasChildren)
        // No rows to edit under it.
        #expect(!h.panel.rows.contains { $0.path.hasPrefix(selectorPath(ref)) && $0.path != selectorPath(ref) })
        #expect(h.panel.help(forRow: group) == "Made by a newer version of Phasma. It is kept but not drawn.")
        #expect(h.panel.accessibilityLabel(for: group).contains("It is kept but not drawn."))
        // Its menu only explains; nothing in it does anything.
        let menu = NSMenu()
        h.panel.addGroupItems(to: menu, row: group)
        #expect(menu.items.map(\.title) == ["Made by a newer version of Phasma. It is kept but not drawn."] && !menu.items[0].isEnabled)
        // A stored choice addressed to it reads and sets nothing.
        let layer = h.layer("Title")
        #expect(TextSettings.value(of: selectorPath(ref).appending(TextSettingID.mode), in: layer, rate: h.composition.frameRate) == nil)
        let before = h.session.project
        #expect(!h.session.setTextSetting(.choice(1), of: selectorPath(ref).appending(TextSettingID.mode), layers: [title]))
        #expect(h.session.project == before)
        _ = h.panel.measureFrame()
    }
}
