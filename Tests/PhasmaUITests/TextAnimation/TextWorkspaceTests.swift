// OWNER: Interface workstream (U2, Round 5B). The Text workspace gives Effects & Presets room to browse:
// in the real window (with its toolbar) at 1440 × 900, Text Animations open shows at least eight
// animation rows whole without resizing anything, Effect Controls stays in the left column beside the
// viewer, and Character and Paragraph are a click away. The Default workspace keeps its arrangement.
import AppKit
import Foundation
import Testing
import PhasmaCore
import PhasmaEngine
@testable import PhasmaUI

@MainActor
@Suite(.serialized) struct TextWorkspaceTests {
    /// The animation rows of Effects & Presets wholly inside its visible area.
    private func visibleAnimationRows(_ list: EffectsBrowserScrollView) -> [String] {
        let outline = list.outline
        let visible = outline.visibleRect
        return (0..<outline.numberOfRows).compactMap { row in
            guard let item = outline.item(atRow: row) as? EffectsBrowserItem, let id = item.node.effectID,
                  EffectCatalog.descriptor(for: id)?.kind == .text else { return nil }
            let rect = outline.rect(ofRow: row)
            return visible.contains(rect) ? id : nil
        }
    }

    @Test func eightAnimationRowsShowAt1440By900() async throws {
        registerTestEffects()
        let session = try makeSession()
        let composition = try #require(session.composition)
        let title = Layer.text(TextDocument(text: "Close Set", style: TextStyle(fontSize: 48)), name: "Close Set", in: composition)
        session.addLayer(title)
        session.selectLayers([title.id])
        let model = EffectsBrowserModel(session: session, source: StubPreviews())
        model.player.reduceMotion = { true }
        EffectsBrowserModel.install(model, for: session)
        let suite = "phasma.tests.textworkspace.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let controller = MainWindowController(session: session, frame: NSRect(x: -30_000, y: -30_000, width: 1440, height: 900),
                                              layoutDefaults: UserDefaults(suiteName: suite)!, autosaves: false)
        defer { controller.close() }
        let window = try #require(controller.window)
        window.setFrame(NSRect(x: -30_000, y: -30_000, width: 1440, height: 900), display: false)
        controller.state.choose(.text)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        model.openTextAnimationFolders()
        for _ in 0..<10 { await Bench.pump(window) }
        let list = try #require(model.list)
        list.outline.scrollRowToVisible(0)
        for _ in 0..<3 { await Bench.pump(window) }
        let rows = visibleAnimationRows(list)
        let group = controller.workspace.groups[controller.state.layout.slot(of: .effectsPresets) ?? .rightTop]
        print("TEXT-WORKSPACE window \(window.frame.size), content \(window.contentLayoutRect.size), Effects & Presets group \(group?.frame.size ?? .zero): \(rows.count) animation rows whole")
        #expect(rows.count >= 8, "Effects & Presets shows \(rows.count) animation rows at 1440 × 900")
        #expect(controller.state.layout.slot(of: .effectControls) == .left && controller.state.isVisible(.effectControls))
        // Character is one click away (its tab), and clicking it shows it.
        let character = try #require(controller.state.layout.slot(of: .character))
        controller.state.show(.character)
        #expect(controller.state.isVisible(.character) && controller.state.layout.slot(of: .character) == character)
        #expect(controller.state.isVisible(.effectControls) || character == .left)
    }

    @Test func theDefaultWorkspaceKeepsItsArrangement() {
        let layout = WorkspaceLayout.defaults(for: .standard)
        #expect(layout.slot(of: .effectControls) == .left && layout.slot(of: .effectsPresets) == .rightMiddle && layout.slot(of: .character) == .rightBottom)
    }
}

private final class StubPreviews: EffectPreviewSource, @unchecked Sendable {
    func poster(effect typeID: String, document: TextDocument, size: PixelSize, context: WorkContext) async throws -> VideoFrame {
        throw PhasmaError("No previews in this test.")
    }
    func frame(effect typeID: String, document: TextDocument, at time: MediaTime, size: PixelSize, context: WorkContext) async throws -> VideoFrame {
        throw PhasmaError("No previews in this test.")
    }
}
