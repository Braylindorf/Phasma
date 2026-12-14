// OWNER: Interface workstream (A1; from the Timeline workstream). After Effects' timeline keys sent as the
// app receives them (the menu bar's key equivalents first, through the responder chain, then the input
// layer): J K, B N, [ ] ⌥[ ⌥], F9 and its variants, ⇧F3, F4, Delete, markers, frame steps and nudges,
// copy and paste of keys, and the validation the menus show.
import AppKit
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
@Suite struct TimelineKeyboardTests {
    @Test func jAndKVisitVisibleKeysAndMarkers() throws {
        let h = try TimelineHarness()
        h.openTransform("Title")
        h.session.preview.seek(to: .zero)
        var visited: [MediaTime] = []
        for _ in 0..<6 {
            h.letter("k")
            visited.append(h.session.currentTime)
        }
        // Work area start (0.5 s, also Title's first keys), Intro marker (1 s), opacity key (1.2 s),
        // position key (1.5 s), scale key (2 s), Title's layer marker (3 s).
        #expect(visited == [h.seconds(0.5), h.seconds(1), h.seconds(1.2), h.seconds(1.5), h.seconds(2), h.seconds(3)])
        h.letter("j")
        #expect(h.session.currentTime == h.seconds(2))
    }

    @Test func workAreaAndLayerEdgesFollowThePlayhead() throws {
        let h = try TimelineHarness()
        h.session.preview.seek(to: h.seconds(2))
        h.letter("b")
        #expect(h.composition.workArea.start == h.seconds(2))
        h.session.preview.seek(to: h.seconds(6))
        h.letter("n")
        // The frame under the playhead is the work area's last.
        #expect(h.composition.workArea.end == h.seconds(6) + h.frames(1))

        h.panel.selectRow(try #require(h.row(of: "Bar 1")), flags: [])
        h.sync()
        let bar = h.layer("Bar 1")
        h.session.preview.seek(to: h.seconds(3))
        h.letter("[")
        #expect(h.layer("Bar 1").inPoint == h.seconds(3) && h.layer("Bar 1").outPoint - h.layer("Bar 1").inPoint == bar.outPoint - bar.inPoint)
        h.session.preview.seek(to: h.seconds(4))
        h.letter("]", flags: .option)
        #expect(h.layer("Bar 1").outPoint == h.seconds(4) + h.frames(1) && h.session.undoName == "Trim Out Point")
        h.letter("[", flags: .option)
        #expect(h.layer("Bar 1").inPoint == h.seconds(4) && h.session.undoName == "Trim In Point")
    }

    @Test func easeKeysAndTheGraphEditor() throws {
        let h = try TimelineHarness()
        h.openTransform("Title")
        h.panel.selectRow(try #require(h.row(of: "Title", path: .opacity)), flags: [])
        h.sync()
        let f9 = TimelineHarness.function(NSF9FunctionKey), f3 = TimelineHarness.function(NSF3FunctionKey), f4 = TimelineHarness.function(NSF4FunctionKey)
        h.key(f9, code: 101, flags: .shift) // ⇧F9
        var keys = h.layer("Title").transform.opacity.keyframes
        #expect(keys.allSatisfy { $0.interpolationIn == .bezier && $0.easeIn == [.easy] && $0.interpolationOut == .linear })
        #expect(h.session.undoName == "Easy Ease In")
        h.key(f9, code: 101, flags: [.shift, .command]) // ⇧⌘F9
        keys = h.layer("Title").transform.opacity.keyframes
        #expect(keys.allSatisfy { $0.interpolationOut == .bezier && $0.easeOut == [.easy] } && h.session.undoName == "Easy Ease Out")
        h.panel.applyEaseCommand(.linear)
        h.key(f9, code: 101) // F9
        keys = h.layer("Title").transform.opacity.keyframes
        #expect(keys.allSatisfy { $0.interpolationIn == .bezier && $0.interpolationOut == .bezier && $0.easeOut == [.easy] && $0.easeIn == [.easy] })
        #expect(h.session.undoName == "Easy Ease")
        #expect(h.key(f3, code: 99, flags: .shift) == Command.toggleGraphEditor.selector) // ⇧F3
        #expect(h.panel.showsGraphEditor)
        h.key(f3, code: 99, flags: .shift)
        #expect(!h.panel.showsGraphEditor)
        // F4 flips switches and modes.
        h.key(f4, code: 118)
        #expect(h.panel.columns.showsSwitches && !h.panel.columns.showsModes)
        h.key(f4, code: 118)
        #expect(!h.panel.columns.showsSwitches && h.panel.columns.showsModes)
    }

    @Test func deleteCopyAndPasteKeys() throws {
        PhasmaClipboard.shared = PhasmaClipboard()
        let h = try TimelineHarness()
        h.openTransform("Title")
        h.panel.selectRow(try #require(h.row(of: "Title", path: .scale)), flags: [])
        h.sync()
        #expect(h.key("c", code: 8, flags: .command) == Command.copy.selector)
        let copied = try #require(PhasmaPasteboard.read(PhasmaPasteboard.keyframes, as: KeyframeClipboard.self, from: PhasmaClipboard.shared.pasteboard))
        #expect(copied.items.count == 2)
        // Paste onto Orbit at 4 s: the earliest copied key lands at the playhead.
        h.panel.selectRow(try #require(h.row(of: "Orbit")), flags: [])
        h.sync()
        h.session.preview.seek(to: h.seconds(4))
        h.key("v", code: 9, flags: .command)
        let scale = h.layer("Orbit").transform.scale.keyframes
        #expect(scale.map(\.time) == [h.seconds(4), h.seconds(5.5)] && h.session.undoName == "Paste Keyframes")
        #expect(h.session.selection.keyframes.count == 2)
        #expect(h.key("\u{7F}", code: 51) == Command.delete.selector) // Delete
        #expect(h.layer("Orbit").transform.scale.keyframes.isEmpty && h.session.undoName == "Delete Keyframes")
        #expect(h.session.selection.keyframes.isEmpty)
        // With no keys selected the menus' ease commands are disabled and say why.
        let item = MainMenu.item(.easyEase)
        #expect(!h.actions.validateMenuItem(item) && item.toolTip == CommandReason.noKeyframe)
    }

    @Test func markersFramesAndNudges() throws {
        let h = try TimelineHarness()
        h.session.preview.seek(to: h.seconds(3))
        h.key("!", code: 18, flags: .shift) // ⇧1
        #expect(h.composition.markers.contains { $0.comment == "1" && $0.time == h.seconds(3) })
        h.session.preview.seek(to: .zero)
        h.key("1", code: 18)
        #expect(h.session.currentTime == h.seconds(3))
        h.key("", code: 121) // Page Down
        #expect(h.session.currentTime == h.seconds(3) + h.frames(1))
        h.key("", code: 116, flags: .shift) // ⇧Page Up
        #expect(h.session.currentTime == h.seconds(3) + h.frames(1) - h.frames(10))

        h.panel.selectRow(try #require(h.row(of: "Bar 3")), flags: [])
        h.sync()
        let start = h.layer("Bar 3").startTime
        h.key("", code: 121, flags: .option)
        #expect(h.layer("Bar 3").startTime == start + h.frames(1) && h.session.undoName == "Move Layers")
    }

    @Test func arrowsMoveTheFocusAndReturnRenames() throws {
        let h = try TimelineHarness()
        h.key("", code: 125) // ↓
        #expect(h.panel.focusedRow == 0 && h.session.selection.layerIDs == [h.layer("Title").id])
        h.key("", code: 125)
        #expect(h.panel.focusedRow == 1 && h.session.selection.layerIDs == [h.layer("Subtitle").id])
        h.key("", code: 124) // → opens it
        #expect(h.panel.rows[1].isExpanded)
        h.key("", code: 36) // Return renames
        #expect(h.panel.fieldEditor.isEditing(row: h.panel.rows[1], part: .name))
        h.panel.fieldEditor.cancel()
    }
}
