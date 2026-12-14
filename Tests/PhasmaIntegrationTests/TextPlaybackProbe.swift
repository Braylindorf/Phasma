// OWNER: lead. The owner's report after Round 5 Phase A: a 60 fps composition with footage under a
// three-line title animated by a library recipe plays at about 10 fps. This reproduces that shape and
// measures it: every uncached frame's stages, and real playback through the preview engine.
// Run: PHASMA_TEXT_PLAYBACK=<file> [PHASMA_TEXT_PLAYBACK_ONLY=<recipe id>,…] \
//      timeout 1500 swift test -c release -Xswiftc -enable-testing -j 2 --filter TextPlaybackProbe
// PHASMA_TEXT_PLAYBACK_SAMPLES=2,4,8,16 forces an authored schedule for comparison.
// PHASMA_TEXT_PLAYBACK_ASSERT_GATE=1 checks the playback deadlines, and RAM=1 also probes two RAM passes.
import CoreVideo
import Foundation
import ImageIO
import PhasmaCore
import PhasmaEval
import PhasmaMedia
import PhasmaTestSupport
import Testing
@testable import PhasmaEngine
@testable import PhasmaRender

@Suite(.serialized)
struct TextPlaybackProbe {
    private final class Trace: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [PlaybackTrace.Event] = []
        private var shown: Set<MediaTime> = []
        func record(_ event: PlaybackTrace.Event) { lock.withLock { events.append(event) } }
        var snapshot: [PlaybackTrace.Event] { lock.withLock { events } }
        func show(_ time: MediaTime) { lock.withLock { _ = shown.insert(time) } }
        var shownCount: Int { lock.withLock { shown.count } }
    }

    private func summary(_ events: [PlaybackTrace.Event]) -> (line: String, minimumPerSecond: Int) {
        var indices: [Int] = []
        var rungs: [String: Int] = [:]
        for case .deadline(_, let index, let scale, let cap, _, true) in events {
            indices.append(index)
            rungs["\(scale)@\(cap.map(String.init) ?? "exact")", default: 0] += 1
        }
        let shown = Set(indices)
        let seconds = stride(from: 0, through: 120, by: 1).map { start in
            (start..<(start + 60)).count(where: shown.contains)
        }
        let gaps = zip([-1] + indices, indices + [180]).map { $1 - $0 - 1 }
        let minimum = seconds.min() ?? 0
        return ("minimum sliding second \(minimum), longest gap \(gaps.max() ?? 0) missed, rungs \(rungs.sorted { $0.key < $1.key })", minimum)
    }

    @Test func titleOverFootageAt60() async throws {
        guard let output = ProcessInfo.processInfo.environment["PHASMA_TEXT_PLAYBACK"] else { return }
        let env = ProcessInfo.processInfo.environment
        let authored = env["PHASMA_TEXT_PLAYBACK_SAMPLES"].map { $0.split(separator: ",").compactMap { Int($0) } } ?? [16]
        let fixtures = env["PHASMA_TEXT_PLAYBACK_FIXTURES"]?.split(separator: ",").map(String.init)
            ?? ["plain-front", "plain-back", "mask-front", "mask-back"]
        let only = env["PHASMA_TEXT_PLAYBACK_ONLY"].map { $0.split(separator: ",").map(String.init) }
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let rate = FrameRate.fps60
        let services = try EngineServices()
        try await services.compositor.warmUp()
        let movie = try TestMedia.makeMovie(in: directory, size: .hd1080, frameRate: rate, frameCount: 180, audio: false, keyFrameInterval: 60)
        let asset = try await services.media.importAsset(at: movie)
        var lines: [String] = []
        var traceLines: [String] = []
        func stats(_ values: [Double]) -> String {
            let sorted = values.sorted()
            return String(format: "%.2f/%.2f/%.2f", sorted[sorted.count / 2], sorted[min(sorted.count - 1, Int(ceil(0.95 * Double(sorted.count))) - 1)], sorted.last ?? 0)
        }
        let recipes = ["", "entrance.closeSet", "entrance.baselineRise", "entrance.softLanding", "focus.rackFocus", "mechanical.rubberStamp", "light.liveWire"]
        let blurred = ProcessInfo.processInfo.environment["PHASMA_TEXT_PLAYBACK_MOTION_BLUR"] != nil
        for canvas in [PixelSize.hd1080, PixelSize(width: 3840, height: 2160)] {
            for (id, fixture, samples) in recipes.filter({ only?.contains($0) ?? true }).flatMap({ id in
                fixtures.flatMap { fixture in authored.map { (id, fixture, $0) } }
            }) {
                var comp = Composition(name: "Title over footage", size: canvas, frameRate: rate, duration: rate.time(ofFrame: 180))
                comp.motionBlur = MotionBlurSettings(samplesPerFrame: samples)
                var footage = Layer.footage(asset, in: comp)
                let fit = 100 * Double(canvas.width) / 1920
                footage.transform.scale = .vec2(fit, fit)
                let style = TextStyle(fontName: "HelveticaNeue", fontSize: Double(canvas.height) / 14)
                var title: Layer = Layer.text(TextDocument(text: "hello i'm the\namerican nightmare\ncody rhodes", style: style),
                                       position: Vec2(Double(canvas.width) * 0.55, Double(canvas.height) * 0.45), in: comp)
                if blurred {
                    // As in the owner's project: the motion blur switch on for both layers, the footage keyframed.
                    title.switches.hasMotionBlur = true
                    footage.switches.hasMotionBlur = true
                    let centre = Vec2(Double(canvas.width) / 2, Double(canvas.height) / 2)
                    footage.transform.position = AnimatedProperty(.vec2(centre), keyframes: [
                        Keyframe(time: .zero, value: .vec2(centre - Vec2(Double(canvas.width) * 0.05, 0))),
                        Keyframe(time: rate.time(ofFrame: 70), value: .vec2(centre)),
                    ], isSpatial: true)
                }
                if fixture.hasPrefix("mask") {
                    let left = Rect(x: 0, y: 0, width: 1250, height: 1080)
                    let right = Rect(x: 540, y: 0, width: 1250, height: 1080)
                    var mask = Mask(path: .rectangle(left))
                    mask.path.keyframes = [Keyframe(time: .zero, value: .path(.rectangle(left))),
                                           Keyframe(time: comp.duration, value: .path(.rectangle(right)))]
                    footage.masks = [mask]
                }
                comp.layers = fixture.hasSuffix("front") ? [title, footage] : [footage, title]
                if let recipe = TextRecipeCatalog.recipe(id) { try comp.applyTextRecipe(recipe, to: title.id, at: .zero) }
                var project = Project(name: "Probe")
                project.assets = [asset]
                project.compositions = [comp]
                if let issue = project.validate().first { throw PhasmaError(issue.message) }

                // Every uncached frame of the first 1.5 s, by stage.
                let evaluator = services.mediaPlanning(for: project).evaluator(for: project)
                var plans: [Double] = [], gathers: [Double] = [], encodes: [Double] = [], gpus: [Double] = []
                var cappedPlans: [Double] = []
                var cappedRaster: [Double] = []
                var sampleHistogram: [Int: Int] = [:]
                for index in -2..<90 {
                    let start = DispatchTime.now().uptimeNanoseconds
                    let time = rate.time(ofFrame: index < 0 ? -index * 12 : index)
                    let plan = try #require(evaluator.plan(comp.id, RenderRequest(time: time, scale: 1, intent: .final)))
                    let planned = DispatchTime.now().uptimeNanoseconds
                    let sources = try await services.gather(plan, project: project, access: .exact, originals: true)
                    let gathered = DispatchTime.now().uptimeNanoseconds
                    let drawn = try await services.compositor.measuredRender(plan, sources: sources.sources)
                    if index < 0 {
                        let playback = try #require(evaluator.plan(comp.id, RenderRequest(time: time, shutterSampleLimit: 8)))
                        _ = try await services.compositor.measuredRender(playback, sources: sources.sources)
                        continue
                    }
                    plans.append(Double(planned - start) / 1e6)
                    gathers.append(Double(gathered - planned) / 1e6)
                    encodes.append(drawn.encodeMilliseconds)
                    gpus.append(drawn.gpuMilliseconds)
                    let capStart = DispatchTime.now().uptimeNanoseconds
                    let capped = try #require(evaluator.plan(comp.id, RenderRequest(time: plan.time, shutterSampleLimit: 8)))
                    cappedPlans.append(Double(DispatchTime.now().uptimeNanoseconds - capStart) / 1e6)
                    sampleHistogram[capped.shutter.count, default: 0] += 1
                    if RasterTimings.enabled {
                        let measured = try await services.compositor.measuredRender(capped, sources: sources.sources)
                        let raster = measured.raster
                        cappedRaster.append(Double(raster.hashAndNormalize + raster.flatten + raster.sweep + raster.upload) / 1e6)
                    }
                }
                services.compositor.purgeCaches()

                // Real playback of the whole three seconds, as the app plays it (default cache budget).
                let engine = PreviewEngine(services: services, usesAudioDevice: false)
                engine.loops = false
                let (stream, continuation) = AsyncStream<Bool>.makeStream()
                let status = engine.observeStatus { continuation.yield($0.isPlaying) }
                engine.resolution = .full
                let budget = engine.lock.withLock {
                    let budget = engine.cache.budget
                    engine.cache.budget = 0
                    return budget
                }
                engine.setProject(project, compositionID: comp.id)
                try #require(await engine.waitUntilQuiescent(timeout: .seconds(15)))
                let trace = Trace()
                let observed = engine.observeFrames { trace.show($0.time) }
                let began = DispatchTime.now().uptimeNanoseconds
                PlaybackTrace.$fixedShutter.withValue(env["PHASMA_TEXT_PLAYBACK_SAMPLES"] != nil) {
                    PlaybackTrace.$record.withValue(trace.record) {
                        engine.lock.withLock {
                            engine.cache.budget = budget
                            engine.startLocked(fill: false)
                        }
                    }
                }
                var started = false
                for await playing in stream {
                    if playing { started = true }
                    if started && !playing { break }
                }
                let wall = Double(DispatchTime.now().uptimeNanoseconds - began) / 1e9
                engine.purgeCache()
                try #require(await engine.waitUntilQuiescent(timeout: .seconds(15)))
                let statistics = engine.playbackStatistics
                withExtendedLifetime((status, observed)) {}
                let events = trace.snapshot
                services.compositor.purgeCaches()
                let cadence = summary(events)
                let rasterNote = cappedRaster.isEmpty ? "" : ", cap 8 raster CPU \(stats(cappedRaster))"
                let label = "\(canvas.width)x\(canvas.height) \(id) \(fixture) \(samples) authored"
                lines.append("\(label): uncached ms median/p95/max plan \(stats(plans)) sources \(stats(gathers)) encode \(stats(encodes)) gpu \(stats(gpus)), cap 8 plan \(stats(cappedPlans)) samples \(sampleHistogram.sorted { $0.key < $1.key })\(rasterNote) | playback \(statistics.deliveredFrames)/180 in \(String(format: "%.2f", wall)) s, dropped \(statistics.droppedFrames), observed \(trace.shownCount), \(cadence.line)")
                if env["PHASMA_TEXT_PLAYBACK_ASSERT_GATE"] == "1" {
                    let fullHD = canvas == .hd1080
                    #expect(trace.shownCount == statistics.deliveredFrames, "\(label)")
                    #expect(trace.shownCount >= (fullHD ? 177 : 90), "\(label)")
                    #expect(cadence.minimumPerSecond >= (fullHD ? 59 : 30), "\(label)")
                }
                traceLines += [label] + events.map { String(describing: $0) }
                if env["PHASMA_TEXT_PLAYBACK_RAM"] == "1", fixture == "mask-front", id == "entrance.closeSet" {
                    lines.append(try await ramProbe(project, services: services))
                }
                try traceLines.joined(separator: "\n").write(toFile: output + ".trace", atomically: true, encoding: .utf8)
                try lines.joined(separator: "\n").write(toFile: output, atomically: true, encoding: .utf8)
            }
        }
    }

    private func ramProbe(_ source: Project, services: EngineServices) async throws -> String {
        var project = source
        let rate = project.compositions[0].frameRate
        project.compositions[0].workArea = TimeRange(start: .zero, end: rate.time(ofFrame: 8))
        let engine = PreviewEngine(services: services, usesAudioDevice: false)
        engine.loops = false
        engine.setProject(project, compositionID: project.compositions[0].id)
        engine.cacheAndPlay()
        try #require(await engine.waitUntilQuiescent(timeout: .seconds(30)))
        let first = engine.playbackStatistics
        engine.seek(to: .zero)
        try #require(await engine.waitUntilQuiescent(timeout: .seconds(15)))
        let trace = Trace()
        PlaybackTrace.$record.withValue(trace.record) { engine.play() }
        try #require(await engine.waitUntilQuiescent(timeout: .seconds(15)))
        let second = engine.playbackStatistics
        let work = trace.snapshot.count { event in
            if case .preparation(_, _, _, _, let hit, _, _, _, _, _) = event { return !hit }
            return false
        }
        return "RAM 8 exact frames: first pass \(first.deliveredFrames), second pass \(second.deliveredFrames), uncached preparations \(work), \(engine.cacheUsageBytes) resident bytes"
    }

}

