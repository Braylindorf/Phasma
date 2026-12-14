// OWNER: Interface workstream (U1, Round 5B). Measurements with Effects & Presets open on the real
// engine (AGENTS.md: ≤ 1 ms of main thread per input event, 0% CPU idle; the brief: previews at 30 fps
// with no frame dropped): the Text workspace at 1440 × 900 offscreen, Text Animations open with 36
// animation rows (the sample's descriptor registered under 36 ids, as the library will be), then
// (1) scrolling the list one step per 120 Hz event while posters arrive and again once they are held,
// (2) previews played through on the engine, counting frames presented against frames due, the first
// while the list scrolls, (3) three seconds of idle. Uses the Bench's pacing and idle sampler. Prints
// "EFFECTS-BENCH …" lines.
//
// Opt-in (it takes several seconds and means something only in release):
//   PHASMA_EFFECTS_BENCH=1 timeout 1700 swift test -c release -Xswiftc -enable-testing -j 2 --filter EffectsBrowserBenchTests
import AppKit
import Foundation
import Testing
import PhasmaCore
import PhasmaEngine
@testable import PhasmaUI

@MainActor
@Suite(.serialized) struct EffectsBrowserBenchTests {
    nonisolated static let enabled = ProcessInfo.processInfo.environment["PHASMA_EFFECTS_BENCH"] != nil

