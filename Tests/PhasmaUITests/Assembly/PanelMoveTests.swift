// OWNER: Interface workstream (A1). Panels move between groups (a tab dragged onto another group's tabs,
// or the tab's Move To menu), the arrangement is remembered per workspace, and the viewer and the
// timeline stay where they are.
import AppKit
import Foundation
import Testing
@testable import PhasmaUI

@MainActor
@Suite struct PanelMoveTests {
    @Test func panelsMoveBetweenGroupsAndAreRemembered() throws {
        let suite = "phasma.tests.move.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let defaults = try #require(UserDefaults(suiteName: suite))
        let state = WorkspaceState(defaults: defaults)
        #expect(state.layout.slot(of: .effectsPresets) == .rightMiddle)
        state.move(.effectsPresets, to: .left, at: 0)
        #expect(state.layout.panels(in: .left).first == .effectsPresets && state.layout.shown(in: .left) == .effectsPresets)
        #expect(state.layout.panels(in: .rightMiddle).isEmpty && state.focusedPanel == .effectsPresets)
        // The Composition and Timeline panels don't move; nothing moves into the centre.
        state.move(.timeline, to: .left)
        state.move(.info, to: .center)
        #expect(state.layout.slot(of: .timeline) == .bottom && state.layout.slot(of: .info) == .rightTop)
        // Remembered for this workspace, and back to the default on Reset.
        let reopened = WorkspaceState(defaults: defaults)
        #expect(reopened.layout.slot(of: .effectsPresets) == .left)
        reopened.resetLayout()
        #expect(reopened.layout.slot(of: .effectsPresets) == .rightMiddle)
    }

    @Test func movedPanelsLayOutWithoutOverlap() {
        var layout = WorkspaceLayout.defaults(for: .standard)
        layout.slots[.rightMiddle] = []
        layout.slots[.left] = [.effectsPresets, .project, .effectControls]
        let geometry = WorkspaceGeometry.frames(for: layout, in: CGSize(width: 1440, height: 870), maximized: nil, header: Theme.panelHeaderHeight)
        #expect(geometry.groups[.rightMiddle] == nil)
        let frames = Array(geometry.groups.values)
        for (i, a) in frames.enumerated() { for b in frames.dropFirst(i + 1) { #expect(!a.insetBy(dx: 0.5, dy: 0.5).intersects(b)) } }
    }
}
