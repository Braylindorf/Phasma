// OWNER: Interface workstream (U1, Round 5B). Effects & Presets headless: what it lists (text
// animations by family in the library's order, in a category like any other; Energy's row previews
// over text or shapes), search, applying (one undo step, the layer stays selected, Effect Controls
// comes forward, a text animation without a text layer is refused with the reason and New Text
// Layer), and the moving previews: 30 fps after a prebuffer, paced by a clock, a late frame held
// rather than skipped, one at a time, stopped by everything the brief lists, posters only under
// Reduce Motion, a quiet placeholder when the engine can't preview, nothing rendered off screen.
import AppKit
import Foundation
import Testing
import PhasmaCore
import PhasmaEngine
@testable import PhasmaUI

private func textDescriptor(_ id: String, _ name: String, family: String?, summary: String = "") -> EffectDescriptor {
    EffectDescriptor(id: id, name: name, category: TextEffects.category, kind: .text, parameters: [.number("duration", "Duration", default: 0.6)],
                     group: family, summary: summary)
}

@MainActor
@Suite struct EffectsBrowserTreeTests {
    let catalog: [EffectDescriptor] = [
        EffectDescriptor(id: "blur.test", name: "Gaussian Blur", category: "Blur & Sharpen", parameters: []),
        textDescriptor("t.rise", "Rise", family: "Entrances", summary: "Words rise into place."),
        textDescriptor("t.drop", "Drop", family: "Exits", summary: "Letters fall away."),
        textDescriptor("t.fade", "Soft Fade", family: "Entrances", summary: "A gentle reveal."),
        energyDescriptor,
        EffectDescriptor(id: "noise.test", name: "Fractal Noise", category: "Noise & Grain", parameters: []),
    ]

    @Test func textAnimationsAreACategoryWithTheirFamiliesInTheLibrarysOrder() throws {
        let nodes = EffectsBrowserTree.build(query: "", descriptors: catalog, presets: [], recent: ["blur.test"], pathLayerSelected: false)
        #expect(nodes.map(\.title) == ["Animation Presets", "Recently Used", "Text Animations", "Blur & Sharpen", "Generate", "Noise & Grain"])
        let text = try #require(nodes.first { $0.title == "Text Animations" })
        #expect(text.children?.map(\.title) == ["Entrances", "Exits"])
        #expect(text.children?.first?.children?.map(\.title) == ["Rise", "Soft Fade"]) // library order, not alphabetical
        #expect(text.leafCount == 3)
        let rise = try #require(EffectsBrowserTree.flattened(nodes).first { $0.effectID == "t.rise" })
        #expect(rise.previews && rise.summary == "Words rise into place.")
        // Ids are unique although an effect can show twice (Recently Used and its category).
        let ids = EffectsBrowserTree.flattened(nodes).map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func energyPreviewsOnlyOverTextOrShapes() throws {
        func energyRow(_ paths: Bool) throws -> EffectsBrowserNode {
            try #require(EffectsBrowserTree.flattened(EffectsBrowserTree.build(query: "", descriptors: catalog, presets: [], recent: [], pathLayerSelected: paths))
                .first { $0.effectID == energyEffectID })
        }
        #expect(try energyRow(true).previews)
        #expect(try !energyRow(false).previews)
        #expect(try energyRow(true).detail == "Generate")
    }

    @Test func searchFindsByNameFamilySummaryAndCategory() {
        func found(_ query: String) -> [String] {
            EffectsBrowserTree.flattened(EffectsBrowserTree.build(query: query, descriptors: catalog, presets: [(UUID(), "My Bounce")], recent: [], pathLayerSelected: false))
                .compactMap { node in node.effectID ?? (node.kind == .folder ? nil : node.title) }
        }
        #expect(found("soft") == ["t.fade"])
        #expect(found("EXITS") == ["t.drop"]) // the family, any case
        #expect(found("gentle reveal") == ["t.fade"]) // the summary, every word
        #expect(Set(found("entrances")) == ["t.rise", "t.fade"])
        #expect(found("blur") == ["blur.test"])
        #expect(found("bounce") == ["My Bounce"])
        #expect(found("zzqx").isEmpty)
        // While searching, Recently Used is left out (its rows are in their categories).
        let nodes = EffectsBrowserTree.build(query: "blur", descriptors: catalog, presets: [], recent: ["blur.test"], pathLayerSelected: false)
        #expect(!nodes.contains { $0.title == "Recently Used" })
    }

