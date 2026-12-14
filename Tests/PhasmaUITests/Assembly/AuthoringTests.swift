// OWNER: Authoring workstream (B2). The round's authoring commands, headless: SVG artwork in (against a
// hand-built importer result, as B6's importer is written in parallel), one import for everything, the
// pick whip's references (checked by evaluating what they write), text on a path, the tracker (against a
// hand-built tracker and baker), proxies and the colour a file is read as.
import AppKit
import Foundation
import SwiftUI
import Testing
import PhasmaCore
import PhasmaEngine
import PhasmaMedia
import PhasmaTestSupport
@testable import PhasmaUI

/// A hand-built artwork: `Logo` (200 × 100) with "Mark" above "Word", and a nested composition "Group"
/// shown by a third layer.
private func handBuiltArtwork(rate: FrameRate, duration: MediaTime) -> SVGImport {
    var nested = Composition(name: "Group", size: PixelSize(width: 50, height: 50), frameRate: rate, duration: duration)
    nested.layers = [.shape(.simple(ShapeItem(type: .ellipse), fill: .white), name: "Dot", in: nested)]
    var main = Composition(name: "Logo", size: PixelSize(width: 200, height: 100), frameRate: rate, duration: duration)
    var mark = Layer.shape(.simple(ShapeItem(type: .rectangle), fill: RGBAColor(red: 1, green: 0, blue: 0)), name: "Mark", in: main)
    mark.transform.position = .vec2(40, 50)
    var word = Layer.shape(.simple(ShapeItem(type: .rectangle), fill: .white), name: "Word", in: main)
    word.transform.position = .vec2(140, 50)
    let group = Layer.precomp(nested, in: main)
    main.layers = [mark, word, group]
    return SVGImport(compositionID: main.id, compositions: [main, nested], warnings: ["The text “Tagline” was left out."])
}

@MainActor
private func withArtwork(_ session: EditorSession) {
    session.extras.svgReader = { _, rate, duration in handBuiltArtwork(rate: rate, duration: duration) }
}