    @Test(.enabled(if: enabled)) func listOpenScrollPreviewsAndIdle() async throws {
        #if DEBUG
        print("EFFECTS-BENCH note: this is a debug build; the numbers below are many times release's")
        #endif
        registerTestEffects()
        let sample = try #require(EffectCatalog.descriptor(for: sampleTextEffectID))
        let families = ["Entrances", "Exits", "Emphasis", "Loops", "Focus", "Mechanical"]
        EffectCatalog.register((0..<36).map { i in
            var d = sample
            d.id = "bench.text.\(i)"
            d.name = "\(families[i % 6]) \(i / 6 + 1)"
            d.group = families[i % 6]
            return d
        })
        let session = try makeSession()
        session.addComposition(Composition(name: "Titles", size: .hd1080, duration: MediaTime(seconds: 4)))
        let composition = try #require(session.composition)
        var style = TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 140)
        style.fillColor = .white
        let layer = Layer.text(TextDocument(text: "Northern Lights", style: style), name: "Northern Lights", in: composition)
        session.addLayer(layer)
        session.selectLayers([layer.id])
        // The engine draws previews of the sample under every id (the bench ids have no animation of their own).
        let engine = EnginePreviewSource(compositor: session.services.compositor)
        let model = EffectsBrowserModel(session: session, source: SampleUnderEveryID(engine))
        model.player.clockOverride = { TimerClock() } // the window is on no display
        model.player.reduceMotion = { false }
        EffectsBrowserModel.install(model, for: session)
        let suite = "phasma.tests.effects.bench.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let controller = MainWindowController(session: session, frame: NSRect(x: -30_000, y: -30_000, width: 1440, height: 900), showsToolbar: false,
                                              layoutDefaults: UserDefaults(suiteName: suite)!, autosaves: false)
        defer { controller.close() }
        let window = try #require(controller.window)
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        controller.state.choose(.text)
        model.openTextAnimationFolders()
        for _ in 0..<20 { await Bench.pump(window) }
        let list = try #require(model.list)
        let scrollView: NSScrollView = list
        var maxY: CGFloat { max((scrollView.documentView?.bounds.height ?? 0) - scrollView.contentView.bounds.height, 0) }
        func scroll(to y: CGFloat) {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: min(max(y, 0), maxY)))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        let step: CGFloat = 12
        func pass() async -> (Double, Int) {
            var y: CGFloat = 0, down = true
            let events = Int((maxY * 2 / step).rounded(.up)) + 20
            return await Bench.paced(window, events: events) { _ in
                y += down ? step : -step
                if y >= maxY { down = false } else if y <= 0 { down = true }
                scroll(to: y)
            }
        }
        scroll(to: 0)
        let first = await pass()
        // Every row seen with its poster.
        for target in stride(from: CGFloat(0), through: maxY + 200, by: 200) {
            scroll(to: target)
            _ = await waitUntil(seconds: 10) { model.player.pendingPosterCount == 0 }
        }
        scroll(to: 0)
        // The loop's own cost (layout and display passes with nothing changing), as the Bench subtracts it.
        let (idleLoop, idleEvents) = await Bench.paced(window, events: 240) { _ in }
        let baseline = idleLoop / Double(idleEvents)
        // PHASMA_EFFECTS_BENCH_SAMPLE=<file>: a long scroll first, for a profiler to sample; the file
        // exists while it runs.
        if let marker = ProcessInfo.processInfo.environment["PHASMA_EFFECTS_BENCH_SAMPLE"] {
            FileManager.default.createFile(atPath: marker, contents: Data())
            for _ in 0..<6 { _ = await pass() }
            try? FileManager.default.removeItem(atPath: marker)
        }
        BenchProbe.reset()
        BenchProbe.isEnabled = true
        let second = await pass()
        BenchProbe.isEnabled = false
        for line in Bench.breakdown(events: second.1, top: 8) { print("EFFECTS-BENCH   scroll \(line)") }
        print(String(format: "EFFECTS-BENCH loop's own cost per event: %.3f ms; scroll beyond it: %.3f ms (posters held)", baseline * 1000,
                     max(second.0 / Double(second.1) - baseline, 0) * 1000))
        print(String(format: "EFFECTS-BENCH list scroll, main thread per event: %.3f ms while posters arrive (%d events), %.3f ms with posters held (%d events); list height %.0f pt, preview %d×%d px",
                     first.0 / Double(first.1) * 1000, first.1, second.0 / Double(second.1) * 1000, second.1, maxY,
                     model.player.size.width, model.player.size.height))

        // Reference: the same list scrolled with plain rows only (the text folders closed, three
        // effect categories open), so the preview rows' own share is visible.
        let previewFolders = model.expanded
        model.expanded = ["folder:Blur & Sharpen", "folder:Color Correction", "folder:Distort", "folder:Generate", "folder:Stylize"]
        list.outline.collapseItem(nil, collapseChildren: true)
        list.applyExpansion()
        for _ in 0..<5 { await Bench.pump(window) }
        scroll(to: 0)
        let plain = await pass()
        print(String(format: "EFFECTS-BENCH reference, plain rows only: %.3f ms per event (%d events, list height %.0f pt)",
                     plain.0 / Double(plain.1) * 1000, plain.1, maxY))
        list.outline.collapseItem(nil, collapseChildren: true)
        model.expanded = previewFolders
        list.applyExpansion()
        for _ in 0..<5 { await Bench.pump(window) }

        // (2) Previews on the engine: presented against due, the first while the list scrolls.
        func playThrough(_ id: String, scrolling: Bool) async -> EffectPreviewStatistics? {
            var result: EffectPreviewStatistics?
            model.player.onPlaybackEnded = { _, stats in result = stats }
            model.player.play(id)
            var y: CGFloat = 0
            let deadline = Date().addingTimeInterval(15)
            while result == nil, Date() < deadline {
                if scrolling { y = y >= 120 ? 0 : y + 4; scroll(to: y) }
                await Bench.pump(window)
            }
            return result
        }
        scroll(to: 0)
        let ids = ["bench.text.0", "bench.text.6", "bench.text.12"]
        for (index, id) in ids.enumerated() {
            guard let stats = await playThrough(id, scrolling: index == 0) else {
                Issue.record("the preview of \(id) didn't finish")
                continue
            }
            print(String(format: "EFFECTS-BENCH preview %@%@: %d of %d frames presented, %d skipped, %d stalls, onset %.0f ms",
                         id, index == 0 ? " (list scrolling)" : "", stats.framesPresented, stats.framesDue, stats.framesSkipped, stats.stalls,
                         Double(stats.onset.components.attoseconds) / 1e15 + Double(stats.onset.components.seconds) * 1000))
            #expect(stats.framesPresented + stats.framesSkipped == stats.framesDue)
        }

        // (3) Idle with the panel open: nothing playing.
        for _ in 0..<20 { await Bench.pump(window) }
        let settle = await Bench.waitUntilEngineSettles(session)
        let idle = await IdleSample.take(seconds: 3)
        print(String(format: "EFFECTS-BENCH idle with Effects & Presets open (3 s after %.2f s settling): process %.2f%% of a core, main thread %.2f%%, GPU command buffers %d, main run loop wakeups %d, preview playing: %@",
                     settle, idle.processCPU / idle.wall * 100, idle.mainCPU / idle.wall * 100, idle.activity.submissions, idle.mainWakeups,
                     model.player.isPlaying ? "yes" : "no"))
        #expect(!model.player.isPlaying && idle.activity.submissions == 0)
    }
}

/// The engine's preview of the sample text animation, whatever id is asked for.
final class SampleUnderEveryID: EffectPreviewSource, @unchecked Sendable {
    let engine: EnginePreviewSource
    init(_ engine: EnginePreviewSource) { self.engine = engine }
    func poster(effect typeID: String, document: TextDocument, size: PixelSize, context: WorkContext) async throws -> VideoFrame {
        try await engine.poster(effect: sampleTextEffectID, document: document, size: size, context: context)
    }
    func frame(effect typeID: String, document: TextDocument, at time: MediaTime, size: PixelSize, context: WorkContext) async throws -> VideoFrame {
        try await engine.frame(effect: sampleTextEffectID, document: document, at: time, size: size, context: context)
    }
}
