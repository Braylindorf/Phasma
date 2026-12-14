import CoreGraphics
import Foundation
import ImageIO
import PhasmaCore
import PhasmaMedia
import Vision

// The persisted result consists entirely of source-time measurements.
private struct StoredTrack: Codable {
    struct Sample: Codable {
        let time: MediaTime
        let center: Vec2
        let confidence: Double
    }

    let samples: [Sample]
    let lossReason: String?

    init(_ result: TrackResult) {
        samples = result.samples.map { Sample(time: $0.time, center: $0.center, confidence: $0.confidence) }
        lossReason = result.lossReason
    }

    var result: TrackResult {
        TrackResult(samples: samples.map { TrackSample(time: $0.time, center: $0.center, confidence: $0.confidence) },
                    lossReason: lossReason)
    }
}

extension EngineServices {
    func trackRegion(_ request: TrackRequest, progress: @escaping @Sendable (Double) -> Void) async throws -> TrackResult {
        try await analysis.run {
            try Task.checkCancellation()
            guard let video = request.asset.info.video, request.asset.kind == .video else {
                throw PhasmaError("Motion tracking needs movie footage.")
            }
            guard request.range.start >= .zero, request.range.end <= request.asset.info.duration,
                  request.range.contains(request.seedTime) else {
                throw PhasmaError("The tracking range must be inside the movie and include the starting frame.")
            }
            guard !video.displaySize.isEmpty else { throw PhasmaError("The movie has no display size.") }
            let region = TrackCoordinates(size: video.displaySize).normalised(request.region)
            guard !request.region.isEmpty, Self.containsTrackingRegion(region) else {
                throw PhasmaError("The tracking region must be inside the picture.")
            }
            progress(0)
            do {
                let movie = try self.media.analysisMovie(for: request.asset)
                let key = Self.trackKey(request, video: video, movie: movie)
                let file = self.media.trackCacheFile(for: key)
                let cached = self.analysis.tracks.value(for: key.description)
                    ?? (try? JSONDecoder().decode(StoredTrack.self, from: Data(contentsOf: file)).result)
                if let cached, !cached.samples.isEmpty {
                    try Task.checkCancellation()
                    self.rememberTrack(cached, key: key)
                    progress(1)
                    return cached
                }
                let result = try await Self.follow(movie, request: request, video: video, region: region, progress: progress)
                try Task.checkCancellation()
                // A changed original should never publish an analysis under a different file revision.
                if (try? self.media.originalFingerprint(for: request.asset)) == movie.fingerprint {
                    self.rememberTrack(result, key: key)
                    if let data = try? JSONEncoder().encode(StoredTrack(result)) {
                        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try? data.write(to: file, options: .atomic)
                        self.media.enforceDiskCacheBudget()
                    }
                }
                try Task.checkCancellation()
                progress(1)
                return result
            } catch {
                try Task.checkCancellation()
                if let error = error as? PhasmaError { throw error }
                throw PhasmaError("“\(request.asset.name)” could not be read for motion tracking.")
            }
        }
    }

    private func rememberTrack(_ result: TrackResult, key: ContentKey) {
        analysis.tracks.store(result, for: key.description, cost: result.samples.count * MemoryLayout<TrackSample>.stride)
    }

    private static func trackKey(_ request: TrackRequest, video: VideoStreamInfo, movie: AnalysisMovie) -> ContentKey {
        var hash = ContentHasher()
        hash.combine("Vision object tracking 3")
        hash.combine(movie.fingerprint)
        hash.combine(video.displaySize)
        hash.combine(video.rotationDegrees)
        hash.combine(request.region.x)
        hash.combine(request.region.y)
        hash.combine(request.region.width)
        hash.combine(request.region.height)
        hash.combine(request.seedTime)
        hash.combine(request.range.start)
        hash.combine(request.range.end)
        return hash.finalize()
    }