private func svgFile(in directory: URL, name: String = "logo") throws -> URL {
    let url = directory.appending(path: "\(name).svg")
    try Data(#"<?xml version="1.0"?><svg xmlns="http://www.w3.org/2000/svg" width="200" height="100"><rect width="10" height="10"/></svg>"#.utf8).write(to: url)
    return url
}

@MainActor
@Suite struct SVGImportCommands {
    @Test func fileImportAddsTheArtworkAsOneStepAndOpensIt() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = try makeSession()
        withArtwork(session)
        let before = session.project
        let assets = await session.importItems([try svgFile(in: directory)])
        #expect(assets.isEmpty)
        #expect(session.undoName == "Import SVG Artwork")
        #expect(session.project.compositions.count == before.compositions.count + 2)
        let logo = try #require(session.project.compositions.first { $0.name == "Logo" })
        #expect(session.activeCompositionID == logo.id && logo.frameRate == .fps30 && logo.duration == MediaTime(seconds: 4))
        #expect(logo.layers.map(\.name) == ["Mark", "Word", "Group"])
        #expect(session.statusMessage == "Imported “logo”. 1 thing was left out: The text “Tagline” was left out.")
        #expect(session.project.validate().allSatisfy { $0.severity != .error })
        session.undo()
        #expect(session.project == before)
    }

    @Test func everythingChosenTogetherImportsTogether() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let still = try TestMedia.makeStill(in: directory, size: PixelSize(width: 64, height: 36))
        let svg = try svgFile(in: directory)
        let session = try makeSession()
        withArtwork(session)
        let main = try #require(session.activeCompositionID)
        let before = session.project
        // A drop: what comes back can be made into layers where it landed, in the order given.
        let sources = await session.importLayerSources([still, svg])
        #expect(session.undoName == "Import 2 Files" && session.activeCompositionID == main)
        #expect(sources.count == 2 && session.project.asset(sources[0]) != nil && session.project.composition(sources[1])?.name == "Logo")
        let layers = session.addItemsAsLayers(sources, at: .zero)
        #expect(layers.count == 2 && session.composition?.layers.first?.source.assetID == sources[0])
        #expect(session.composition?.layers[1].source.compositionID == sources[1])
        #expect(session.undoName == "Add 2 Layers")
        session.undo()
        session.undo()
        #expect(session.project == before)
    }

    @Test func importAsShapeLayersCentresTheArtworkInTheActiveComposition() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = try makeSession(layers: 1)
        withArtwork(session)
        let before = session.project
        let ids = await session.importSVGAsShapeLayers(at: try svgFile(in: directory))
        #expect(ids.count == 3 && session.undoName == "Import As Shape Layers")
        let composition = try #require(session.composition)
        // The 200 × 100 artwork centred in 400 × 200: every top-level layer moves by (100, 50).
        #expect(composition.layers.prefix(3).map(\.name) == ["Mark", "Word", "Group"] && composition.layers.last?.name == "Solid 1")
        #expect(composition.layers[0].transform.position.base == .vec2(Vec2(140, 100)))
        #expect(composition.layers[1].transform.position.base == .vec2(Vec2(240, 100)))
        #expect(session.selection.layerIDs == Set(ids))
        // The nested composition the artwork needed came too; the main one didn't.
        #expect(session.project.compositions.contains { $0.name == "Group" } && !session.project.compositions.contains { $0.name == "Logo" })
        #expect(session.project.validate().allSatisfy { $0.severity != .error })
        session.undo()
        #expect(session.project == before)
    }

    @Test func aFileTheImporterRefusesSaysWhyAndChangesNothing() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = try makeSession()
        session.extras.svgReader = { _, _, _ in throw PhasmaError("“logo.svg” isn't an SVG document.") }
        let before = session.project
        _ = await session.importItems([try svgFile(in: directory)])
        #expect(session.project == before && session.statusMessage == "“logo.svg” isn't an SVG document.")
        let none = await session.importSVGAsShapeLayers(at: try svgFile(in: directory))
        #expect(none.isEmpty && session.project == before)
        // Not an SVG at all.
        let text = directory.appending(path: "notes.svg")
        try Data("hello".utf8).write(to: text)
        #expect(await session.importSVGAsShapeLayers(at: text).isEmpty && session.statusMessage == "“notes.svg” isn't an SVG file.")
    }

    @Test func theStatusSentenceCountsWhatWasLeftOut() {
        #expect(EditorSession.importedSentence("logo", warnings: []) == "Imported “logo”.")
        #expect(EditorSession.importedSentence("logo", warnings: ["Text.", "A filter.", "Text.", "An image."])
                == "Imported “logo”. 3 things were left out: Text; A filter; and 1 more.")
    }
}

@MainActor
@Suite struct ExpressionReferences {
    /// A controller null with a Slider, and two solids.
    private func rig() throws -> (EditorSession, controller: UUID, slider: PropertyPath, a: UUID, b: UUID) {
        let session = try makeSession(layers: 2)
        let a = try #require(session.composition?.layers[0].id), b = try #require(session.composition?.layers[1].id)
        let null = try #require(session.newNullObject())
        session.renameLayer(null, to: "Controller")
        session.selectLayers([null])
        let effect = try #require(session.applyEffect(ExpressionControls.slider.id).first)
        #expect(session.composition?.layer(null)?.effects.first?.name == "Slider Control")
        return (session, null, PropertyPath(["effects", effect.uuidString, "slider"]), a, b)
    }

    private func opacity(_ session: EditorSession, _ layer: UUID) -> Double? { session.value(of: .opacity, layer: layer)?.number }

    @Test func aSliderDrivesTwoLayersThroughWhatThePickWhipWrites() throws {
        let (session, controller, slider, a, b) = try rig()
        let reference = try #require(session.expressionReference(to: slider, of: controller, from: a))
        #expect(reference == #"thisComp.layer("Controller").effect("Slider Control")("Slider")"#)
        #expect(session.linkProperty(.opacity, of: a, to: slider, of: controller) && session.undoName == "Add Expression")
        #expect(session.linkProperty(.opacity, of: b, to: slider, of: controller))
        session.setValue(.number(40), of: slider, layer: controller)
        #expect(opacity(session, a) == 40 && opacity(session, b) == 40)
        session.setValue(.number(75), of: slider, layer: controller)
        #expect(opacity(session, a) == 75 && opacity(session, b) == 75)
        // On its own layer the reference starts at the layer.
        #expect(session.expressionReference(to: slider, of: controller, from: controller) == #"effect("Slider Control")("Slider")"#)
        #expect(!session.linkProperty(slider, of: controller, to: slider, of: controller) && session.statusMessage == "A property can't follow itself.")
    }

