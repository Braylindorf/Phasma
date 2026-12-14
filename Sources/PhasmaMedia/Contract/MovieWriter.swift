// OWNER: lead (contract). Public signatures and documented behavior are fixed. Media owns the implementation.
@preconcurrency import AVFoundation
import Foundation
import VideoToolbox
import PhasmaCore
import Synchronization
import PrismColorVideo

/// Writes a movie file: the destination of an export. Pictures and sound are appended in order; the
/// writer encodes and interleaves them.
///
/// One task drives a writer: its methods must not be called concurrently.
///
/// Callers may append picture and sound in any proportion (a second of sound ahead, or all of one
/// first): the writer queues sound itself and interleaves the two, so an append never waits on data
/// that only the *other* kind of append could supply.
public final class MovieWriter: @unchecked Sendable {
    public let url: URL
    public let settings: ExportSettings
    public let size: PixelSize
    public let frameRate: FrameRate
    public let audioSampleRate: Double
    public let audioChannelCount: Int

    private let writer: AVAssetWriter
    private var timecode: MovieTimecode?
    private var video: AVAssetWriterInput.PixelBufferReceiver?
    private var audio: AVAssetWriterInput.SampleBufferReceiver?
    private var audioFramesWritten: Int64 = 0
    private var lastPicture: MediaTime?
    private var transfer: EncoderTransfer?
    private var finished = false
    private var videoClosed = false, audioClosed = false
    private let interrupted = Atomic<Bool>(false)

    /// Opens `url` for writing, replacing any file there. `size` and `frameRate` are those of the
    /// frames that will be appended (the caller has already applied `settings.size`/`frameRate`).
    public convenience init(url: URL, settings: ExportSettings, size: PixelSize, frameRate: FrameRate,
                audioSampleRate: Double = 48_000, audioChannelCount: Int = 2) throws {
        try self.init(url: url, settings: settings, size: size, frameRate: frameRate, audioSampleRate: audioSampleRate,
                      audioChannelCount: audioChannelCount, transform: .identity, colorProperties: VideoColorBridge.colorProperties(
                        for: Rec709ExportTagging.bt709.export().signal), startTimecode: .zero)
    }

    /// Writes a QuickTime timecode track starting at the timeline frame number.
    public convenience init(url: URL, settings: ExportSettings, size: PixelSize, frameRate: FrameRate,
                            audioSampleRate: Double = 48_000, audioChannelCount: Int = 2, startTimecode: MediaTime) throws {
        try self.init(url: url, settings: settings, size: size, frameRate: frameRate, audioSampleRate: audioSampleRate,
                      audioChannelCount: audioChannelCount, transform: .identity, colorProperties: VideoColorBridge.colorProperties(
                        for: Rec709ExportTagging.bt709.export().signal), startTimecode: startTimecode)
    }