    private static func follow(_ movie: AnalysisMovie, request: TrackRequest, video: VideoStreamInfo,
                               region: CGRect, progress: @Sendable (Double) -> Void) async throws -> TrackResult {
        let seedFrame = try await movie.frame(at: request.seedTime)
        let seedTime = seedFrame.time
        let first = min(seedTime, request.range.start)
        let times = try await movie.frameTimes(in: TimeRange(start: first, end: request.range.end))
        // The decoder's timestamp for the seed and the file's own list of frame times can differ by a
        // rounding of the track's timescale: take the listed frame nearest the decoded one.
        let half = video.frameRate.frameDuration.seconds / 2
        guard let seed = times.indices.min(by: { abs((times[$0] - seedTime).seconds) < abs((times[$1] - seedTime).seconds) }),
              abs((times[seed] - seedTime).seconds) <= half else {
            throw PhasmaError("The starting frame could not be read for motion tracking.")
        }
        let orientation: CGImagePropertyOrientation = switch video.rotationDegrees {
        case 90: .right
        case 180: .down
        case 270: .left
        default: .up
        }
        let coordinates = TrackCoordinates(size: video.displaySize)
        let refinement = TrackRefinement(seedFrame, region: request.region, displaySize: video.displaySize, orientation: orientation)
        var done = 1
        var lossReasons: [String] = []

        func followDirection(backwards: Bool) async throws -> [TrackSample] {
            let count = backwards ? seed : times.count - seed - 1
            guard count > 0 else { return [] }
            func index(for offset: Int) -> Int { backwards ? seed - 1 - offset : seed + 1 + offset }
            let handler = VNSequenceRequestHandler()
            var observation = VNDetectedObjectObservation(boundingBox: region)
            // Prime each independent direction on the same known-good image.
            let prime = VNTrackObjectRequest(detectedObjectObservation: observation)
            prime.trackingLevel = .accurate
            try handler.perform([prime], on: seedFrame.pixelBuffer, orientation: orientation)
            observation = (prime.results?.first as? VNDetectedObjectObservation) ?? observation
            var samples: [TrackSample] = []
            // Only the seed and the current analysis surface are retained here. Media's
            // warm random-access decoder handles backwards seeks within the original file.
            for offset in 0..<count {
                try Task.checkCancellation()
                let time = times[index(for: offset)]
                let frame = try await movie.frame(at: time)
                guard frame.time == time else {
                    throw PhasmaError("An original frame could not be decoded at its presentation time.")
                }
                try Task.checkCancellation()
                let step = VNTrackObjectRequest(detectedObjectObservation: observation)
                step.trackingLevel = .accurate
                try handler.perform([step], on: frame.pixelBuffer, orientation: orientation)
                try Task.checkCancellation()
                done += 1
                progress(Double(done) / Double(times.count + 1))
                let measured = step.results?.first as? VNDetectedObjectObservation
                let reason: String?
                if let measured, !containsTrackingRegion(measured.boundingBox) {
                    reason = "the region left the picture"
                } else if (measured?.confidence ?? 0) < 0.5 {
                    // Apple's confidence is normalised. Retain the last reliable position
                    // rather than baking uncertain guesses once confidence drops below half.
                    reason = "the subject could no longer be followed"
                } else { reason = nil }
                if let reason {
                    let displayTime = time + (request.asset.info.startTimecode ?? .zero)
                    lossReasons.append("at \(Timecode.string(for: displayTime, rate: video.frameRate)) because \(reason)")
                    return samples
                }
                guard let measured else { return samples }
                observation = measured
                let predicted = coordinates.center(measured.boundingBox)
                let refined = refinement?.center(in: frame, near: predicted, displaySize: video.displaySize) ?? predicted
                samples.append(TrackSample(time: time, center: refined, confidence: Double(measured.confidence)))
            }
            return samples
        }

        let forward = try await followDirection(backwards: false)
        let backward = try await followDirection(backwards: true)
        let loss = lossReasons.isEmpty ? nil : "The track was lost \(lossReasons.joined(separator: " and "))."
        return TrackResult(samples: backward.reversed()
                           + [TrackSample(time: seedTime, center: request.region.center, confidence: 1)] + forward,
                           lossReason: loss)
    }

    private static func containsTrackingRegion(_ rect: CGRect) -> Bool {
        // Vision reports Float coordinates, so tolerate roundoff at a picture edge.
        let epsilon = 1e-6
        return rect.width > 0 && rect.height > 0 && rect.minX >= -epsilon && rect.minY >= -epsilon
            && rect.maxX <= 1 + epsilon && rect.maxY <= 1 + epsilon
    }
}

private struct TrackCoordinates {
    let size: PixelSize

    func normalised(_ region: Rect) -> CGRect {
        CGRect(x: region.x / Double(size.width), y: 1 - region.maxY / Double(size.height),
               width: region.width / Double(size.width), height: region.height / Double(size.height))
    }

    func center(_ rect: CGRect) -> Vec2 {
        Vec2(rect.midX * Double(size.width), (1 - rect.midY) * Double(size.height))
    }
}
