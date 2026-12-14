@preconcurrency import AVFoundation
import Foundation
import PhasmaCore

extension Exporter {
    static func writeAudio(_ plan: DeliveryPlan, type: RenderSettings.AudioFormat, to url: URL,
                           services: EngineServices, context: WorkContext) async throws {
        guard plan.audioEnd > plan.audioStart else {
            throw PhasmaError("The export range contains no sound samples.")
        }
        let requiredExtension = type == .aac ? "m4a" : type.rawValue
        guard url.pathExtension.lowercased() == requiredExtension || (type == .aiff && url.pathExtension.lowercased() == "aif") else {
            throw PhasmaError("Use the .\(requiredExtension) extension for this sound format.")
        }
        var settings: [String: Any] = [AVSampleRateKey: plan.sampleRate, AVNumberOfChannelsKey: 2]
        if type == .aac {
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
            settings[AVEncoderBitRateKey] = plan.settings.movie.audioBitRate
        } else {
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = plan.settings.movie.audioCodec == .pcm16 ? 16 : 24
            settings[AVLinearPCMIsBigEndianKey] = type == .aiff
            settings[AVLinearPCMIsFloatKey] = false
            settings[AVLinearPCMIsNonInterleaved] = false
        }
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096),
              let samples = buffer.floatChannelData else { throw PhasmaError("The sound export buffer is unavailable.") }
        try await plan.audioBlocks(services: services, context: context) { channels in
            let count = channels[0].count
            buffer.frameLength = AVAudioFrameCount(count)
            for (index, channel) in channels.enumerated() {
                channel.withUnsafeBufferPointer {
                    if let base = $0.baseAddress { samples[index].update(from: base, count: count) }
                }
            }
            try file.write(from: buffer)
        }
    }
}
