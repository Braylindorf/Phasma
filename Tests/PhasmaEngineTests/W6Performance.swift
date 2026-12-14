import Foundation
import PhasmaAudio
import PhasmaCore
import PhasmaMedia
import PhasmaTestSupport
import Testing
@testable import PhasmaEngine

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PHASMA_W6_BENCH"] == "1"))
struct W6Performance {
    @Test func preview() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let services = try EngineServices()
        let plate = try await services.media.importAsset(at: TestMedia.makeStill(in: directory, size: .hd1080))
        let tone = try await services.media.importAsset(at: TestMedia.makeTone(in: directory, seconds: 10))
        var (project, composition) = benchmarkProject(plate: plate, tone: tone)
        let rate = composition.frameRate
        composition.workArea = .zero
        project.compositions[0] = composition

        // Use a preallocated surface to measure planner, decoder lookup, cache and delivery overhead
        // independently of the stand-in compositor's Core Graphics fill cost.
        let surface = VideoFrame(pixelBuffer: try TestMedia.makeFrame(index: 0, size: .hd1080), time: .zero)
        let states = Mailbox<PreviewStatus>(), shown = Mailbox<PreviewFrame>()
        let engine = PreviewEngine(services: services, usesAudioDevice: false, clock: nil) {
            VideoFrame(pixelBuffer: surface.pixelBuffer, time: $0.time)
        }
        let statusObservation = engine.observeStatus { states.send($0) }
        let frameObservation = engine.observeFrames { shown.send($0) }
        engine.setProject(project, compositionID: composition.id)
        _ = await shown.first { _ in true }
        let fillStart = ContinuousClock.now
        for index in 0..<300 { _ = try await engine.frame(at: rate.time(ofFrame: index)) }
        let fill = milliseconds(since: fillStart)
        var changed = project
        changed.compositions[0].backgroundColor = .white
        let beforeEdit = ContinuousClock.now
        engine.setProject(changed, compositionID: composition.id, changes: ChangeSet(from: project, to: changed))
        _ = await states.first { _ in engine.cacheStates(in: 0..<300).allSatisfy { $0 == .cached } }
        let rekey = milliseconds(since: beforeEdit)
        print("W6 BENCH M1 planner+source+cache 300 frames: \(fill) ms, \(300_000 / fill) fps; rekey: \(rekey) ms")
        frameObservation.cancel()
        statusObservation.cancel()

        let actual = PreviewEngine(services: services, usesAudioDevice: false)
        let actualFrames = Mailbox<PreviewFrame>()
        let active = actual.observeFrames { actualFrames.send($0) }
        actual.setProject(project, compositionID: composition.id)
        _ = await actualFrames.first { _ in true }
        var warmTimes: [Double] = [], coldTimes: [Double] = []
        for index in 0..<30 {
            let time = rate.time(ofFrame: index)
            actual.purgeCache()
            var start = ContinuousClock.now
            actual.seek(to: time)
            _ = await actualFrames.first { $0.time == time }
            coldTimes.append(milliseconds(since: start))
            start = .now
            actual.seek(to: time)
            _ = await actualFrames.first { $0.time == time }
            warmTimes.append(milliseconds(since: start))
        }
        func p95(_ values: [Double]) -> Double { values.sorted()[max(0, Int(ceil(Double(values.count) * 0.95)) - 1)] }
        print("W6 BENCH M1 seek p95 (30 seeks): warm \(p95(warmTimes)) ms, cold \(p95(coldTimes)) ms")
        active.cancel()