    @Test func namesWithQuotesAndBackslashesStayStrings() throws {
        let (session, controller, slider, a, _) = try rig()
        let tricky = #"My "Rig" \ v2"#
        session.renameLayer(controller, to: tricky)
        let reference = try #require(session.expressionReference(to: slider, of: controller, from: a))
        #expect(reference == #"thisComp.layer("My \"Rig\" \\ v2").effect("Slider Control")("Slider")"#)
        session.linkProperty(.opacity, of: a, to: slider, of: controller)
        session.setValue(.number(33), of: slider, layer: controller)
        #expect(opacity(session, a) == 33)
        // An effect renamed with a quote and a line break too.
        let effectID = try #require(session.composition?.layer(controller)?.effects.first?.id)
        session.renameEffect(effectID, of: controller, to: "Fade \"in\"")
        session.linkProperty(.opacity, of: a, to: slider, of: controller)
        #expect(session.composition?.layer(a)?.transform.opacity.expression?.text.contains(#"effect("Fade \"in\"")"#) == true)
        session.setValue(.number(12), of: slider, layer: controller)
        #expect(opacity(session, a) == 12)
        #expect(ExpressionReference.literal("a\nb\u{1}") == #""a\nb\u0001""#)
    }

    @Test func duplicateNamesAreWrittenByIndexSoTheRightLayerIsRead() throws {
        let (session, controller, slider, a, b) = try rig()
        // A second "Controller" above the first, with its own slider at 90.
        let other = try #require(session.newNullObject())
        session.renameLayer(other, to: "controller ")
        session.selectLayers([other])
        let otherSlider = try #require(session.applyEffect(ExpressionControls.slider.id).first)
        session.setValue(.number(90), of: PropertyPath(["effects", otherSlider.uuidString, "slider"]), layer: other)
        session.setValue(.number(20), of: slider, layer: controller)
        let index = try #require(session.composition?.layerIndex(controller))
        let reference = try #require(session.expressionReference(to: slider, of: controller, from: a))
        #expect(reference == "thisComp.layer(\(index + 1)).effect(\"Slider Control\")(\"Slider\")")
        session.linkProperty(.opacity, of: a, to: slider, of: controller)
        #expect(opacity(session, a) == 20)
        // Two effects with one name: by index.
        session.selectLayers([controller])
        let second = try #require(session.applyEffect(ExpressionControls.slider.id).first)
        session.renameEffect(second, of: controller, to: "Slider Control")
        let secondPath = PropertyPath(["effects", second.uuidString, "slider"])
        session.setValue(.number(55), of: secondPath, layer: controller)
        let byIndex = try #require(session.expressionReference(to: secondPath, of: controller, from: b))
        #expect(byIndex.hasSuffix(".effect(2)(\"Slider\")"), "\(byIndex)")
        session.linkProperty(.opacity, of: b, to: secondPath, of: controller)
        #expect(opacity(session, b) == 55)
    }

    @Test func transformMaskAndTextReferencesEvaluate() throws {
        let session = try makeSession(layers: 1)
        let solid = try #require(session.composition?.layers.first?.id)
        session.selectLayers([solid])
        session.newMask()
        let mask = try #require(session.composition?.layer(solid)?.masks.first)
        let text = try #require(session.newTextLayer("Hello"))
        let composition = try #require(session.composition)
        let feather = try #require(ExpressionReference.write(to: PropertyPath(["masks", mask.id.uuidString, "feather"]), of: solid, in: composition, from: text))
        #expect(feather == #"thisComp.layer("Solid 1").mask("Mask 1").maskFeather"#)
        #expect(ExpressionReference.write(to: .position, of: solid, in: composition, from: text) == #"thisComp.layer("Solid 1").transform.position"#)
        #expect(ExpressionReference.write(to: .sourceText, of: text, in: composition, from: solid) == #"thisComp.layer("Hello").text.sourceText"#)
        #expect(ExpressionReference.write(to: PropertyPath(["nothing", "here"]), of: solid, in: composition) == nil)
        // Rotation of the text follows the solid's mask opacity; the solid's position reads back; a
        // two-number feather can't drive the one-number rotation.
        session.setValue(.number(64), of: PropertyPath(["masks", mask.id.uuidString, "opacity"]), layer: solid)
        #expect(session.linkProperty(.rotation, of: text, to: PropertyPath(["masks", mask.id.uuidString, "opacity"]), of: solid))
        #expect(session.value(of: .rotation, layer: text)?.number == 64)
        #expect(!session.linkProperty(.rotation, of: text, to: PropertyPath(["masks", mask.id.uuidString, "feather"]), of: solid))
        #expect(session.statusMessage == "That property's value can't drive this one.")
        session.linkProperty(.anchorPoint, of: text, to: .position, of: solid)
        #expect(session.value(of: .anchorPoint, layer: text) == session.value(of: .position, layer: solid))
    }

