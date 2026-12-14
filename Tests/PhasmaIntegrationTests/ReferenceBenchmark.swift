import AppKit
import Darwin
import Foundation
import PhasmaCore
import PhasmaEval
import PhasmaTestSupport
@testable import PhasmaUI
import Testing
@testable import PhasmaEngine
@testable import PhasmaRender

@Suite(.serialized)
struct ReferenceBenchmark {
    @Test func releaseGate() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let output = environment["PHASMA_REFERENCE_OUTPUT"] else { return }
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        var result = BenchmarkResult()
        func save() throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(result).write(to: URL(fileURLWithPath: output), options: .atomic)
        }
        for kind in ReferenceComposition.Kind.allCases where environment["PHASMA_REFERENCE_ONLY"].map({ $0 == kind.rawValue }) ?? true {
            let name = kind.rawValue
            do {
                let services = try EngineServices()
                let reference = try await ReferenceComposition.make(kind, in: directory, services: services)
                try await services.compositor.warmUp()
                let full = try await uncached(reference, services: services, scale: 1)
                result.add(full, prefix: "\(name).full")
                if kind == .m2 {
                    let half = try await uncached(reference, services: services, scale: 0.5)
                    result.add(half, prefix: "\(name).half")
                }
                try save()

                services.compositor.purgeCaches()
                let preview = await playback(reference, services: services, resolution: kind == .m1 ? .full : .half)
                result.add(preview, prefix: name)
                try save()

                let scrub = try await scrubbing(reference, services: services, resolution: kind == .m1 ? .auto : .half)
                result.add(scrub, prefix: name)
                try save()

                if kind == .m1 {
                    let signature = try await SignatureEdit.run(reference, services: services)
                    result.add(signature.metrics, prefix: "M1.signature")
                    let cached = try await CachedPlaybackCheck.run(reference, services: services)
                    result.add(cached, prefix: "ram")
                }
                try save()

                let codecs: [VideoCodec] = kind == .m1 ? [.proRes4444, .proRes422, .h264, .hevc, .hevc10] : [.proRes4444]
                for codec in codecs {
                    do {
                        let filename = "\(name)-\(codec.rawValue).mov"
                        let target = directory.appendingPathComponent(filename)
                        let settings = ExportSettings(container: .mov, videoCodec: codec, audioCodec: .pcm16)
                        let start = benchmarkNow()
                        try await Exporter.export(compositionID: reference.composition.id, project: reference.project,
                                                  settings: settings, to: target, services: services)
                        result.metrics["\(name).export.\(codec.rawValue).realtime"] = 10_000 / elapsed(since: start)
                        try FileManager.default.removeItem(at: target)
                    } catch {
                        result.errors["\(name).export.\(codec.rawValue)"] = error.localizedDescription
                    }
                    try save()
                }
            } catch {
                result.errors[name] = error.localizedDescription
                try save()
            }
        }
        do {
            result.add(try await Self.editor(), prefix: "editor")
        } catch {
            result.errors["editor"] = error.localizedDescription
        }
        if environment["PHASMA_REFERENCE_ONLY"] == nil {
            await AnalysisBenchmark.measure(in: directory, metrics: &result.metrics, errors: &result.errors)
        }
        try save()
    }

    private func uncached(_ reference: ReferenceComposition, services: EngineServices, scale: Double) async throws -> [String: Double] {
        let project = reference.project
        let evaluator = services.mediaPlanning(for: project).evaluator(for: project)
        let comp = reference.composition
        var plans: [Double] = [], decodes: [Double] = [], encodes: [Double] = [], gpus: [Double] = [], totals: [Double] = []
        for index in -1..<ReferenceComposition.frameCount {
            let time = comp.frameRate.time(ofFrame: max(index, 0))
            let start = benchmarkNow()
            let request = RenderRequest(time: time, scale: scale)
            let plan = try #require(evaluator.plan(comp.id, request))
            let planned = benchmarkNow()
            let sources = try await services.gather(plan, project: project, access: .exact, originals: true)
            let gathered = benchmarkNow()
            guard plan.diagnostics.isEmpty, sources.missing.isEmpty else {
                throw PhasmaError((plan.diagnostics + sources.missing).map(\.message).joined(separator: " "))
            }
            let draw = try await services.compositor.measuredRender(plan, sources: sources.sources)
            guard index >= 0 else { continue }
            let planMS = elapsed(since: start, until: planned)
            plans.append(planMS)
            decodes.append(elapsed(since: planned, until: gathered))
            encodes.append(draw.encodeMilliseconds)
            gpus.append(draw.gpuMilliseconds)
            totals.append(planMS + draw.encodeMilliseconds)
        }
        return ["plan_ms": p95(plans), "sources_ms": p95(decodes), "encode_ms": p95(encodes),
                "gpu_ms": p95(gpus), "plan_and_encode_ms": p95(totals), "frames": Double(gpus.count)]
    }

    private func playback(_ reference: ReferenceComposition, services: EngineServices,
                          resolution: PreviewResolution) async -> [String: Double] {
        let engine = PreviewEngine(services: services, usesAudioDevice: false)
        engine.cacheBudgetBytes = 0
        engine.resolution = resolution
        engine.loops = false
        let (stream, continuation) = AsyncStream<Bool>.makeStream()
        let status = engine.observeStatus { continuation.yield($0.isPlaying) }
        let frames = PlaybackSamples()
        let picture = engine.observeFrames { frames.record($0) }
        defer { withExtendedLifetime((status, picture)) {} }
        engine.setProject(reference.project, compositionID: reference.composition.id)
        engine.play()
        var started = false
        for await playing in stream {
            if playing { started = true }
            if started && !playing { break }
        }
        engine.delivery.sync {}
        let metrics = frames.metrics(duration: reference.composition.duration.seconds)
        return metrics.merging(["dropped": Double(engine.currentStatus.droppedFrames)]) { _, status in status }
    }

    private func scrubbing(_ reference: ReferenceComposition, services: EngineServices,
                           resolution: PreviewResolution) async throws -> [String: Double] {
        let engine = PreviewEngine(services: services, usesAudioDevice: false, clock: nil,
                                   settle: { try await Task.sleep(for: .seconds(60)) })
        engine.cacheBudgetBytes = 0
        engine.resolution = resolution
        let (stream, output) = AsyncStream<(PreviewFrame, UInt64)>.makeStream()
        let observer = engine.observeFrames { output.yield(($0, benchmarkNow())) }
        defer { withExtendedLifetime(observer) {} }
        engine.setProject(reference.project, compositionID: reference.composition.id)
        var frames = stream.makeAsyncIterator()
        var drafts: [Double] = [], exact: [Double] = []
        for step in 1...30 {
            let index = (step * 113) % ReferenceComposition.frameCount
            let at = reference.composition.frameRate.time(ofFrame: index)
            for draft in [true, false] {
                let start = benchmarkNow()
                engine.seek(to: at, intent: draft ? .interactive : .preview)
                while let (frame, delivered) = await frames.next() {
                    guard frame.time == at, frame.isDraft == draft, delivered >= start else { continue }
                    if draft { drafts.append(elapsed(since: start, until: delivered)) }
                    else { exact.append(elapsed(since: start, until: delivered)) }
                    break
                }
            }
        }
        return ["scrub_draft_ms": p95(drafts), "scrub_exact_ms": p95(exact)]
    }

    @MainActor
    private static func editor() async throws -> [String: Double] {
        var comp = Composition(name: "1,000 Layers", size: .hd1080, duration: ReferenceComposition.duration)
        for index in 0..<1_000 {
            var layer = Layer.solid(name: "Tile \(index)", color: .white, size: PixelSize(width: 8, height: 8), in: comp)
            layer.transform.opacity.keyframes = (0..<20).map {
                Keyframe(time: FrameRate.fps30.time(ofFrame: $0 * 12), value: .number(Double($0 * 5)))
            }
            comp.layers.append(layer)
        }

        let session = EditorSession(services: try EngineServices(), usesAudioDevice: false)
        session.preview.cacheBudgetBytes = 0
        session.addComposition(comp)
        session.preview.setProject(session.project, compositionID: nil)
        let id = try #require(comp.layers.first?.id)
        var edit: [Double] = []
        for step in 1...100 {
            let start = benchmarkNow()
            let committed = session.editComposition("Move tile") {
                $0.updateLayer(id) { $0.transform.position = .vec2(Double(step), 100) }
            }
            edit.append(elapsed(since: start))
            guard committed else { throw PhasmaError("The benchmark edit was rejected.") }
        }
        var metrics = ["commit_ms": p95(edit)]

        let panel = TimelinePanelView(session: session)
        panel.rendersOffscreen = true
        panel.layoutSubtreeIfNeeded()
        guard panel.snapshotImage(scale: 1) != nil else {
            throw PhasmaError("The timeline benchmark could not initialize its canvases.")
        }
        var timeline: [Double] = []
        let cadence = ContinuousClock()
        var deadline = cadence.now
        for event in 1...120 {
            let start = benchmarkNow()
            panel.scroll(toY: CGFloat(event * 22))
            panel.layoutSubtreeIfNeeded()
            let input = elapsed(since: start)
            let canvases = panel.measureFrame()
            guard canvases.outline > 0, canvases.time > 0 else {
                throw PhasmaError("A timeline benchmark canvas could not draw.")
            }
            timeline.append(input + (canvases.outline + canvases.time) * 1000)
            deadline += .microseconds(8_333)
            try await cadence.sleep(until: deadline)
        }
        metrics["timeline_ms"] = p95(timeline)
        return metrics
    }
}