        let full = try await memory(project, composition: composition, resolution: .full, services: services)
        let half = try await memory(project, composition: composition, resolution: .half, services: services)
        print("W6 BENCH cache per second (30 unique frames): full \(full) bytes, half \(half) bytes")
    }

    @Test func mixer() throws {
        let id = UUID()
        let sampleRate = 48_000.0
        let source = TestMedia.toneSource(seconds: 1, sampleRate: sampleRate)
        let duration = MediaTime(seconds: 1)
        let spans = (0..<8).map { index in
            AudioSpan(assetID: id, range: TimeRange(start: .zero, duration: duration),
                      rate: index < 6 ? 1 : 0.75,
                      levels: [AudioLevelPoint(time: .zero, left: -3, right: -6),
                               AudioLevelPoint(time: duration, left: -12, right: 0)])
        }
        let mixer = AudioMixer()
        mixer.setProgram(AudioProgram(plan: AudioPlan(duration: duration, spans: spans), sources: [id: source]))
        let l = UnsafeMutablePointer<Float>.allocate(capacity: 512), r = UnsafeMutablePointer<Float>.allocate(capacity: 512)
        l.initialize(repeating: 0, count: 512)
        r.initialize(repeating: 0, count: 512)
        defer { l.deallocate(); r.deallocate() }
        [l, r].withUnsafeBufferPointer { channels in
            mixer.render(from: 0, frameCount: 512, into: channels)
            let start = ContinuousClock.now
            for i in 0..<1000 { mixer.render(from: Int64(i % 90 * 512), frameCount: 512, into: channels) }
            print("W6 BENCH mix 8 spans, 512 samples: \(milliseconds(since: start) / 1000) ms/buffer")
        }
    }

    @Test func exports() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let services = try EngineServices()
        let (project, id) = movingSquareProject()
        let span = TimeRange(start: .zero, duration: MediaTime(seconds: 0.4))
        var formats = VideoCodec.allCases.map { codec -> (String, String, RenderSettings) in
            let ext = codec == .h264 || codec == .hevc ? "mp4" : "mov"
            let movie = ExportSettings(container: ext == "mp4" ? .mp4 : .mov, videoCodec: codec, includeAudio: false)
            return (codec.rawValue, ext, RenderSettings(movie: movie))
        }
        formats += [("GIF", "gif", RenderSettings(destination: .gif))]
        for type: RenderSettings.ImageFormat in [.png8, .png16, .tiff, .jpeg, .openEXR] {
            formats.append(("sequence-\(type.rawValue)", "frames", RenderSettings(destination: .imageSequence(type))))
        }
        for type: RenderSettings.AudioFormat in [.wav, .aiff, .aac] {
            formats.append((type.rawValue, type == .aac ? "m4a" : type.rawValue, RenderSettings(destination: .audio(type))))
        }
        for (name, ext, settings) in formats {
            let destination = directory.appendingPathComponent(name + "." + ext)
            let start = ContinuousClock.now
            do {
                try await Exporter.export(compositionID: id, project: project, range: span, settings: settings, to: destination, services: services)
                let time = milliseconds(since: start)
                print("W6 BENCH export \(name): \(time) ms (\(span.duration.seconds * 1000 / time)× real time)")
            } catch {
                Issue.record("Export \(name): \(error.localizedDescription)")
            }
        }
    }

    private func memory(_ project: Project, composition: Composition, resolution: PreviewResolution,
                        services: EngineServices) async throws -> Int64 {
        let engine = PreviewEngine(services: services, usesAudioDevice: false)
        engine.resolution = resolution
        engine.setProject(project, compositionID: composition.id)
        for index in 0..<30 {
            _ = try await engine.frame(at: composition.frameRate.time(ofFrame: index), scale: resolution.scale)
        }
        return engine.cacheUsageBytes
    }

    private func benchmarkProject(plate: MediaAsset, tone: MediaAsset) -> (Project, Composition) {
        let duration = MediaTime(seconds: 10)
        var composition = Composition(name: "Motion typography", size: .hd1080, duration: duration)
        let shape = ShapeLayerData.simple(ShapeItem(type: .rectangle, properties: ["size": .vec2(80, 64)]), fill: .white)
        func animate(_ layer: Layer, number: Int) -> Layer {
            var frame = layer
            let x = 120 + Double(number % 8) * 216
            let y = 120 + Double(number / 8) * 100
            frame.transform.position = AnimatedProperty(.vec2(Vec2(x, y)), keyframes: [
                Keyframe(time: .zero, value: .vec2(Vec2(x, y))),
                Keyframe(time: duration, value: .vec2(Vec2(x + 120, y + 150))),
            ], isSpatial: true)
            return frame
        }
        for index in 0..<12 {
            let layer = Layer.text(TextDocument(text: "Motion type \(index)"),
                                   position: Vec2(Double(index % 4) * 420 + 130, Double(index / 4) * 180 + 180), in: composition)
            composition.layers.append(index < 4 ? animate(layer, number: index) : layer)
        }
        let matte = composition.layers[0].id
        for index in 0..<24 {
            var layer = animate(.shape(shape, in: composition), number: index)
            if index < 4 { layer.matte = TrackMatte(layerID: matte) }
            composition.layers.append(layer)
        }
        for index in 0..<8 {
            let solid = Layer.solid(color: RGBAColor(red: 0.5, green: 0.2, blue: 0.4),
                                    size: PixelSize(width: 128, height: 96), in: composition)
            composition.layers.append(animate(solid, number: index + 24))
        }
        var nested = Composition(name: "Shapes", size: PixelSize(width: 400, height: 240), duration: duration)
        nested.layers = (0..<6).map { animate(.shape(shape, in: nested), number: $0) }
        for index in 0..<2 {
            composition.layers.append(Layer(name: "Nested \(index)", source: .precomp(compositionID: nested.id), outPoint: duration))
        }
        var adjustment = Layer.adjustment(in: composition)
        adjustment.effects = [EffectInstance(typeID: "blur.gaussian", params: ["radius": .number(8)])]
        composition.layers += [adjustment, Layer.footage(plate, in: composition), Layer.footage(tone, in: composition)]
        var project = Project()
        project.compositions = [composition, nested]
        project.assets = [plate, tone]
        return (project, composition)
    }

    private func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: .now).components
        return Double(duration.seconds) * 1000 + Double(duration.attoseconds) * 1e-15
    }
}