    @Test func theRealCatalogListsTheSampleUnderItsFamily() throws {
        registerTestEffects()
        let nodes = EffectsBrowserTree.build(query: "", descriptors: EffectCatalog.all, presets: [], recent: [], pathLayerSelected: true)
        let text = try #require(nodes.first { $0.title == TextEffects.category })
        let sample = try #require(EffectCatalog.descriptor(for: sampleTextEffectID))
        let family = try #require(text.children?.first { $0.title == sample.group })
        #expect(family.children?.contains { $0.effectID == sampleTextEffectID && $0.previews } == true)
        // The Effect menu has the same folders.
        let menu = MainMenu.effectMenu()
        let submenu = menu.items.first { $0.title == TextEffects.category }?.submenu
        #expect(submenu?.items.first { $0.title == sample.group }?.submenu?.items.contains { $0.title == sample.name } == true)
    }
}

@MainActor
@Suite struct EffectsBrowserApplyTests {
    func workspace() -> WorkspaceState {
        WorkspaceState(defaults: UserDefaults(suiteName: "phasma.tests.effects.\(UUID().uuidString)")!)
    }

    @Test func applyingIsOneUndoStepAndBringsEffectControlsForward() async throws {
        registerTestEffects()
        let (session, ids) = try makeTextSession(["Title"])
        session.selectLayers(ids)
        let state = workspace()
        state.follow(session)
        state.focusedPanel = .effectsPresets
        #expect(state.layout.shown(in: .left) == .project) // the Standard workspace shows Project first
        let model = EffectsBrowserModel(session: session, source: StandInEffectSource())
        let before = session.project
        #expect(model.apply(effect: sampleTextEffectID))
        let layer = try #require(session.composition?.layer(ids[0]))
        let effect = try #require(layer.effects.first)
        #expect(effect.typeID == sampleTextEffectID && layer.effects.count == 1)
        #expect(session.undoName == "Apply Baseline Rise")
        // The layer stays selected, the new effect too.
        #expect(session.selection.layerIDs == Set(ids) && session.selection.effectIDs == [effect.id])
        // Effect Controls comes forward (on the next turn), and the keyboard stays where it was.
        #expect(await waitUntil { state.layout.shown(in: .left) == .effectControls })
        #expect(state.focusedPanel == .effectsPresets)
        session.undo()
        #expect(session.project == before)
    }

    @Test func aTextAnimationNeedsATextLayerAndOffersOne() async throws {
        registerTestEffects()
        let session = try makeSession(layers: 1)
        let solid = try #require(session.composition?.layers.first?.id)
        session.selectLayers([solid])
        let model = EffectsBrowserModel(session: session, source: StandInEffectSource())
        let before = session.project
        #expect(!model.apply(effect: sampleTextEffectID))
        #expect(session.project == before)
        #expect(session.statusMessage == "Text animations need a text layer.")
        #expect(model.notice == EffectsBrowserModel.Notice(message: "Text animations need a text layer.", effectID: sampleTextEffectID))
        // A drop on the layer in the timeline or the viewer is refused the same way.
        session.statusMessage = nil
        #expect(session.applyEffect(sampleTextEffectID, to: [solid]).isEmpty && session.statusMessage == "Text animations need a text layer.")
        #expect(session.project == before)
        // New Text Layer: a text layer, selected, with the animation on it.
        model.newTextLayerAndApply()
        let text = try #require(session.composition?.layers.first { $0.source.text != nil })
        #expect(text.effects.map(\.typeID) == [sampleTextEffectID])
        #expect(session.selection.layerIDs == [text.id] && model.notice == nil)
    }

    @Test func aMixedSelectionAnimatesOnlyItsTextLayers() throws {
        registerTestEffects()
        let (session, ids) = try makeTextSession(["Title"])
        let composition = try #require(session.composition)
        let solid = Layer.solid(name: "Plate", color: .white, size: PixelSize(width: 100, height: 50), in: composition)
        session.addLayer(solid)
        session.selectLayers(ids + [solid.id])
        #expect(session.applyEffectProblem(sampleTextEffectID) == nil)
        #expect(session.applyEffect(sampleTextEffectID).count == 1)
        #expect(session.composition?.layer(ids[0])?.effects.count == 1 && session.composition?.layer(solid.id)?.effects.isEmpty == true)
        // A picture effect still goes on both.
        #expect(session.applyEffect("channel.invert").count == 2)
    }
}

