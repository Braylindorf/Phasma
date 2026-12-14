// OWNER: lead. The interface's paths through modules that were stand-ins while it was being built.
import CoreGraphics
import Foundation
import ImageIO
import Testing
import PhasmaCore
import PhasmaEngine
import PhasmaEval
import PhasmaMedia
import PhasmaTestSupport
@testable import PhasmaUI

@MainActor
@Suite struct MergedAssembly {
    /// File ▸ Export ▸ Lottie Animation and File ▸ Import through the real reader and writer: an
    /// animated shape leaves the app as a Lottie file and comes back as the same animation.
    @Test func aCompositionLeavesAsLottieAndComesBack() async throws {
        let session = try makeSession()
        let composition = try #require(session.composition)
        var ball = ShapeItem(type: .ellipse)
        ball.properties["size"] = .vec2(60, 60)
        var layer = Layer.shape(.simple(ball, fill: RGBAColor(red: 1, green: 0.4, blue: 0.2)), name: "Ball", in: composition)
        layer.transform.position = AnimatedProperty(.vec2(.zero), keyframes: [
            Keyframe(time: .zero, value: .vec2(Vec2(60, 100)), interpolationOut: .bezier, easeOut: [.easy]),
            Keyframe(time: MediaTime(seconds: 2), value: .vec2(Vec2(340, 100)), interpolationIn: .bezier, easeIn: [.easy]),
        ], isSpatial: true)
        session.addLayer(layer)

        let directory = FileManager.default.temporaryDirectory.appending(path: "phasma-lottie-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "ball.json")
        let exported = await session.exportLottie(to: file)
        #expect(exported, "\(session.statusMessage ?? "")")
        #expect(session.statusMessage == "Exported “ball.json”.")
        #expect(EditorSession.isLottie(file))

        let fresh = try makeSession()
        let before = fresh.project.compositions.count
        _ = await fresh.importItems([file])
        #expect(fresh.project.compositions.count == before + 1, "\(fresh.statusMessage ?? "")")
        let imported = try #require(fresh.composition)
        #expect(imported.id != composition.id && imported.size == composition.size && imported.frameRate == composition.frameRate)
        let back = try #require(imported.layers.first)
        #expect(imported.layers.count == 1 && back.source.shape != nil)
        let original = try #require(session.composition?.layers.first)
        for seconds in [0, 0.4, 1, 1.7, 2] {
            let time = MediaTime(seconds: seconds)
            let a = original.transform.position.value(at: time).vec2 ?? .zero, b = back.transform.position.value(at: time).vec2 ?? .zero
            #expect(abs(a.x - b.x) < 0.01 && abs(a.y - b.y) < 0.01, "position at \(seconds) s: \(a) became \(b)")
        }
        #expect(fresh.project.validate().allSatisfy { $0.severity != .error })
        // It is one undoable step.
        #expect(fresh.undoName == "Import Lottie Animation")
        fresh.undo()
        #expect(fresh.project.compositions.count == before)
    }
}

@MainActor
@Suite struct SessionChangeContract {
    @Test func observersHearEveryChangeOnceWithWhatItTouched() throws {
        let session = try makeSession(layers: 2)
        let composition = try #require(session.composition)
        let moved = composition.layers[0].id
        var heard: [SessionChange] = []
        let token = session.observeChanges { heard.append($0) }

        var dragged = try #require(session.beginInteractiveEdit())
        dragged.updateLayer(moved) { $0.transform.position = .vec2(10, 20, spatial: true) }
        session.previewInteractiveEdit(dragged)
        #expect(heard.count == 1 && heard[0].phase == .interactive && heard[0].compositionID == composition.id)
        #expect(heard[0].activeComposition?.layerIDs == [moved])
        #expect(heard[0].activeComposition?.properties.map(\.path) == [.position])
        session.commitInteractiveEdit("Move")
        #expect(heard.count == 2 && heard[1].phase == .committed)
        session.undo()
        #expect(heard.count == 3 && heard[2].activeComposition?.layerIDs == [moved])

        session.removeChangeObserver(token)
        session.redo()
        #expect(heard.count == 3)
        #expect(session.tracking == TrackingState())
    }
}

/// Round 3's finish line, through the session's own commands and the real modules behind them: a
/// first project from an SVG logo to a tracked, time-stretched plate, saved and reopened.
@MainActor
@Suite struct FirstProject {
    private let logo = """
    <svg xmlns="http://www.w3.org/2000/svg" width="200" height="100" viewBox="0 0 200 100">
      <rect id="Plate" x="10" y="10" width="180" height="80" rx="12" fill="#1c64f2"/>
      <circle id="Mark" cx="60" cy="50" r="24" fill="#ffd23f"/>
    </svg>
    """

