// OWNER: Interface workstream (U2, Round 5B). Idle with the Text workspace showing a text layer that has a
// text animation and Energy, in Effects & Presets and Effect Controls both (AGENTS.md: idle is 0% CPU and
// no GPU work): once the engine settles, three seconds with nothing changing must submit no command
// buffer, wake the main run loop no more than the test process does by itself, and build no timeline frame; Effects & Presets'
// target and Effect Controls' sections are not worked out again. Uses the Bench's settling and idle
// sampler. Prints "IDLE-BENCH …".
//
// Opt-in (it takes several seconds and wants a quiet machine; meaningful in release):
//   PHASMA_EFFECTS_BENCH=1 timeout 1700 swift test -c release -Xswiftc -enable-testing -j 2 --filter IdleWithTextEffectsBenchTests
import AppKit
import Foundation
import Testing
import PhasmaCore
import PhasmaEngine
@testable import PhasmaUI

@MainActor
@Suite(.serialized) struct IdleWithTextEffectsBenchTests {
    nonisolated static let enabled = ProcessInfo.processInfo.environment["PHASMA_EFFECTS_BENCH"] != nil

    @Test(.enabled(if: enabled)) func nothingHappensWhileNothingChanges() async throws {
        registerTestEffects()
        let session = try makeSession()
        session.addComposition(Composition(name: "Titles", size: .hd1080, duration: MediaTime(seconds: 4)))
        let composition = try #require(session.composition)
        var style = TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 140)
        style.fillColor = .white
        let layer = Layer.text(TextDocument(text: "Close Set", style: style), name: "Close Set", in: composition)
        session.addLayer(layer)
        session.selectLayers([layer.id])
        let model = EffectsBrowserModel(session: session, source: EnginePreviewSource(compositor: session.services.compositor))
        model.player.clockOverride = { TimerClock() } // the window is on no display
        model.player.reduceMotion = { false }
        EffectsBrowserModel.install(model, for: session)
        let suite = "phasma.tests.idle.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let controller = MainWindowController(session: session, frame: NSRect(x: -30_000, y: -30_000, width: 1440, height: 900), showsToolbar: false,
                                              layoutDefaults: UserDefaults(suiteName: suite)!, autosaves: false)
        defer { controller.close() }
        let window = try #require(controller.window)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        controller.state.choose(.text)
        model.openTextAnimationFolders()
        _ = model.apply(effect: sampleTextEffectID)
        session.applyEffect(energyEffectID)
        session.selectLayers([layer.id])
        for _ in 0..<20 { await Bench.pump(window) }
        #expect(controller.state.isVisible(.effectsPresets) && controller.state.isVisible(.effectControls))
        let sections = controller.workspace.observer.effectControls.sections
        #expect(sections.contains { $0.kind == .textEffect } && sections.contains { $0.typeID == energyEffectID })
        // Posters made, nothing playing; then the engine's own work done.
        _ = await waitUntil(seconds: 20) { model.player.pendingPosterCount == 0 }
        for _ in 0..<20 { await Bench.pump(window) }
        var settle = await Bench.waitUntilEngineSettles(session)
        // The cache's size is read once, half a second after the engine's last report (it coalesces a
        // drag's reports): that read is the tail of the last change, not idle work.
        let tail = Date()
        _ = await waitUntil(seconds: 5) { !session.extras.cacheReadingPending }
        settle += Date().timeIntervalSince(tail)
        let observer = controller.workspace.observer
        let before = (observer.activity.sectionRebuilds, observer.activity.changes, model.targetRefreshes,
                      controller.workspace.timeline.activity.timeFramesDrawn, controller.workspace.timeline.activity.outlineFramesDrawn)
        let idle = await IdleSample.take(seconds: 3)
        let after = (observer.activity.sectionRebuilds, observer.activity.changes, model.targetRefreshes,
                     controller.workspace.timeline.activity.timeFramesDrawn, controller.workspace.timeline.activity.outlineFramesDrawn)
        print(String(format: "IDLE-BENCH text animation + Energy shown in Effects & Presets and Effect Controls (3 s after %.2f s settling): process %.3f%% of a core, main thread %.3f%%, GPU command buffers %d, main run loop wakeups %d, preview playing: %@",
                     settle, idle.processCPU / idle.wall * 100, idle.mainCPU / idle.wall * 100, idle.activity.submissions, idle.mainWakeups,
                     model.player.isPlaying ? "yes" : "no"))
        print("IDLE-BENCH during idle: section rebuilds \(after.0 - before.0), session changes \(after.1 - before.1), preview target refreshes \(after.2 - before.2), timeline frames \(after.3 - before.3) + \(after.4 - before.4)")
        #expect(!model.player.isPlaying)
        #expect(idle.activity.submissions == 0)
        // The test process's own run loop wakes once in a sample (measured: the same sample with neither
        // panel on screen, the Minimal workspace, wakes once too); the app's shell bench measures 0.
        #expect(idle.mainWakeups <= 1)
        #expect(after == before)
    }
}