private struct BenchmarkResult: Codable {
    var metrics: [String: Double] = [:]
    var errors: [String: String] = [:]

    mutating func add(_ values: [String: Double], prefix: String) {
        for (key, value) in values where value.isFinite { metrics["\(prefix).\(key)"] = value }
    }
}

func benchmarkNow() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

func elapsed(since start: UInt64, until end: UInt64 = benchmarkNow()) -> Double {
    Double(end - start) / 1e6
}

private func p95(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return .nan }
    return values.sorted()[Int(ceil(0.95 * Double(values.count))) - 1]
}

private final class PlaybackSamples: @unchecked Sendable {
    private let lock = NSLock()
    private var indices = Set<Int>()
    private var peak: UInt64 = 0

    func record(_ frame: PreviewFrame) {
        lock.withLock {
            indices.insert(FrameRate.fps30.frameIndex(at: frame.time))
            peak = max(peak, benchmarkFootprint())
        }
    }

    func metrics(duration: Double) -> [String: Double] {
        lock.withLock {
            ["preview_fps": Double(indices.count) / duration, "preview_frames": Double(indices.count),
             "footprint_gb": peak > 0 ? Double(peak) / 1e9 : .nan]
        }
    }

}

func benchmarkFootprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? info.phys_footprint : 0
}