    @Test func fromALogoToATrackedPlateAndBackFromDisk() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "phasma-first-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = EditorSession(services: try EngineServices(), usesAudioDevice: false)
        session.useSettingsStore(UserDefaults(suiteName: "phasma.tests.\(UUID().uuidString)")!)
        let compositionID = session.addComposition(Composition(name: "Spot", size: PixelSize(width: 640, height: 360), frameRate: .fps30,
                                                               duration: MediaTime(seconds: 2)))

        // 1. A plate with sound, and the logo as editable shape layers.
        let movie = try TestMedia.makeMovie(in: directory, name: "plate", size: PixelSize(width: 320, height: 180), frameCount: 30)
        let assets = await session.importMedia([movie])
        let plateAsset = try #require(assets.first)
        session.addToComposition([plateAsset.id], at: .zero)
        let plate = try #require(session.composition?.layers.first { $0.source.assetID == plateAsset.id }).id
        let svg = directory.appending(path: "logo.svg")
        try Data(logo.utf8).write(to: svg)
        let logoLayers = await session.importSVGAsShapeLayers(at: svg)
        #expect(logoLayers.count == 2, "\(session.statusMessage ?? "")")
        #expect(session.composition?.layers.filter { logoLayers.contains($0.id) }.allSatisfy { $0.source.shape != nil } == true)
        #expect(session.undoName == "Import As Shape Layers")