extension TextPlaybackProbe {
    @Test func exactBlurMatchesPausedRAMAndDeliveryPixels() async throws {
        let services = try EngineServices()
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let size = PixelSize(width: 256, height: 144)
        let rate = FrameRate.fps60
        let url = try TestMedia.makeMovie(in: directory, size: size, frameRate: rate, frameCount: 6, audio: false)
        let asset = try await services.media.importAsset(at: url)
        var comp = Composition(name: "Blur exactness", size: size, frameRate: rate, duration: rate.time(ofFrame: 6))
        var plate = Layer.footage(asset, in: comp)
        let first = BezierPath.rectangle(Rect(x: 4, y: 4, width: 157, height: 133))
        let last = BezierPath.rectangle(Rect(x: 102, y: 4, width: 157, height: 133))
        var mask = Mask(path: first)
        mask.path.keyframes = [Keyframe(time: .zero, value: .path(first)), Keyframe(time: comp.duration, value: .path(last))]
        plate.masks = [mask]
        plate.switches.hasMotionBlur = true
        var title = Layer.text(TextDocument(text: "Shutter", style: TextStyle(fontSize: 34)), position: Vec2(53, 78), in: comp)
        title.switches.hasMotionBlur = true
        title.transform.position.keyframes = [Keyframe(time: .zero, value: .vec2(Vec2(0, 70))),
                                              Keyframe(time: comp.duration, value: .vec2(Vec2(62, 82)))]
        comp.layers = [plate, title]
        var project = Project(name: "Blur exactness")
        project.assets = [asset]
        project.compositions = [comp]
        let time = rate.time(ofFrame: 3)
        let evaluator = services.mediaPlanning(for: project).evaluator(for: project)
        let final = try #require(evaluator.plan(comp.id, RenderRequest(time: time, intent: .final)))
        let preview = try #require(evaluator.plan(comp.id, RenderRequest(time: time)))
        let capped = try #require(evaluator.plan(comp.id, RenderRequest(time: time, shutterSampleLimit: 2)))
        #expect(final.shutter.count == 16 && preview.shutter == final.shutter && preview.key == final.key)
        #expect(capped.shutter.count == 2 && capped.key != final.key)
        let sources = try await services.gather(final, project: project, access: .exact)
        try await comparePairedShutter(project, time: time, sources: sources.sources, services: services)
        let reference = try await services.compositor.measuredRender(final, sources: sources.sources)
        #expect(reference.counts.shutterStacks == 16)
        let expected = try pixels(reference.frame)
        if let dir = ProcessInfo.processInfo.environment["PHASMA_PICTURE_DIR"] {
            let url = URL(fileURLWithPath: dir, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            if let image = PixelBuffers.cgImage(from: reference.frame.pixelBuffer),
               let writer = CGImageDestinationCreateWithURL(url.appendingPathComponent("p1-exact-shutter.png") as CFURL,
                                                            "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(writer, image, nil)
                #expect(CGImageDestinationFinalize(writer))
            }
        }
        let delivery = try DeliveryPlan(comp.id, project: project, range: comp.workArea,
                                        settings: RenderSettings(destination: .still(.png8)), services: services)
        services.compositor.purgeCaches()
        let delivered = try await delivery.picture(at: 3, services: services, background: nil, precise: false, context: WorkContext())
        #expect(try pixels(delivered) == expected)

        let engine = PreviewEngine(services: services, usesAudioDevice: false, clock: SteppedClock(end: comp.duration))
        engine.loops = false
        engine.setProject(project, compositionID: comp.id)
        engine.seek(to: time)
        try #require(await engine.waitUntilQuiescent(timeout: .seconds(15)))
        let paused = try await engine.frame(at: time)
        #expect(try pixels(paused) == expected)
        engine.purgeCache()
        let pictures = TracePictures()
        let observation = engine.observeFrames { pictures.record($0) }
        defer { observation.cancel() }
        for ram in [true, false] {
            if !ram {
                engine.seek(to: .zero)
                try #require(await engine.waitUntilQuiescent(timeout: .seconds(15)))
            }
            pictures.clear()
            let trace = Trace()
            PlaybackTrace.$record.withValue(trace.record) {
                if ram { engine.cacheAndPlay() } else { engine.play() }
            }
            try #require(await engine.waitUntilQuiescent(timeout: .seconds(15)))
            #expect(engine.playbackStatistics.deliveredFrames == 6)
            #expect(engine.playbackStatistics.cacheHitFraction == 1)
            #expect(engine.playbackStatistics.preparationMilliseconds == nil)
            let shown = try #require(pictures.frame(at: time))
            #expect(shown.key == preview.key)
            #expect(try pixels(shown.frame) == expected)
            for case .preparation(_, _, let cap, let samples, let hit, _, let gather, _, let encode, let gpu) in trace.snapshot {
                #expect(cap == nil && samples == 16 && hit && gather == 0 && encode == 0 && gpu == 0)
            }
        }
    }

    private func comparePairedShutter(_ project: Project, time: MediaTime, sources: SourceFrames, services: EngineServices) async throws {
        for masked in [false, true] {
            for reversed in [false, true] {
                var scene = project
                if !masked { scene.compositions[0].layers[0].masks = [] }
                if reversed { scene.compositions[0].layers.reverse() }
                let evaluator = services.mediaPlanning(for: scene).evaluator(for: scene)
                let plan = try #require(evaluator.plan(scene.compositions[0].id, RenderRequest(time: time, shutterSampleLimit: 4)))
                let precise = RenderOptions(highPrecision: true)
                services.compositor.purgeCaches()
                let whole = try await FrameEncoder.$usesShutterPair.withValue(false) {
                    try await services.compositor.measuredRender(plan, sources: sources, options: precise)
                }
                #expect(whole.counts.shutterStacks == plan.shutter.count)
                services.compositor.purgeCaches()
                let paired = try await services.compositor.measuredRender(plan, sources: sources, options: precise)
                let cached = try await services.compositor.measuredRender(plan, sources: sources, options: precise)
                #expect(paired.counts.shutterPairs == 1)
                let a = try halfPixels(whole.frame)
                let b = try halfPixels(paired.frame)
                #expect(b == (try halfPixels(cached.frame)))
                let maximum = zip(a, b).reduce(0.0) { max($0, abs(Float($1.0) - Float($1.1))) }
                #expect(maximum <= 1.0 / 1024, "masked \(masked), reversed \(reversed)")
            }
        }
    }

    private func halfPixels(_ frame: VideoFrame) throws -> [Float16] {
        let buffer = frame.pixelBuffer
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var pixels: [Float16] = []
        pixels.reserveCapacity(frame.size.width * frame.size.height * 4)
        for y in 0..<frame.size.height {
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: Float16.self)
            pixels.append(contentsOf: UnsafeBufferPointer(start: row, count: frame.size.width * 4))
        }
        return pixels
    }

