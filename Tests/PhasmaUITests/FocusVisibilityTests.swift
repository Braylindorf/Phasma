// OWNER: Shell workstream. Focus rings show after keyboard navigation, not after a click (`FocusVisibility`).
import AppKit
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
@Suite struct FocusVisibilityTests {
    private func tab(_ h: WindowFocusHarness, back: Bool = false) {
        h.key("\t", code: 48, flags: back ? [.shift] : [])
    }

    @Test func aTimelineRowShowsItsRingOnlyAfterKeyboardNavigation() throws {
        let h = try WindowFocusHarness()
        defer { h.close() }
        for name in ["One", "Two"] {
            h.session.addLayer(Layer.solid(name: name, color: .white, size: PixelSize(width: 40, height: 40), in: h.composition))
        }
        h.sync()
        // Mouse-select a row: selected and focused, no ring.
        h.clickTimeline(h.timelineRowPoint(1))
        #expect(h.timeline.focusedRow == 1 && h.session.selection.layerIDs.count == 1)
        #expect(!h.timeline.showsFocusedRowRing)
        // Tab away and back: the ring shows.
        tab(h)
        h.window.makeFirstResponder(h.formattingField)
        tab(h, back: true)
        h.window.makeFirstResponder(h.timeline.inputView)
        #expect(h.timeline.showsFocusedRowRing)
        let selected = h.session.selection.layerIDs
        // Click the same focused row: the ring goes, the selection stays.
        h.clickTimeline(h.timelineRowPoint(1))
        #expect(!h.timeline.showsFocusedRowRing)
        #expect(h.timeline.focusedRow == 1 && h.session.selection.layerIDs == selected)
    }

    @Test func arrowKeysThatMoveBetweenRowsShowTheRing() throws {
        let h = try WindowFocusHarness()
        defer { h.close() }
        for name in ["One", "Two", "Three"] {
            h.session.addLayer(Layer.solid(name: name, color: .white, size: PixelSize(width: 40, height: 40), in: h.composition))
        }
        h.sync()
        h.clickTimeline(h.timelineRowPoint(0))
        #expect(!h.timeline.showsFocusedRowRing)
        // Typing and playhead keys leave the mode as it is.
        let pageDown = h.key("\u{F72D}", code: 121)
        KeyRouting.send(pageDown, to: h.timeline.inputView, menu: WindowFocusHarness.menu)
        #expect(!h.timeline.showsFocusedRowRing)
        // ↓ moves focus to the next row: keyboard navigation.
        let down = h.key("\u{F701}", code: 125)
        KeyRouting.send(down, to: h.timeline.inputView, menu: WindowFocusHarness.menu)
        #expect(h.timeline.focusedRow == 1)
        #expect(h.timeline.showsFocusedRowRing)
    }

    @Test func aScrubFieldShowsItsRingOnlyAfterKeyboardNavigation() throws {
        let h = try WindowFocusHarness()
        defer { h.close() }
        let scrub = ScrubFieldView(frame: NSRect(x: 20, y: 60, width: 64, height: 20))
        h.formatting.addSubview(scrub)
        // A click focuses it (AppKit gives a view that accepts focus the first responder): no ring.
        h.willPress(window: scrub.convert(CGPoint(x: 5, y: 5), to: nil))
        h.window.makeFirstResponder(scrub)
        #expect(h.window.firstResponder === scrub && !scrub.showsFocusRing)
        // Tab away and back: the ring.
        tab(h)
        h.window.makeFirstResponder(h.formattingField)
        tab(h, back: true)
        h.window.makeFirstResponder(scrub)
        #expect(scrub.showsFocusRing)
        // Typing a value: the field being typed in has the system's ring, the scrub none.
        scrub.beginTyping()
        #expect(!scrub.showsFocusRing)
        // Click the same field: no ring, still focused.
        h.willPress(window: scrub.convert(CGPoint(x: 5, y: 5), to: nil))
        h.window.makeFirstResponder(scrub)
        #expect(h.window.firstResponder === scrub && !scrub.showsFocusRing)
    }

    @Test func tabTypedIntoTextRevealsNothing() throws {
        let h = try WindowFocusHarness()
        defer { h.close() }
        h.session.tool = .text
        h.clickViewer(Vec2(60, 50))
        #expect(h.window.firstResponder === h.viewer.textInput)
        tab(h)
        #expect(!FocusVisibility.showsRing(in: h.window))
        // A plain key doesn't either.
        h.key("a", code: 0)
        #expect(!FocusVisibility.showsRing(in: h.window))
    }
}