@MainActor
@Suite struct EffectPreviewPlayerTests {
    func player(_ source: StandInEffectSource = StandInEffectSource()) -> (EffectPreviewPlayer, ManualClock) {
        let player = EffectPreviewPlayer(source: source)
        let clock = ManualClock()
        player.clockOverride = { clock }
        player.reduceMotion = { false }
        return (player, clock)
    }

    /// Steps the clock one 60 Hz refresh at a time, waiting before each for the frame it makes due.
    func playThrough(_ player: EffectPreviewPlayer, _ clock: ManualClock, from start: CFTimeInterval = 100) async -> Bool {
        let refresh = 1.0 / 60
        var t = start
        for _ in 0..<(EffectPreviewPlayer.frameCount * 2 + 4) {
            guard player.isPlaying else { return true }
            let due = Int(((t - start) * 30 + 1e-6).rounded(.down))
            if due < EffectPreviewPlayer.frameCount, !(await waitUntil { player.isBuffered(due) || player.shownIndex >= due || !player.isPlaying }) { return false }
            clock.advance(to: t)
            t += refresh
        }
        return !player.isPlaying
    }

    @Test func aPreviewStartsAfterItsPrebufferAndShowsEveryFrameOnce() async throws {
        let source = StandInEffectSource()
        let (player, clock) = player(source)
        let surface = RecordingPreviewSurface(sampleTextEffectID)
        player.register(surface)
        #expect(await waitUntil { surface.shown.contains { $0 != nil } })
        #expect(source.posterCount == 1)
        player.play(sampleTextEffectID)
        #expect(player.playingID == sampleTextEffectID && surface.playing)
        // Nothing moves until the first frames are rendered.
        #expect(await waitUntil { player.clockStarted })
        for i in 0..<Theme.EffectsBrowser.prebufferFrames { #expect(player.isBuffered(i), "frame \(i) buffered before the clock starts") }
        #expect(player.shownIndex == -1)
        var ended: EffectPreviewStatistics?
        player.onPlaybackEnded = { _, stats in ended = stats }
        #expect(await playThrough(player, clock))
        let stats = try #require(ended)
        #expect(stats.framesDue == 60 && stats.framesPresented == 60, "\(stats)") // two seconds at 30 fps
        #expect(stats.framesSkipped == 0 && stats.stalls == 0, "\(stats)")
        #expect(!surface.playing && !clock.isRunning)
        // Back on its poster.
        #expect(surface.shown.last??.time == .zero)
        // Each preview frame was shown on exactly two 60 Hz refreshes' worth of ticks: one show per frame.
        #expect(surface.shown.compactMap { $0 }.filter { $0.time > .zero }.count == 59)
    }

    @Test func aLateFrameHoldsThePictureInsteadOfSkipping() async throws {
        let source = StandInEffectSource()
        source.hold(10)
        let (player, clock) = player(source)
        let surface = RecordingPreviewSurface(sampleTextEffectID)
        player.register(surface)
        player.play(sampleTextEffectID)
        #expect(await waitUntil { player.clockStarted && player.isBuffered(9) })
        // Run the clock past frame 10's time while it is held back.
        var t: CFTimeInterval = 50
        for _ in 0..<40 {
            clock.advance(to: t)
            t += 1.0 / 60
            if player.shownIndex < 9 { _ = await waitUntil { player.isBuffered(player.shownIndex + 1) } }
        }
        #expect(player.shownIndex == 9)
        #expect(player.statistics.stalls > 0 && player.statistics.framesSkipped == 0)
        source.release()
        #expect(await waitUntil { player.isBuffered(10) })
        clock.advance(to: t)
        #expect(player.shownIndex == 10) // the next refresh shows it: the preview resumes, it doesn't jump
        player.stop()
        #expect(player.statistics.framesSkipped == 0)
    }

    @Test func oneAtATimeAndEveryListedEventStopsIt() async throws {
        let (session, ids) = try makeTextSession(["Title", "Caption"])
        session.selectLayers([ids[0]])
        let source = StandInEffectSource()
        source.hold(Theme.EffectsBrowser.prebufferFrames + 2) // certain to still be playing when stopped
        let model = EffectsBrowserModel(session: session, source: source)
        let project = session.project
        model.player.clockOverride = { ManualClock() }
        model.player.reduceMotion = { false }
        defer { source.release() }
        let a = RecordingPreviewSurface("other.effect"), b = RecordingPreviewSurface(sampleTextEffectID)
        model.player.register(a)
        model.player.register(b)
        // One at a time.
        model.player.play("other.effect")
        model.player.play(sampleTextEffectID)
        #expect(model.player.playingID == sampleTextEffectID && b.playing && !a.playing)
        // The layer selection changing stops it (on the next turn, as the selection is observed).
        session.selectLayers([ids[1]])
        #expect(await waitUntil { !b.playing })
        #expect(model.previewLayerName == "Caption" && model.player.document.text == "Caption")
        // The main transport starting stops it.
        model.player.play(sampleTextEffectID)
        #expect(b.playing)
        session.togglePlayback()
        #expect(await waitUntil { !b.playing })
        session.stopPlayback()
        // The row leaving the screen stops it.
        model.player.play(sampleTextEffectID)
        model.player.unregister(b)
        #expect(model.player.playingID == nil)
        model.player.register(b)
        // The pointer leaving the row stops it.
        model.player.play(sampleTextEffectID)
        model.player.hoverEnded(sampleTextEffectID)
        #expect(model.player.playingID == nil && !b.playing)
        // The panel going away lets every frame go.
        model.player.play(sampleTextEffectID)
        model.panelDisappeared()
        #expect(model.player.playingID == nil && model.player.pendingPosterCount == 0)
        // Previewing changed nothing in the project.
        #expect(session.project == project)
    }

    @Test func reduceMotionKeepsPostersStill() async throws {
        let source = StandInEffectSource()
        let (player, _) = player(source)
        player.reduceMotion = { true }
        let surface = RecordingPreviewSurface(sampleTextEffectID)
        player.register(surface)
        #expect(await waitUntil { surface.shown.contains { $0 != nil } })
        player.play(sampleTextEffectID)
        player.hoverBegan(sampleTextEffectID)
        #expect(!player.isPlaying && source.frameCount == 0)
    }

    @Test func withoutEnginePreviewsARowShowsAQuietPlaceholder() async throws {
        let source = StandInEffectSource(fails: true)
        let (player, _) = player(source)
        let surface = RecordingPreviewSurface(sampleTextEffectID)
        player.register(surface)
        #expect(await waitUntil { !surface.shown.isEmpty && player.pendingPosterCount == 0 })
        #expect(surface.shown.allSatisfy { $0 == nil } && player.isUnavailable(sampleTextEffectID))
        player.play(sampleTextEffectID)
        #expect(!player.isPlaying && source.frameCount == 0)
        // The real engine's stubs throw the same way: a placeholder, never an error.
        let session = try makeSession()
        let real = EffectPreviewPlayer(source: session.textAudition)
        let other = RecordingPreviewSurface(sampleTextEffectID)
        real.register(other)
        #expect(await waitUntil { !other.shown.isEmpty && real.pendingPosterCount == 0 })
        #expect(real.isUnavailable(sampleTextEffectID) || real.hasPoster(sampleTextEffectID))
    }

    @Test func nothingRendersUntilARowIsOnScreen() throws {
        let source = StandInEffectSource()
        let (player, _) = player(source)
        let hidden = RecordingPreviewSurface(sampleTextEffectID)
        hidden.wantsPoster = false
        player.register(hidden)
        #expect(source.posterCount == 0 && source.frameCount == 0 && !player.isPlaying)
    }

    @Test func previewsFollowTheDisplaysPixels() {
        #expect(Theme.EffectsBrowser.posterPixels(scale: 2) == PixelSize(width: 176, height: 88))
        #expect(Theme.EffectsBrowser.posterPixels(scale: 1) == PixelSize(width: 88, height: 44))
        #expect(TextRecipeAudition.effectFrameRate == FrameRate(30))
    }
}