    @Test func expressionControlsListInTheirOwnCategory() {
        EngineServicesRegistration.ensure()
        let menu = MainMenu.effectMenu()
        let controls = menu.items.first { $0.title == "Expression Controls" }?.submenu
        #expect(controls?.items.map(\.title) == ["Angle Control", "Checkbox Control", "Color Control", "Point Control", "Slider Control"])
        #expect(EffectsBrowserTree.categoryOrder("Distort", "Expression Controls") && EffectsBrowserTree.categoryOrder("Expression Controls", "Generate"))
        // Each control gets its editor in Effect Controls.
        var null = Layer.null(name: "Null", in: Composition())
        for descriptor in ExpressionControls.descriptors { null.effects.append(descriptor.makeInstance()) }
        let controlsByEffect: [ParameterControl?] = EffectControlsModel.sections(lead: null).map { $0.rows.first?.control }
        let expected: [ParameterControl?] = [.slider(0...100), .angle, .checkbox, .point(dimensions: 2), .color]
        #expect(controlsByEffect == expected)
    }
}

/// Registers the engine's effects (controls included) once for tests that read the catalogue.
enum EngineServicesRegistration {
    @MainActor static func ensure() { _ = try? EngineServices() }
}

@MainActor
@Suite struct TextOnPathCommands {
    @Test func withoutAMaskAPathOnlyArchIsAddedAndBound() throws {
        let session = try makeSession()
        let text = try #require(session.newTextLayer("On a path"))
        let before = session.project
        let masks = session.createTextOnPath()
        #expect(masks.count == 1 && session.undoName == "Create Text on Path")
        let layer = try #require(session.composition?.layer(text))
        let mask = try #require(layer.masks.first)
        #expect(mask.mode == .none && mask.name == "Text Path" && layer.source.text?.pathOptions?.maskID == mask.id)
        let path = try #require(mask.path.base.path)
        #expect(path.contours.count == 1 && !path.contours[0].isClosed && path.contours[0].vertices.count == 2)
        // The arch rises in the middle (y is down) and is wider than the text.
        let ends = path.contours[0].vertices.map(\.point)
        #expect(abs(ends[0].y - ends[1].y) < 1e-9 && path.contours[0].vertices[0].outTangent.y < 0)
        #expect(session.selection.maskIDs == [mask.id])
        session.undo()
        #expect(session.project == before)
        session.redo()
        session.removeTextFromPath()
        #expect(session.undoName == "Remove Text from Path" && session.composition?.layer(text)?.source.text?.pathOptions == nil)
        #expect(session.composition?.layer(text)?.masks.count == 1)
        #expect(session.removeTextFromPathProblem == "The selected text isn't on a path.")
    }

    @Test func aSelectedMaskIsUsed() throws {
        let session = try makeSession()
        let text = try #require(session.newTextLayer("Title"))
        session.selectLayers([text])
        session.newMask(.ellipse)
        let mask = try #require(session.composition?.layer(text)?.masks.first)
        #expect(session.selection.maskIDs == [mask.id])
        session.createTextOnPath()
        let layer = try #require(session.composition?.layer(text))
        #expect(layer.masks.count == 1 && layer.source.text?.pathOptions?.maskID == mask.id)
    }

