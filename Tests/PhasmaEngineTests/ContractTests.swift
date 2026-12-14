// OWNER: lead (contract). These pin what the Engine contract means. Don't edit; if one is wrong, say so
// in your report. Nothing here sleeps and hopes: each test waits for a stated condition.
import Foundation
import Testing
import PhasmaCore
import PhasmaMedia
import PhasmaRender
import PhasmaTestSupport
@testable import PhasmaEngine

private func seconds(_ value: Double) -> MediaTime { MediaTime(seconds: value) }

/// A 200 × 100, two-second composition: a red 40 × 40 solid that travels from the left edge to the
/// right over the first second, over nothing.
func movingSquareProject() -> (Project, UUID) {
    var project = Project(name: "Engine")
    var composition = Composition(name: "Main", size: PixelSize(width: 200, height: 100), frameRate: .fps30, duration: seconds(2),
                                  backgroundColor: RGBAColor(red: 0, green: 0, blue: 1))
    var square = Layer.solid(name: "Square", color: RGBAColor(red: 1, green: 0, blue: 0), size: PixelSize(width: 40, height: 40), in: composition)
    square.transform.anchorPoint = .vec2(0, 0, spatial: true)
    square.transform.position = AnimatedProperty(.vec2(.zero), keyframes: [
        Keyframe(time: .zero, value: .vec2(Vec2(0, 30))), Keyframe(time: seconds(1), value: .vec2(Vec2(160, 30))),
    ], isSpatial: true)
    composition.layers = [square]
    project.compositions = [composition]
    return (project, composition.id)
}

