// OWNER: lead. The self-test's Round 5 tour, in the live window with the real engine.
// Round 5B: text animations are effects. A text layer is selected; Effects & Presets shows the Text
// Animations rows with posters drawn by the engine on the layer's own words; a preview plays every
// frame without touching the project; applying is one undo step and brings Effect Controls forward;
// then the owner's reported shape — a 60 fps composition, a moving layer under an animated title,
// motion blur on for both — is played with Space and must show its frames. Posters and the played
// picture are written beside the log as PNGs, to be looked at.
import AppKit
import PhasmaCore
import PhasmaEngine

extension SelfTest {
    static func textAnimations(_ controller: MainWindowController, log: Log, dir: URL) async {
        guard let window = controller.window else { return }
        let session = controller.session
        let rate = FrameRate.fps60
        session.addComposition(Composition(name: "Self Test Text", size: .hd1080, frameRate: rate, duration: MediaTime(seconds: 4)))
        // Something moving under the title, as in the owner's project.
        if var plate = session.composition.map({ Layer.solid(name: "Plate", color: RGBAColor(red: 0.1, green: 0.25, blue: 0.5), size: PixelSize(width: 1200, height: 700), in: $0) }) {
            plate.transform.position = AnimatedProperty(.vec2(Vec2(960, 540)), keyframes: [
                Keyframe(time: .zero, value: .vec2(Vec2(860, 540))), Keyframe(time: MediaTime(seconds: 2), value: .vec2(Vec2(1060, 540))),
            ], isSpatial: true)
            plate.switches.hasMotionBlur = true
            session.addLayer(plate)
        }
        guard let layerID = session.newTextLayer("hello i'm the\namerican nightmare") else {
            log.check("text animations: a text layer to animate", false, "no text layer was made")
            return
        }
        session.selection.layerIDs = [layerID]
        controller.state.show(.effectsPresets)
        await settle(window, 10)
        let model = EffectsBrowserModel.shared(for: session)
        model.openTextAnimationFolders()
        func posters() -> [EffectPosterView] {
            var found: [EffectPosterView] = []
            func visit(_ view: NSView) {
                if let poster = view as? EffectPosterView, !poster.visibleRect.isEmpty { found.append(poster) }
                view.subviews.forEach(visit)
            }
            if let root = window.contentView { visit(root) }
            return found
        }
        await waitFor(seconds: 5) { !posters().isEmpty }
        log.check("text animations: Effects & Presets lists them with previews", !posters().isEmpty)
        await waitFor(seconds: 30) { !posters().isEmpty && posters().allSatisfy(\.hasPoster) }
        let shown = posters()
        log.check("text animations: every row on screen has a poster from the engine", !shown.isEmpty && shown.allSatisfy(\.hasPoster),
                  "\(shown.filter(\.hasPoster).count) of \(shown.count)")
        for poster in shown.prefix(8) {
            if let image = poster.snapshotImage(scale: 2) { write(image, to: dir.appending(path: "row-\(poster.effectID).png")) }
        }

        // A preview plays every frame and changes nothing in the project.
        let before = session.project, time = session.currentTime
        let first = shown.first(where: { TextEffects.definition(for: $0.effectID) != nil })?.effectID ?? "text.entrance.baselineRise"
        model.player.play(first)
        await waitFor(seconds: 5) { model.player.statistics.framesPresented > 12 }
        if let image = posters().first(where: { $0.effectID == first })?.snapshotImage(scale: 2) {
            write(image, to: dir.appending(path: "row-playing-\(first).png"))
        }
        await waitFor(seconds: 10) { !model.player.isPlaying }
        let preview = model.player.statistics
        log.write("NOTE effect preview (\(first)): presented \(preview.framesPresented) of \(preview.framesDue) frames")
        log.check("text animations: a preview shows every frame", preview.framesDue > 0 && preview.framesPresented == preview.framesDue,
                  "\(preview.framesPresented) of \(preview.framesDue)")
        log.check("text animations: previewing leaves the project and playhead alone", session.project == before && session.currentTime == time)

        // Applying is one step, is an effect on the layer, and one undo takes it back.
        let effects = { session.composition?.layer(layerID)?.effects.count ?? -1 }
        let applied = model.apply(effect: first)
        await settle(window)
        log.check("text animations: applying adds the animation as an effect", applied && effects() == 1, "effects \(effects())")
        session.undo()
        await settle(window)
        log.check("text animations: one undo removes it", effects() == 0, "effects \(effects())")

        // The owner's shape: the animation applied, motion blur on for both layers, played with Space.
        _ = model.apply(effect: "text.focus.blurIn")
        _ = session.editComposition("Motion Blur") { comp in
            for i in comp.layers.indices { comp.layers[i].switches.hasMotionBlur = true }
        }
        model.panelDisappeared()
        controller.state.show(.timeline)
        await settle(window, 10)
        await playAndMeasureText(controller, log: log, dir: dir)
    }

    private static func playAndMeasureText(_ controller: MainWindowController, log: Log, dir: URL) async {
        guard let window = controller.window, let composition = controller.session.composition else { return }
        let session = controller.session
        let viewer = controller.workspace.viewerPanel.viewer.viewer
        session.goTo(.zero)
        await settle(window, 10)
        let visible = window.occlusionState.contains(.visible)
        let presentedBefore = viewer.presentedFrameCount
        monitoredKey(window, " ", keyCode: 49)
        let started = CACurrentMediaTime()
        let seconds = 3.0
        while CACurrentMediaTime() - started < seconds { try? await Task.sleep(for: .milliseconds(100)) }
        let statistics = session.preview.playbackStatistics
        let elapsed = CACurrentMediaTime() - started
        let presented = viewer.presentedFrameCount - presentedBefore
        monitoredKey(window, " ", keyCode: 49)
        await settle(window)
        let total = statistics.deliveredFrames + statistics.droppedFrames
        let dropRate = total > 0 ? Double(statistics.droppedFrames) / Double(total) : 1
        log.write(String(format: "NOTE motion-blurred title playback: %dx%d at %.0f fps — delivered %d, dropped %d, rolling %.1f fps, presented %.1f fps%@, scale %.2f",
                         composition.size.width, composition.size.height, composition.frameRate.fps, statistics.deliveredFrames, statistics.droppedFrames,
                         statistics.deliveredFramesPerSecond ?? 0, Double(presented) / elapsed, visible ? "" : " (window covered)", statistics.deliveredScale))
        log.check("a motion-blurred animated title plays in real time", total > 0 && dropRate <= 0.03 && statistics.deliveredScale == 1,
                  "delivered \(statistics.deliveredFrames), dropped \(statistics.droppedFrames), scale \(statistics.deliveredScale)")
        if visible {
            log.check("the viewer shows those frames", Double(presented) / elapsed >= composition.frameRate.fps * 0.9,
                      String(format: "%.1f fps presented", Double(presented) / elapsed))
        } else {
            log.skip("the viewer shows those frames", "the window is covered or the screen is locked")
        }
    }

    private static func write(_ image: CGImage, to url: URL) {
        let rep = NSBitmapImageRep(cgImage: image)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