    @Test func onlyTextLayersGoOnAPath() throws {
        let session = try makeSession(layers: 1)
        session.selectLayers([try #require(session.composition?.layers.first?.id)])
        #expect(session.problem(for: .createTextOnPath) == "Select a text layer first.")
        #expect(!session.perform(.createTextOnPath))
        session.selectLayers([])
        #expect(session.problem(for: .createTextOnPath) == CommandReason.noLayer)
    }
}

@MainActor
@Suite struct TrackerCommands {
    /// A session with a 2 s movie layer (60 frames at 30 fps, 320 × 180) starting at 0.5 s.
    private func plate() async throws -> (EditorSession, layer: UUID, directory: URL) {
        let directory = try TestMedia.makeTemporaryDirectory()
        let movie = try TestMedia.makeMovie(in: directory, name: "plate", frameCount: 60, audio: false)
        let session = try makeSession()
        let assets = await session.importItems([movie])
        let asset = try #require(assets.first)
        let layer = try #require(session.addItemsAsLayers([asset.id], at: MediaTime(seconds: 0.5)).first)
        return (session, layer, directory)
    }

    /// A tracker that moves right one pixel per source frame and says where it was asked to work.
    private final class Recorder: @unchecked Sendable {
        let lock = NSLock()
        var requests: [TrackRequest] = []
    }

    private func linearTracker(_ recorder: Recorder) -> MotionTracker {
        { request, progress in
            recorder.lock.withLock { recorder.requests.append(request) }
            progress(0.5)
            let rate = FrameRate.fps30
            var samples: [TrackSample] = []
            var frame = rate.frameIndex(at: request.range.start)
            while rate.time(ofFrame: frame) < request.range.end {
                samples.append(TrackSample(time: rate.time(ofFrame: frame), center: Vec2(100 + Double(frame), 60), confidence: 0.9))
                frame += 1
            }
            progress(1)
            return TrackResult(samples: samples)
        }
    }

    private func analyze(_ session: EditorSession) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            session.analyzeTrack { done.resume() }
        }
    }

    @Test func trackAnalyzeApply() async throws {
        let (session, layer, directory) = try await plate()
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = Recorder()
        session.extras.motionTracker = linearTracker(recorder)
        session.extras.trackBaker = { result, _, _, _, _ in
            result.samples.map { Keyframe(time: $0.time + MediaTime(seconds: 0.5), value: .vec2($0.center)) }
        }
        session.selectLayers([])
        #expect(session.problem(for: .trackMotion) == "Select one movie footage layer to track.")
        session.selectLayers([layer])
        #expect(session.problem(for: .trackMotion) == nil)
        #expect(session.perform(.trackMotion))
        #expect(session.tracking.layerID == layer && session.tracking.isChoosingRegion)
        #expect(session.tracking.region == Rect(x: 145, y: 75, width: 30, height: 30))
        #expect(session.applyTrackProblem == "Analyze the track first.")

        session.goTo(MediaTime(seconds: 1))
        let before = session.project
        await analyze(session)
        // The request covers the layer's visible range of the file, seeded at the playhead's source time.
        let request = try #require(recorder.requests.first)
        #expect(request.range == TimeRange(start: .zero, end: MediaTime(seconds: 2)) && request.seedTime == MediaTime(seconds: 0.5))
        #expect(request.region == session.tracking.region)
        // Analysis changed nothing in the project; the path is by composition time.
        #expect(session.project == before && session.tracking.progress == nil && !session.tracking.isChoosingRegion)
        #expect(session.tracking.path.count == 60)
        #expect(session.tracking.path.first == TrackingState.TrackedPoint(time: MediaTime(seconds: 0.5), point: Vec2(100, 60)))
        #expect(session.tracking.path.last?.point == Vec2(159, 60))
        #expect(session.extras.jobs.isEmpty)

        let null = try #require(session.applyTrack())
        #expect(session.undoName == "Apply Track" && session.selection.layerIDs == [null])
        let made = try #require(session.composition?.layer(null))
        #expect(made.name == "Track Null 1" && made.source == .null && made.parentID == nil && !made.switches.is3D)
        #expect(made.transform.position.keyframes.count == 60 && made.transform.position.keyframes.first?.time == MediaTime(seconds: 0.5))
        #expect(session.composition?.layerIndex(null) == (session.composition?.layerIndex(layer)).map { $0 - 1 })
        session.undo()
        #expect(session.project == before)

        // Moving the layer in time makes the analysis stale.
        session.editComposition("Move") { $0.updateLayer(layer) { $0.startTime = $0.startTime + MediaTime(seconds: 0.1) } }
        #expect(session.applyTrackProblem?.contains("changed since the analysis") == true)
        #expect(session.applyTrack() == nil)
        session.resetTracking()
        #expect(session.tracking == TrackingState())
    }