private func alpha(_ frame: VideoFrame, _ x: Int, _ y: Int) throws -> Int {
    Int(try #require(PixelBuffers.pixel(in: try ContractSupport.bgra(frame), x: x, y: y)).a)
}

/// Collects what an observer is called with, so a test can await the next value.
final class Mailbox<Value: Sendable>: Sendable {
    let stream: AsyncStream<Value>
    private let continuation: AsyncStream<Value>.Continuation

    init() { (stream, continuation) = AsyncStream.makeStream(of: Value.self) }

    func send(_ value: Value) { continuation.yield(value) }

    func first(where matches: @Sendable (Value) -> Bool) async -> Value? {
        for await value in stream where matches(value) { return value }
        return nil
    }
}

@Suite struct PreviewContract {
    @Test func servicesRegisterEveryEffect() throws {
        _ = try EngineServices()
        for descriptor in LayerEffects.descriptors { #expect(EffectCatalog.descriptor(for: descriptor.id) != nil) }
    }

    @Test func exactFramesShowTheCompositionAtThatTime() async throws {
        let (project, id) = movingSquareProject()
        let engine = PreviewEngine(services: try EngineServices(), usesAudioDevice: false)
        engine.setProject(project, compositionID: id)
        #expect(engine.compositionID == id && engine.evaluator.project == project)
        let start = try await engine.frame(at: .zero)
        #expect(start.size == PixelSize(width: 200, height: 100))
        #expect(try alpha(start, 20, 50) == 255)   // the square is at the left
        #expect(try alpha(start, 180, 50) == 0)    // the frame is transparent elsewhere: no background in it
        let end = try await engine.frame(at: seconds(1))
        #expect(try alpha(end, 20, 50) == 0)
        #expect(try alpha(end, 180, 50) == 255)
        let half = try await engine.frame(at: seconds(0.5), scale: 0.5)
        #expect(half.size == PixelSize(width: 100, height: 50))
        #expect(try alpha(half, 50, 25) == 255)    // half way across, at half resolution
    }

    @Test func seekingDeliversThatFrameAndMovesThePlayhead() async throws {
        let (project, id) = movingSquareProject()
        let engine = PreviewEngine(services: try EngineServices(), usesAudioDevice: false)
        let frames = Mailbox<PreviewFrame>(), times = Mailbox<MediaTime>()
        let frameObservation = engine.observeFrames { frames.send($0) }
        let timeObservation = engine.observeTime { times.send($0) }
        engine.setProject(project, compositionID: id)
        // A time between frames snaps to the frame that contains it (frame 15 at 30 fps).
        engine.seek(to: seconds(0.51))
        let wanted = FrameRate.fps30.time(ofFrame: 15)
        #expect(engine.currentTime == wanted)
        #expect(await times.first { $0 == wanted } == wanted)
        let shown = try #require(await frames.first { $0.time == wanted })
        #expect(!shown.isDraft && shown.scale == 1 && shown.compositionSize == PixelSize(width: 200, height: 100))
        #expect(shown.backgroundColor == RGBAColor(red: 0, green: 0, blue: 1))
        #expect(try alpha(shown.frame, 100, 50) == 255)
        // Seeking past the end stops on the last frame.
        engine.seek(to: seconds(99))
        #expect(engine.currentTime == FrameRate.fps30.time(ofFrame: 59))
        frameObservation.cancel()
        timeObservation.cancel()
    }

    @Test func anEditShowsWithoutASeek() async throws {
        let (project, id) = movingSquareProject()
        let engine = PreviewEngine(services: try EngineServices(), usesAudioDevice: false)
        let frames = Mailbox<PreviewFrame>()
        let observation = engine.observeFrames { frames.send($0) }
        engine.setProject(project, compositionID: id)
        let before = try #require(await frames.first { $0.time == .zero })
        var edited = project
        edited.compositions[0].layers[0].transform.opacity = .number(0)
        engine.setProject(edited, compositionID: id, changes: ChangeSet(from: project, to: edited))
        let after = try #require(await frames.first { $0.key != before.key })
        #expect(try alpha(after.frame, 20, 50) == 0)
        observation.cancel()
    }

    @Test func playbackAdvancesThroughTheWorkAreaAndPauses() async throws {
        let (project, id) = movingSquareProject()
        let engine = PreviewEngine(services: try EngineServices(), usesAudioDevice: false)
        let times = Mailbox<MediaTime>()
        let observation = engine.observeTime { times.send($0) }
        engine.setProject(project, compositionID: id)
        #expect(!engine.isPlaying)
        engine.play()
        #expect(engine.isPlaying)
        // Playback is real time: wait until the playhead has passed the tenth frame.
        let tenth = FrameRate.fps30.time(ofFrame: 10)
        #expect(await times.first { $0 >= tenth } != nil)
        engine.pause()
        #expect(!engine.isPlaying)
        let stopped = engine.currentTime
        #expect(stopped >= tenth && stopped < seconds(2))
        #expect(FrameRate.fps30.floor(stopped) == stopped) // the playhead rests on a frame
        observation.cancel()
    }

    @Test func theCacheReportsOneStatePerFrame() throws {
        let (project, id) = movingSquareProject()
        let engine = PreviewEngine(services: try EngineServices(), usesAudioDevice: false)
        engine.setProject(project, compositionID: id)
        #expect(engine.cacheStates(in: 0..<60).count == 60)
        engine.purgeCache()
        #expect(engine.cacheStates(in: 0..<60).allSatisfy { $0 == .empty })
        #expect(engine.cacheUsageBytes == 0)
    }
}

@Suite struct ExportContract {
    @Test func aMovieHoldsTheWorkAreaFrameForFrame() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var (project, id) = movingSquareProject()
        project.compositions[0].workArea = TimeRange(start: .zero, duration: seconds(1))
        let services = try EngineServices()
        let url = directory.appendingPathComponent("out.mp4")
        let progress = Mailbox<Double>()
        try await Exporter.export(compositionID: id, project: project, settings: ExportSettings(), to: url, services: services,
                                  context: WorkContext(progress: { progress.send($0) }))
        #expect(await progress.first { $0 >= 1 } == 1)
        let asset = try await services.media.importAsset(at: url)
        #expect(asset.info.video?.displaySize == PixelSize(width: 200, height: 100))
        #expect(abs(asset.info.duration.seconds - 1) < 0.04)
        // Frame 15: the square is half way across, over the composition's blue background.
        let frame = try await services.media.frame(for: asset, at: FrameRate.fps30.time(ofFrame: 15), access: .exact)
        let buffer = try ContractSupport.bgra(frame)
        let square = try #require(PixelBuffers.pixel(in: buffer, x: 100, y: 50)), backdrop = try #require(PixelBuffers.pixel(in: buffer, x: 20, y: 50))
        #expect(square.r > 180 && square.b < 90)
        #expect(backdrop.b > 180 && backdrop.r < 90)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["out.mp4"]) // no leftovers
    }

    @Test func aCancelledExportLeavesWhatWasThere() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (project, id) = movingSquareProject()
        let url = directory.appendingPathComponent("out.mp4")
        try Data("earlier".utf8).write(to: url)
        await #expect(throws: CancellationError.self) {
            try await Exporter.export(compositionID: id, project: project, settings: ExportSettings(), to: url, services: try EngineServices(),
                                      context: WorkContext(isCancelled: { true }))
        }
        #expect(try Data(contentsOf: url) == Data("earlier".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["out.mp4"])
        await #expect(throws: PhasmaError.self) {
            try await Exporter.export(compositionID: UUID(), project: project, settings: ExportSettings(), to: url, services: try EngineServices())
        }
    }
}
