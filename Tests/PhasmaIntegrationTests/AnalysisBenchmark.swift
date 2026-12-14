import Foundation
import PhasmaCore
import PhasmaMedia
import PhasmaRender
import Synchronization
import Testing
@testable import PhasmaEngine

enum AnalysisBenchmark {
    static func measure(in directory: URL, metrics: inout [String: Double], errors: inout [String: String]) async {
        for (label, size) in [("1080p", PixelSize.hd1080), ("4K", .uhd4K)] {
            do {
                let values = try await track(in: directory.appending(path: label), size: size)
                for (key, value) in values { metrics["tracking.\(label).\(key)"] = value }
            } catch {
                errors["tracking.\(label)"] = error.localizedDescription
            }
        }
        do {
            metrics["waveform.nested_ms"] = try await nestedWaveform(in: directory)
        } catch {
            errors["waveform.nested"] = error.localizedDescription
        }
    }

    private static func track(in directory: URL, size: PixelSize) async throws -> [String: Double] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let media = MediaLibrary(cacheDirectory: directory.appending(path: "cache"))
        let services = EngineServices(media: media, compositor: try Compositor())
        let fixture = try await MovingTarget.make(in: directory, size: size, count: 60)
        let asset = try await media.importAsset(at: fixture.url)
        let seed = 25
        let decodeSize = try await media.analysisMovie(for: asset).frame(at: MovingTarget.rate.time(ofFrame: seed)).size
        let initial = benchmarkFootprint()
        let peak = Mutex(initial)
        let start = benchmarkNow()
        let result = try await services.track(fixture.request(asset, seed: seed)) { _ in
            peak.withLock { $0 = max($0, benchmarkFootprint()) }
        }
        let seconds = elapsed(since: start) / 1000
        guard result.samples.count == fixture.count, result.lossReason == nil else {
            throw PhasmaError(result.lossReason ?? "The tracker missed source frames.")
        }
        let maxError = result.samples.map {
            let expected = fixture.center(at: MovingTarget.rate.frameIndex(at: $0.time))
            return hypot(expected.x - $0.center.x, expected.y - $0.center.y)
        }.max() ?? 0
        let maximum = peak.withLock { $0 }
        return ["fps": Double(result.samples.count) / seconds, "width_px": Double(decodeSize.width),
                "height_px": Double(decodeSize.height), "peak_mib": Double(maximum) / 1_048_576,
                "uplift_mib": Double(maximum - initial) / 1_048_576, "max_error_px": maxError]
    }

    private static func nestedWaveform(in directory: URL) async throws -> Double {
        let media = MediaLibrary(cacheDirectory: directory.appending(path: "waveform-cache"))
        let services = EngineServices(media: media, compositor: try Compositor())
        var fixture = try await ClickTrackProject.make(in: directory, engine: services, seconds: 11)
        let nested = fixture.wrapInPrecomposition()
        // Measure the visible-range calculation with the source already conformed, as in the timeline.
        let source = try #require(fixture.project.assets.first)
        _ = try await media.audio(for: source, sampleRate: fixture.project.audioSampleRate)
        let range = TimeRange(start: .zero, duration: MediaTime(seconds: 10))
        let start = benchmarkNow()
        let peaks = await services.layerWaveform(layer: nested, in: fixture.rootID, project: fixture.project, range: range, columns: 1200)
        let elapsed = elapsed(since: start)
        guard peaks.count == 2, peaks.allSatisfy({ $0.count == 1200 && $0.contains(where: { $0.max > 0.9 }) }) else {
            throw PhasmaError("The nested waveform was empty.")
        }
        return elapsed
    }
}