    @Test func refusesLayersThatCantBeTracked() async throws {
        let (session, layer, directory) = try await plate()
        defer { try? FileManager.default.removeItem(at: directory) }
        session.selectLayers([layer])
        session.toggleSwitch(.threeD)
        #expect(session.problem(for: .trackMotion)?.contains("is a 3D layer") == true)
        let solid = try #require(session.newSolid(SolidSettings(name: "Red", size: PixelSize(width: 10, height: 10), color: .white)))
        session.selectLayers([solid])
        #expect(session.problem(for: .trackMotion) == "“Red” isn't footage: only a movie can be tracked.")
    }

    @Test func aFailureOrCancelSaysSoAndKeepsTheProject() async throws {
        let (session, layer, directory) = try await plate()
        defer { try? FileManager.default.removeItem(at: directory) }
        session.selectLayers([layer])
        session.startTracking()
        session.extras.motionTracker = { _, _ in throw PhasmaError("“plate.mp4” has no picture to track.") }
        await analyze(session)
        #expect(session.statusMessage == "“plate.mp4” has no picture to track." && session.tracking.path.isEmpty && session.tracking.progress == nil)

        // A tracker that runs until it is cancelled.
        let started = Recorder()
        session.extras.motionTracker = { request, _ in
            started.lock.withLock { started.requests.append(request) }
            while true {
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        let before = session.project
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            session.analyzeTrack { done.resume() }
            #expect(session.tracking.progress == 0 && session.problem(for: .trackMotion) == "An analysis is running.")
            #expect(session.allJobs.contains { $0.title == "Tracking plate" })
            session.cancelTrackAnalysis()
        }
        #expect(session.statusMessage == "Tracking was cancelled." && session.tracking.progress == nil && session.project == before)
        #expect(session.extras.jobs.isEmpty)
    }
}

@MainActor
@Suite struct ProxyAndColourCommands {
    @Test func proxiesAttachDetachAndToggle() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let movie = try TestMedia.makeMovie(in: directory, name: "heavy", frameCount: 30, audio: false)
        let light = try TestMedia.makeMovie(in: directory, name: "light", size: PixelSize(width: 160, height: 90), frameCount: 30, audio: false)
        let short = try TestMedia.makeMovie(in: directory, name: "short", frameCount: 10, audio: false)
        let session = try makeSession()
        let asset = try #require(await session.importItems([movie]).first)
        session.selectedItemIDs = [asset.id]
        #expect(session.problem(for: .createProxy) == "Save the project first: proxies are kept inside it.")
        #expect(session.problem(for: .detachProxy) == "The selected footage has no proxy.")

        #expect(!(await session.attachProxy(short)))
        #expect(session.statusMessage?.hasPrefix("“short.mp4” can't be the proxy for “heavy”:") == true)
        #expect(await session.attachProxy(light))
        #expect(session.undoName == "Attach Proxy" && session.project.asset(asset.id)?.proxyURL == light)
        #expect(session.extras.proxyStates[asset.id] == .attached)

        session.perform(.toggleUseProxies)
        #expect(session.usesProxies && session.isChecked(.toggleUseProxies) && session.extras.usesProxies)
        #expect(session.statusMessage == "Using proxies for 1 movie.")
        // A proxy whose file has gone falls back to the original, and says so.
        try FileManager.default.removeItem(at: light)
        session.setUsesProxies(true)
        #expect(session.statusMessage == "The proxy for “heavy” is missing, so its original is shown.")
        session.perform(.detachProxy)
        #expect(session.undoName == "Detach Proxy" && session.project.asset(asset.id)?.proxyURL == nil && session.extras.proxyStates.isEmpty)
        session.setUsesProxies(false)
        #expect(!session.usesProxies)
    }

