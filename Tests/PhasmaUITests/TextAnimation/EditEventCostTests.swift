// OWNER: Interface workstream (U2, Round 5B). What a drag costs the panels that show a text layer with a
// text animation and Energy (AGENTS.md: ≤ 1 ms of main thread per input event; a drag previews through
// `EditorSession.project` on every mouse move). An edit of a property the panels don't show — the
// layer's position, here — must not re-derive Effects & Presets' preview target, rebuild an Effect
// Controls section, re-evaluate a Look, or re-render the Preview panel through the cache's size; the
// edits they do show still reach them (each count is checked moving when it should, so a counter that
// never moves can't pass for a cheap panel). Headless: the session, the observer and the panel models.
import AppKit
import Foundation
import Testing
import PhasmaCore
import PhasmaEngine
@testable import PhasmaUI

@MainActor
@Suite struct EditEventCostTests {
    /// A text layer with a text animation and Energy, selected, beside a solid; the observer and the
    /// Effects & Presets model following the session as the panels do.
    private func scene() throws -> (session: EditorSession, title: UUID, solid: UUID, observer: SessionObserver, browser: EffectsBrowserModel) {
        registerTestEffects()
        let (session, ids) = try makeTextSession(["Close Set"])
        let composition = try #require(session.composition)
        let solid = Layer.solid(name: "Plate", color: .white, size: PixelSize(width: 100, height: 50), in: composition)
        session.addLayer(solid)
        session.selectLayers([ids[0]])
        session.applyEffect(sampleTextEffectID)
        session.applyEffect(energyEffectID)
        session.selectLayers([ids[0]])
        let observer = SessionObserver(session: session)
        observer.refreshAll()
        let browser = EffectsBrowserModel(session: session, source: StubPreviewSource())
        return (session, ids[0], solid.id, observer, browser)
    }

    private struct Counts: Equatable {
        var sectionRebuilds: Int
        var selectionRebuilds: Int
        var lookEvaluations: Int
        var targetRefreshes: Int
    }

    private func counts(_ s: (session: EditorSession, title: UUID, solid: UUID, observer: SessionObserver, browser: EffectsBrowserModel)) -> Counts {
        Counts(sectionRebuilds: s.observer.activity.sectionRebuilds, selectionRebuilds: s.observer.activity.selectionRebuilds,
               lookEvaluations: s.observer.effectControls.lookEvaluations, targetRefreshes: s.browser.targetRefreshes)
    }

    /// A drag of `layer`'s position over `steps` mouse moves, then its commit.
    private func dragPosition(_ session: EditorSession, layer: UUID, steps: Int, commit: Bool = true) throws {
        let base = try #require(session.beginInteractiveEdit())
        let time = session.currentTime
        let start = try #require(base.layer(layer)?.transform.position.value(at: .zero).components)
        for step in 1...steps {
            var moved = base
            moved.setValue(.vec2(Vec2(start[0] + Double(step), start[1])), of: .position, layer: layer, at: time)
            session.previewInteractiveEdit(moved)
        }
        if commit { session.commitInteractiveEdit("Move") }
    }

    @Test func aDragOfAnUnrelatedPropertyRefreshesNothingInTheEffectPanels() throws {
        let s = try scene()
        let sections = s.observer.effectControls.sections
        #expect(sections.contains { $0.kind == .textEffect } && sections.contains { $0.typeID == energyEffectID })
        let before = counts(s)
        // The selected title's own position, dragged: Effect Controls shows none of it.
        try dragPosition(s.session, layer: s.title, steps: 30, commit: false)
        #expect(counts(s) == before, "a drag step of the position did panel work: \(before) → \(counts(s))")
        s.session.commitInteractiveEdit("Move")
        #expect(counts(s) == before, "committing the drag did panel work: \(before) → \(counts(s))")
        // Another layer, dragged and committed.
        try dragPosition(s.session, layer: s.solid, steps: 30)
        #expect(counts(s) == before)
        #expect(s.observer.effectControls.sections == sections)
    }

    @Test func theEditsThePanelsShowStillReachThem() throws {
        let s = try scene()
        let energy = try #require(s.session.composition?.layer(s.title)?.effects.first { $0.typeID == energyEffectID })
        // An Energy value scrubbed: its Look row is worked out again (and only it), no section rebuilt.
        var before = counts(s)
        let path = PropertyPath(["effects", energy.id.uuidString, "coreSize"])
        let base = try #require(s.session.beginInteractiveEdit())
        for step in 1...5 {
            var changed = base
            changed.setValue(.number(Double(3 + step)), of: path, layer: s.title, at: s.session.currentTime)
            s.session.previewInteractiveEdit(changed)
        }
        s.session.commitInteractiveEdit("Change Core Size")
        #expect(s.observer.effectControls.lookEvaluations > before.lookEvaluations)
        #expect(s.observer.activity.sectionRebuilds == before.sectionRebuilds)
        #expect(s.observer.effectControls.cell(path).value == .number(8))
        #expect(s.browser.targetRefreshes == before.targetRefreshes)
        // New words: Effects & Presets previews on them.
        before = counts(s)
        var document = try #require(textData(s.session, s.title)?.sourceText.base.text)
        document.text = "Open Set"
        s.session.editComposition("Edit Text") { $0.setValue(.text(document), of: .sourceText, layer: s.title, at: .zero) }
        #expect(s.browser.targetRefreshes == before.targetRefreshes + 1)
        #expect(s.browser.player.document.text == "Open Set")
        // A renamed layer: the previews' label follows.
        s.session.editComposition("Rename") { $0.updateLayer(s.title) { $0.name = "Opening" } }
        #expect(s.browser.previewLayerName == "Opening")
        // A layer added: the sections are worked out again.
        before = counts(s)
        s.session.applyEffect("channel.invert")
        #expect(s.observer.activity.sectionRebuilds > before.sectionRebuilds)
    }

    @Test func theCacheSizeIsReadOncePerBurstNotPerFrame() throws {
        let s = try scene()
        let extras = s.session.extras
        extras.performPendingCacheReading()
        // Many engine reports in a row (one per frame cached while dragging) leave one read due, taken
        // once (the Preview panel and the statistics readout follow the figure it sets).
        for _ in 0..<50 { extras.scheduleCacheReading() }
        #expect(extras.cacheReadingPending)
        extras.performPendingCacheReading()
        #expect(!extras.cacheReadingPending)
        // The next burst schedules the next read.
        extras.scheduleCacheReading()
        #expect(extras.cacheReadingPending)
        extras.performPendingCacheReading()
    }
}

/// Previews that never arrive (the tests count refreshes, not pictures).
private final class StubPreviewSource: EffectPreviewSource, @unchecked Sendable {
    func poster(effect typeID: String, document: TextDocument, size: PixelSize, context: WorkContext) async throws -> VideoFrame {
        throw PhasmaError("No previews in this test.")
    }
    func frame(effect typeID: String, document: TextDocument, at time: MediaTime, size: PixelSize, context: WorkContext) async throws -> VideoFrame {
        throw PhasmaError("No previews in this test.")
    }
}