    init(url: URL, settings: ExportSettings, size: PixelSize, frameRate: FrameRate,
         audioSampleRate: Double, audioChannelCount: Int, transform: CGAffineTransform, colorProperties: [String: String], startTimecode: MediaTime? = nil) throws {
        self.url = url
        self.settings = settings
        self.size = size
        self.frameRate = frameRate
        self.audioSampleRate = audioSampleRate
        self.audioChannelCount = audioChannelCount
        guard settings.includeAudio || settings.includeVideo, !settings.includeVideo || !size.isEmpty,
              !settings.includeAudio || ((1...32).contains(audioChannelCount) && audioSampleRate.isFinite &&
                (1...384000).contains(audioSampleRate) && audioSampleRate.rounded() == audioSampleRate) else {
            throw PhasmaError("The export settings have no usable picture or sound format.")
        }
        let both = settings.includeAudio && settings.includeVideo
        let type: AVFileType = settings.container == .mp4 ? .mp4 : .mov
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true else {
                    throw PhasmaError("The movie destination must be a regular file.")
                }
                try FileManager.default.removeItem(at: url)
            }
            writer = try AVAssetWriter(outputURL: url, fileType: type)
        } catch {
            throw MovieWriteIssue(issue: .classify(error), operation: "create the movie", name: url.lastPathComponent)
        }
        writer.shouldOptimizeForNetworkUse = type == .mp4
        writer.movieTimeScale = MediaTime.cmTimescale
        if settings.includeVideo {
            let codec: AVVideoCodecType = switch settings.videoCodec {
            case .h264: .h264
            case .hevc, .hevc10: .hevc
            case .proRes422: .proRes422
            case .proRes422HQ: .proRes422HQ
            case .proRes422LT: .proRes422LT
            case .proRes422Proxy: .proRes422Proxy
            case .proRes4444: .proRes4444
            }
            var output: [String: Any] = [AVVideoCodecKey: codec, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height]
            output[AVVideoPixelAspectRatioKey] = [AVVideoPixelAspectRatioHorizontalSpacingKey: 1, AVVideoPixelAspectRatioVerticalSpacingKey: 1]
            output[AVVideoCleanApertureKey] = [AVVideoCleanApertureWidthKey: size.width, AVVideoCleanApertureHeightKey: size.height,
                AVVideoCleanApertureHorizontalOffsetKey: 0, AVVideoCleanApertureVerticalOffsetKey: 0]
            if !colorProperties.isEmpty { output[AVVideoColorPropertiesKey] = colorProperties }
            output[AVVideoEncoderSpecificationKey] = [kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true]
            if settings.videoCodec == .h264 || settings.videoCodec == .hevc || settings.videoCodec == .hevc10 {
                let bitRate = settings.videoBitRate ?? Self.defaultBitRate(size: size, frameRate: frameRate, codec: settings.videoCodec)
                guard bitRate > 0 else { throw PhasmaError("The video bit rate must be positive.") }
                var properties: [String: Any] = [
                    AVVideoAverageBitRateKey: bitRate, AVVideoMaxKeyFrameIntervalDurationKey: 2,
                    AVVideoAllowFrameReorderingKey: true, AVVideoExpectedSourceFrameRateKey: frameRate.fps,
                    kVTCompressionPropertyKey_DataRateLimits as String: [max(1, bitRate / 4), 1],
                ]
                if settings.videoCodec == .h264 {
                    properties[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
                    properties[AVVideoH264EntropyModeKey] = AVVideoH264EntropyModeCABAC
                } else {
                    properties[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main_AutoLevel
                    properties[kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality as String] = true
                }
                if settings.videoCodec == .hevc10 { properties[AVVideoProfileLevelKey] = kVTProfileLevel_HEVC_Main10_AutoLevel }
                output[AVVideoCompressionPropertiesKey] = properties
            }
            if settings.videoCodec == .proRes4444 {
                output[AVVideoCompressionPropertiesKey] = [
                    kVTCompressionPropertyKey_AlphaChannelMode as String: kVTAlphaChannelMode_PremultipliedAlpha,
                ]
            }
            guard writer.canApply(outputSettings: output, forMediaType: .video) else { throw PhasmaError("The selected container cannot hold this video format.") }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: output)
            input.expectsMediaDataInRealTime = false
            if both { input.mediaDataLocation = .sparselyInterleavedWithMainMediaData }
            input.transform = transform
            input.mediaTimeScale = MediaTime.cmTimescale
            guard writer.canAdd(input) else { throw PhasmaError("The video encoder is unavailable.") }
            video = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
            if let startTimecode, type == .mov { timecode = try MovieTimecode(writer, video: input, rate: frameRate, start: startTimecode) }
        }
        if settings.includeAudio {
            var output: [String: Any] = [AVSampleRateKey: audioSampleRate, AVNumberOfChannelsKey: audioChannelCount]
            switch settings.audioCodec {
            case .aac:
                output[AVFormatIDKey] = kAudioFormatMPEG4AAC
                output[AVEncoderBitRateKey] = settings.audioBitRate
            case .pcm16, .pcm24:
                output[AVFormatIDKey] = kAudioFormatLinearPCM
                output[AVLinearPCMBitDepthKey] = settings.audioCodec == .pcm16 ? 16 : 24
                output[AVLinearPCMIsFloatKey] = false
                output[AVLinearPCMIsBigEndianKey] = false
                output[AVLinearPCMIsNonInterleaved] = false
            }
            let sink = writer
            guard sink.canApply(outputSettings: output, forMediaType: .audio) else { throw PhasmaError("The selected container cannot hold this audio format.") }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: output)
            input.expectsMediaDataInRealTime = false
            if both { input.mediaDataLocation = .sparselyInterleavedWithMainMediaData }
            guard sink.canAdd(input) else { throw PhasmaError("The audio encoder is unavailable.") }
            audio = sink.inputReceiver(for: input)
        }
        guard writer.startWriting() else { throw failure() }
        writer.startSession(atSourceTime: .zero)
    }

    /// A sensible bit rate for delivery when the person hasn't chosen one.
    public static func defaultBitRate(size: PixelSize, frameRate: FrameRate, codec: VideoCodec) -> Int {
        let pixelsPerSecond = Double(max(0, size.width)) * Double(max(0, size.height)) * frameRate.fps
        let bitsPerPixel = codec == .h264 ? 0.10 : 0.065
        return Int(max(1_000_000, min(Double(Int32.max), pixelsPerSecond * bitsPerPixel)))
    }

    /// Appends the next picture, to be shown at `time` (from zero). Frames must arrive in time order.
    /// Waits while the encoder is busy.
    public func append(_ frame: VideoFrame, at time: MediaTime) async throws {
        guard let video else { return }
        guard !finished, frame.size == size, time >= .zero, lastPicture.map({ time > $0 }) ?? true else {
            throw PhasmaError("Movie frames must match the export dimensions and arrive in increasing time order.")
        }
        let buffer: CVPixelBuffer
        if frame.pixelFormat == PixelFormats.rgba16Float || (settings.videoCodec == .hevc10 && frame.pixelFormat != PixelFormats.yuv10) {
            if transfer == nil { transfer = try EncoderTransfer(size, codec: settings.videoCodec) }
            guard let transfer else { throw PhasmaError("The encoder pixel converter is unavailable.") }
            buffer = try transfer.convert(frame.pixelBuffer)
        } else { buffer = frame.pixelBuffer }
        try await video.append(CVReadOnlyPixelBuffer(unsafeBuffer: buffer), with: time.cmTime)
        lastPicture = time
    }

    /// Appends the next block of sound: one array per channel, all the same length, at `audioSampleRate`.
    /// Blocks follow one another with no gaps, starting at time zero.
    public func append(audio channels: [[Float]]) async throws {
        guard let audio, let frames = channels.first?.count, frames > 0 else { return }
        guard !finished, channels.allSatisfy({ $0.count == frames }) else {
            throw PhasmaError("Audio channels must have equal lengths in each export block.")
        }
        var interleaved = [Float](repeating: 0, count: frames * audioChannelCount)
        for channel in 0..<audioChannelCount {
            let source = channels[min(channel, channels.count - 1)]
            for frame in 0..<frames { interleaved[frame * audioChannelCount + channel] = source[frame] }
        }
        var description = AudioStreamBasicDescription(
            mSampleRate: audioSampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * audioChannelCount), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * audioChannelCount),
            mChannelsPerFrame: UInt32(audioChannelCount), mBitsPerChannel: 32, mReserved: 0)
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &description, layoutSize: 0, layout: nil,
                                       magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        let byteCount = interleaved.count * MemoryLayout<Float>.size
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
                                           blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                           dataLength: byteCount, flags: 0, blockBufferOut: &block)
        guard let format, let block else { throw PhasmaError("Couldn't prepare sound for “\(url.lastPathComponent)”.") }
        interleaved.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: byteCount) }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: frames,
            presentationTimeStamp: CMTime(value: audioFramesWritten, timescale: Int32(audioSampleRate)),
            packetDescriptions: nil, sampleBufferOut: &sample)
        guard let sample else { throw PhasmaError("Couldn't prepare sound for “\(url.lastPathComponent)”.") }
        audioFramesWritten += Int64(frames)
        try await audio.append(CMReadySampleBuffer(unsafeBuffer: sample))
    }

    /// Finishes all tracks and closes the interleaved movie.
    public func finish() async throws {
        try await finish(videoEnd: lastPicture.map { $0 + frameRate.frameDuration })
    }

    /// Finishes with an explicit half-open video endpoint for exports cut between frame boundaries.
    public func finish(videoEnd: MediaTime?) async throws {
        guard !finished else { throw PhasmaError("The movie writer is already closed.") }
        guard video == nil || videoEnd != nil else { cancel(); throw PhasmaError("The movie has no video frames.") }
        finished = true
        if let videoEnd {
            let audioEnd = MediaTime(sample: audioFramesWritten, sampleRate: audioSampleRate)
            try await timecode?.finish(duration: videoEnd.cmTime)
            writer.endSession(atSourceTime: max(videoEnd, audioEnd).cmTime)
        }
        if !videoClosed { video?.finish() }
        if !audioClosed { audio?.finish() }
        await writer.finishWriting()
        guard writer.status == .completed else { throw failure() }
    }

    /// Drives both inputs independently so that encoder backpressure on one input cannot
    /// prevent the other from making progress. Each producer has exclusive use of its input.
    public func appendInterleaved(
        context: WorkContext = WorkContext(),
        pictures: @escaping @Sendable (@Sendable (VideoFrame, MediaTime) async throws -> Void) async throws -> Void,
        sound: @escaping @Sendable (@Sendable ([[Float]]) async throws -> Void) async throws -> Void
    ) async throws {
        try context.checkCancelled()
        // WorkContext is also used by callers without a cancellable Swift task. Wake the writer
        // if their cancellation arrives while both inputs are suspended on encoder backpressure.
        let cancellation = Task.detached(priority: .utility) {
            while !Task.isCancelled {
                if context.isCancelled() {
                    self.interrupt()
                    return
                }
                do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
            }
        }
        defer { cancellation.cancel() }
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    do {
                        try await pictures { try await self.append($0, at: $1) }
                        if !self.interrupted.load(ordering: .acquiring) { self.video?.finish() }
                        self.videoClosed = true
                    } catch {
                        self.interrupt()
                        throw error
                    }
                }
                group.addTask {
                    do {
                        try await sound { try await self.append(audio: $0) }
                        if !self.interrupted.load(ordering: .acquiring) { self.audio?.finish() }
                        self.audioClosed = true
                    } catch {
                        self.interrupt()
                        throw error
                    }
                }
                try await group.waitForAll()
            }
        } onCancel: {
            self.interrupt()
        }
    }

    private func interrupt() {
        if !interrupted.exchange(true, ordering: .acquiringAndReleasing), writer.status == .writing {
            writer.cancelWriting()
        }
    }

    /// Stops and deletes the partial file.
    public func cancel() {
        finished = true
        interrupt()
        try? FileManager.default.removeItem(at: url)
        // A fast-start MP4 is assembled in a sidecar ("name.mp4.sb-…") next to the destination, and a
        // cancelled writer leaves it behind.
        let folder = url.deletingLastPathComponent()
        let prefix = url.lastPathComponent + ".sb-"
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    private func failure() -> MovieWriteIssue {
        MovieWriteIssue(issue: writer.error.map(OutputWriteIssue.classify) ?? .other,
                        operation: "encode the movie", name: url.lastPathComponent)
    }
}