    @Test func createProxyMakesOneInsideTheProject() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let movie = try TestMedia.makeMovie(in: directory, name: "plate", frameCount: 12, audio: false)
        let session = try makeSession()
        let asset = try #require(await session.importItems([movie]).first)
        try session.save(to: directory.appending(path: "Proxy Test.phasma"))
        session.selectedItemIDs = [asset.id]
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            session.createProxies { done.resume() }
            #expect(session.extras.proxyJobs[asset.id] != nil && session.allJobs.contains { $0.title == "Making a proxy for plate" })
        }
        let proxy = try #require(session.project.asset(asset.id)?.proxyURL, "\(session.statusMessage ?? "")")
        #expect(proxy.path.hasPrefix(directory.appending(path: "Proxy Test.phasma/Proxies").path) && FileManager.default.fileExists(atPath: proxy.path))
        #expect(session.undoName == "Create Proxy" && session.extras.jobs.isEmpty && session.extras.proxyJobs.isEmpty)
    }

    @Test func interpretFootageSetsTheColourOverridesNotTheFilesOwnTags() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let movie = try TestMedia.makeMovie(in: directory, name: "clip", frameCount: 6, audio: false)
        let session = try makeSession()
        let asset = try #require(await session.importItems([movie]).first)
        let tags = asset.info.video?.color
        session.interpretFootage(asset.id, FootageInterpretation(MediaInterpretation(loopCount: 2), primaries: .p3, transfer: .pq))
        let after = try #require(session.project.asset(asset.id))
        #expect(after.info.video?.color == tags)
        #expect(after.interpretation.primariesOverride == .p3 && after.interpretation.transferOverride == .pq && after.interpretation.loopCount == 2)
        #expect(after.interpretation.effectiveColor(tags ?? .rec709).transfer == .pq)
        session.interpretFootage(asset.id, FootageInterpretation(MediaInterpretation()))
        #expect(session.project.asset(asset.id)?.interpretation.primariesOverride == nil)
    }
}

@MainActor
@Suite struct RenderFailureSentences {
    @Test func everyFailureNamesTheOutputAndWhatToDo() throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let gone = directory.appending(path: "Renders/Main Title.mov")
        #expect(RenderFailure.sentence(destination: gone, error: "Couldn't create the file.")
                == "“Main Title.mov” couldn't be rendered: the folder “Renders” doesn't exist. Choose another place for it in the Render Queue.")
        let here = directory.appending(path: "Main Title.mov")
        #expect(RenderFailure.sentence(destination: here, error: "The video encoder stopped.")
                == "“Main Title.mov” couldn't be rendered: the video encoder stopped. Check its output settings in the Render Queue, then render again.")
        #expect(RenderFailure.sentence(destination: here, error: "VideoToolbox refused the size")
                == "“Main Title.mov” couldn't be rendered: VideoToolbox refused the size. Check its output settings in the Render Queue, then render again.")
        #expect(RenderFailure.sentence(destination: here, error: nil)
                == "“Main Title.mov” couldn't be rendered: the export stopped before the end. Check its output settings, then render again.")
        #expect(RenderFailure.sentence(destination: here, error: "“plate.mov” is missing.", missingFootage: ["plate.mov", "b.mov"])
                == "“Main Title.mov” couldn't be rendered: “plate.mov” is missing (and 1 more). Relink the footage, then render again.")
        #expect(RenderFailure.sentence(destination: here, error: "“Main Title.mov” couldn't be written: the disk is busy.")
                == "“Main Title.mov” couldn't be written: the disk is busy.")
        let locked = directory.appending(path: "Locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        #expect(RenderFailure.sentence(destination: locked.appending(path: "A.mov"), error: "x")
                == "“A.mov” couldn't be rendered: Phasma can't write in the folder “Locked”. Choose another place for it in the Render Queue.")
    }
}


@MainActor
@Suite struct TrackerWindow {
    @Test func windowTrackerOpensAFloatingPanelThatFollowsTheOpenProject() throws {
        let session = try makeSession(layers: 1)
        let suite = "phasma.tests.tracker.\(UUID().uuidString)"
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let controller = MainWindowController(session: session, frame: NSRect(x: -30_000, y: -30_000, width: 1440, height: 900), showsToolbar: false,
                                              layoutDefaults: UserDefaults(suiteName: suite)!, autosaves: false)
        defer { controller.tracker?.close(); controller.close() }
        #expect(controller.tracker == nil)
        controller.actions.perform(.showTracker)
        let panel = try #require(controller.tracker)
        #expect(panel.isFloatingPanel && panel.title == "Tracker" && panel.contentView is NSHostingView<TrackerPanel>)
        // Track Motion with a solid selected says why it can't, in the status bar, and changes nothing.
        session.selectLayers([try #require(session.composition?.layers.first?.id)])
        controller.actions.perform(.trackMotion)
        #expect(session.statusMessage == "“Solid 1” isn't footage: only a movie can be tracked." && session.tracking == TrackingState())
        // Another project: the panel shows the new session.
        controller.replaceSession(try makeSession())
        #expect(controller.tracker === panel && panel.contentView is NSHostingView<TrackerPanel>)
    }
}