        // 2. A null with a Slider drives both logo layers' opacity through pick-whip expressions.
        var controller = Layer.null(name: #"Ctrl "A""#, in: try #require(session.composition))
        let slider = ExpressionControls.slider.makeInstance()
        controller.effects = [slider]
        session.addLayer(controller)
        let sliderPath = PropertyPath(["effects"]).appending(slider.id).appending("slider")
        for layer in logoLayers { #expect(session.linkProperty(.opacity, of: layer, to: sliderPath, of: controller.id)) }
        #expect(session.setValue(.number(40), of: sliderPath, layer: controller.id))
        for layer in logoLayers { #expect(session.value(of: .opacity, layer: layer) == .number(40)) }

        // 3. A title on a path.
        let title = Layer.text(TextDocument(text: "FIRST PROJECT", style: TextStyle(fontName: "Helvetica-Bold", fontSize: 28)),
                               name: "Title", position: Vec2(320, 300), in: try #require(session.composition))
        session.addLayer(title)
        session.selection = Selection()
        session.selection.layerIDs = [title.id]
        #expect(session.createTextOnPath().count == 1, "\(session.statusMessage ?? "")")
        let onPath = try #require(session.composition?.layer(title.id))
        let guide = try #require(onPath.masks.first { $0.id == onPath.source.text?.pathOptions?.maskID })
        #expect(guide.mode == .none)

        // 4. The plate is slowed to half speed with frame blending: between two of its frames the plan mixes them.
        session.editComposition("Slow Plate") { composition in
            composition.updateLayer(plate) { layer in
                layer.stretch = 200
                layer.outPoint = MediaTime(seconds: 2)
                layer.switches.blendsFrames = true
            }
        }
        let odd = FrameRate.fps30.time(ofFrame: 7)
        let plan = try #require(session.preview.evaluator.plan(compositionID, RenderRequest(time: odd)))
        let plateContent = try #require(plan.layers.first { $0.layerID == plate }).centerSample.content
        guard case .mediaBlend(let first, let second, let weight, _) = plateContent else {
            Issue.record("The slowed plate isn't blended: \(plateContent)")
            return
        }
        #expect(first.time == FrameRate.fps30.time(ofFrame: 3) && second.time == FrameRate.fps30.time(ofFrame: 4) && abs(weight - 0.5) < 1e-6)

        // 5. Its sound is there to time against.
        let composition = try #require(session.composition)
        let waveform = await session.services.layerWaveform(layer: plate, in: compositionID, project: session.project,
                                                             range: TimeRange(start: .zero, end: MediaTime(seconds: 2)), columns: 200)
        #expect(waveform.count == 2 && waveform.allSatisfy { $0.count == 200 })
        #expect((waveform.first?.map { $0.max - $0.min }.max() ?? 0) > 0.2)

        // 6. Track a region of the plate with the real tracker and put a null on it.
        session.selection = Selection()
        session.selection.layerIDs = [plate]
        #expect(session.startTracking(), "\(session.statusMessage ?? "")")
        let region = try #require(session.tracking.region)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            session.analyzeTrack { done.resume() }
        }
        #expect(!session.tracking.path.isEmpty, "\(session.statusMessage ?? "") \(session.tracking.lossReason ?? "")")
        let before = session.project
        let nullID = try #require(session.applyTrack(), "\(session.statusMessage ?? "")")
        let tracked = try #require(session.composition?.layer(nullID))
        #expect(tracked.source == .null && tracked.transform.position.keyframes.count >= 2 && session.project != before)
        // The plate's picture barely changes, so the null stays near the region's centre, carried
        // through the plate layer's transform (the plate is centred in the composition at 100%).
        let world = session.preview.evaluator.worldMatrix(of: plate, in: compositionID, at: .zero)
        let expected = world.apply(Vec2(region.x + region.width / 2, region.y + region.height / 2))
        for key in tracked.transform.position.keyframes {
            let p = try #require(key.value.vec2 ?? key.value.vec3.map { Vec2($0.x, $0.y) })
            #expect(abs(p.x - expected.x) < 12 && abs(p.y - expected.y) < 12, "tracked \(p) vs \(expected)")
        }
        session.undo()
        #expect(session.project == before)
        session.redo()

        // 7. The picture renders without complaint, and comes back from disk the same.
        let time = FrameRate.fps30.time(ofFrame: 9)
        let shown = try await session.preview.frame(at: time)
        #expect(session.preview.currentStatus.diagnostics.isEmpty, "\(session.preview.currentStatus.diagnostics)")
        let file = directory.appending(path: "Spot.phasma")
        try session.save(to: file)
        let reopened = EditorSession(services: session.services, usesAudioDevice: false)
        try reopened.open(file)
        #expect(reopened.project.compositions.first?.layers.count == composition.layers.count + 1) // plus the track null
        let again = try await reopened.preview.frame(at: time)
        let a = try ContractSupport.bgra(shown), b = try ContractSupport.bgra(again)
        var differing = 0
        for y in stride(from: 0, to: 360, by: 4) {
            for x in stride(from: 0, to: 640, by: 4) {
                let p = PixelBuffers.pixel(in: a, x: x, y: y), q = PixelBuffers.pixel(in: b, x: x, y: y)
                if p?.r != q?.r || p?.g != q?.g || p?.b != q?.b || p?.a != q?.a { differing += 1 }
            }
        }
        #expect(differing == 0)
        if let pictures = ProcessInfo.processInfo.environment["PHASMA_PICTURE_DIR"], let image = PixelBuffers.cgImage(from: a) {
            let out = URL(fileURLWithPath: pictures).appendingPathComponent("first-project.png")
            if let destination = CGImageDestinationCreateWithURL(out as CFURL, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(destination, image, nil)
                CGImageDestinationFinalize(destination)
            }
        }
    }
}

/// The timeline, following the session by itself, after the kinds of change the self-test makes.
@MainActor
@Suite struct TimelineFollowsTheSession {
    @Test func aNewCompositionThenALayerShowsItsRowAndLaysItOut() throws {
        let h = try TimelineHarness()
        #expect(h.panel.rows.count > 0 && h.panel.metrics.rowCount == h.panel.rows.count)
        let fresh = Composition(name: "Fresh", size: PixelSize(width: 640, height: 360), duration: MediaTime(seconds: 2))
        h.session.addComposition(fresh)
        #expect(h.panel.rows.isEmpty && h.panel.metrics.rowCount == 0)
        let patch = Layer.solid(name: "Patch", color: .white, size: PixelSize(width: 200, height: 200), in: fresh)
        h.session.addLayer(patch)
        #expect(h.panel.rows.count == 1 && h.panel.metrics.rowCount == 1, "rows \(h.panel.rows.count), laid out \(h.panel.metrics.rowCount)")
        h.session.selectLayers([patch.id])
        h.session.applyEffect("channel.invert", to: [patch.id])
        h.session.applyEffect("blur.gaussian", to: [patch.id])
        #expect(h.panel.rows.count == 1 && h.panel.metrics.rowCount == 1)
        h.session.undo(); h.session.undo(); h.session.undo()
        #expect(h.panel.rows.isEmpty && h.panel.metrics.rowCount == 0)
        h.session.redo()
        #expect(h.panel.rows.count == 1 && h.panel.metrics.rowCount == 1)
    }
}
