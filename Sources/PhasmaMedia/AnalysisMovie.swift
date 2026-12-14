@preconcurrency import AVFoundation
import CryptoKit
import PhasmaCore

/// A short-lived reader for analysis. Its decoder is independent of the shared picture cache.
package struct AnalysisMovie: Sendable {
    private let asset: MediaAsset
    private let scope: FileScope
    private let decoder: AssetDecoder
    package let fingerprint: ContentKey

    init(_ source: MediaAsset) throws {
        guard source.kind == .video, let video = source.info.video, !ImageFrames.handles(video) else {
            throw PhasmaError("Motion tracking needs movie footage.")
        }
        let scope = FileScope(source)
        fingerprint = try MediaFileFingerprint(url: scope.url).key
        self.scope = scope
        var asset = source
        asset.url = scope.url
        asset.interpretation = MediaInterpretation()
        // Keep HD sources native. UHD sources preserve the same field of view at half resolution.
        if max(video.displaySize.width, video.displaySize.height) > 1920 {
            let scale = 1920.0 / Double(max(video.displaySize.width, video.displaySize.height))
            asset.info.video?.encodedSize = video.encodedSize.scaled(by: scale)
            asset.info.video?.displaySize = video.displaySize.scaled(by: scale)
        }
        self.asset = asset
        decoder = AssetDecoder(asset, footageQueue: nil)
    }

    /// Actual presentation timestamps, including variable-rate footage and movie edits.
    package func frameTimes(in range: TimeRange) async throws -> [MediaTime] {
        let movie = AVURLAsset(url: scope.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await movie.loadTracks(withMediaType: .video).first else {
            throw PhasmaError("“\(asset.name)” has no picture.")
        }
        // Compressed samples carry the media's own timestamps. A movie whose frames are stored out of
        // display order (most H.264 and HEVC footage) starts its media a frame or two late and has an
        // edit that moves it back to zero: decoded frames are stamped in the movie's time, so take the
        // edit's offset off here or the two never agree.
        var shift = CMTime.zero
        if let segment = try await track.load(.segments).first(where: { !$0.isEmpty }) {
            let offset = segment.timeMapping.source.start - segment.timeMapping.target.start
            if offset.isNumeric { shift = offset }
        }
        return try await MediaWorkQueues.inspection.mediaRead { [shift, scope] checkCancellation in
            defer { withExtendedLifetime(scope) {} }
            return try Self.readTimes(movie, track: track, range: range, shift: shift, checkCancellation: checkCancellation)
        }
    }

    private static func readTimes(_ movie: AVURLAsset, track: AVAssetTrack, range: TimeRange, shift: CMTime,
                                  checkCancellation: () throws -> Void) throws -> [MediaTime] {
        let reader = try AVAssetReader(asset: movie)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        // A little either side, so the frames at the ends aren't lost to the offset.
        reader.timeRange = CMTimeRange(start: max(.zero, range.start.cmTime - CMTime(seconds: 1, preferredTimescale: 600)),
                                       end: range.end.cmTime + shift + CMTime(seconds: 1, preferredTimescale: 600))
        guard reader.startReading() else { throw PhasmaError("The tracking reader could not start.") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var times: [MediaTime] = []
        while true {
            try checkCancellation()
            guard let packet = output.copyNextSampleBuffer() else { break }
            guard packet.numSamples > 0, packet.presentationTimeStamp.isNumeric else { continue }
            // Compressed sample buffers can contain more than one presentation timestamp.
            for timing in try packet.sampleTimingInfos() where timing.presentationTimeStamp.isNumeric {
                let time = MediaTime(timing.presentationTimeStamp - shift)
                if range.contains(time) { times.append(time) }
            }
        }
        guard reader.status == .completed else { throw PhasmaError("The tracking reader could not read the movie.") }
        times.sort()
        var next = 0
        for index in times.indices {
            let time = times[index]
            if next == 0 || times[next - 1] != time {
                times[next] = time
                next += 1
            }
        }
        times.removeSubrange(next...)
        return times
    }

    package func frame(at time: MediaTime) async throws -> VideoFrame {
        try await decoder.read(time, keyframe: false, hit: { nil }, save: { _, _ in })
    }
}

extension MediaLibrary {
    package func analysisMovie(for asset: MediaAsset) throws -> AnalysisMovie {
        try AnalysisMovie(asset)
    }

    package func trackCacheFile(for key: ContentKey) -> URL {
        // Match the disk budget's published derivative naming scheme.
        let name = SHA256.hash(data: Data(key.description.utf8)).map { String(format: "%02x", $0) }.joined()
        return cacheDirectory.appending(path: "Tracking").appending(path: name + ".json")
    }

    package func enforceDiskCacheBudget() { cachePolicy.enforce(in: cacheDirectory) }
}