    private func pixels(_ frame: VideoFrame) throws -> Data {
        let buffer = frame.pixelBuffer
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var bytes = Data(capacity: frame.size.width * frame.size.height * 4)
        for y in 0..<frame.size.height {
            bytes.append(base.advanced(by: y * stride).assumingMemoryBound(to: UInt8.self), count: frame.size.width * 4)
        }
        return bytes
    }

    private final class SteppedClock: PreviewClock, @unchecked Sendable {
        private let lock = NSLock()
        private let end: MediaTime
        private var position = MediaTime.zero
        private var prepared: Set<MediaTime> = []

        init(end: MediaTime) { self.end = end }
        var time: MediaTime { lock.withLock { position } }
        func start(at time: MediaTime) { lock.withLock { position = time; prepared.removeAll() } }
        func stop() {}
        func didPrepareFrame(for deadline: MediaTime) { lock.withLock { _ = prepared.insert(deadline) } }
        func wait(until time: MediaTime) async throws {
            let limit = ContinuousClock.now + .seconds(10)
            while !lock.withLock({ time == end || prepared.remove(time) != nil }) {
                guard ContinuousClock.now < limit else { throw PhasmaError("The playback clock did not receive a picture for its deadline.") }
                try await Task.sleep(for: .milliseconds(2))
            }
            lock.withLock { position = time }
        }
    }

    private final class TracePictures: @unchecked Sendable {
        private let lock = NSLock()
        private var frames: [MediaTime: PreviewFrame] = [:]
        func record(_ frame: PreviewFrame) { lock.withLock { frames[frame.time] = frame } }
        func frame(at time: MediaTime) -> PreviewFrame? { lock.withLock { frames[time] } }
        func clear() { lock.withLock { frames.removeAll() } }
    }
}
