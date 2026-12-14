// OWNER: lead (contract). The public API and its documented meaning are fixed.
import Foundation
import PhasmaCore

/// Everything the mixer needs to play a composition's sound: an immutable snapshot, built off the
/// audio thread whenever the composition changes and handed over in one step.
public struct AudioProgram: Sendable {
    public private(set) var sampleRate: Double = 48_000
    /// The composition's length in frames at \`sampleRate\`.
    public private(set) var frameCount: Int64 = 0
    let voices: [MixVoice]

    /// Silence.
    public init() { voices = [] }

    /// The sound of \`plan\`. \`sources\` holds the conformed audio of each asset by asset id (at the
    /// plan's sample rate); spans whose asset isn't in it yet are silent until a later program
    /// includes it. Honours each span's range, source position, rate (including backward) and level
    /// envelope.
    public init(plan: AudioPlan, sources: [UUID: any AudioSampleSource]) {
        guard plan.sampleRate.isFinite, (1...768_000).contains(plan.sampleRate) else { voices = []; return }
        sampleRate = plan.sampleRate
        let end = max(0, plan.duration.sampleIndex(at: plan.sampleRate))
        frameCount = end
        voices = plan.spans.compactMap { span in
            guard let source = sources[span.assetID] else { return nil }
            return MixVoice(span, source: source, rate: plan.sampleRate, end: end)
        }
    }
}

/// Mixes a composition's sound: reads the spans' samples, applies levels and sums them. The same
/// mixer serves live playback (called by \`AudioOutput\` on the audio thread) and export (called
/// directly, faster than realtime).
///
/// \`render\` and everything it calls run on the realtime audio thread: no allocation, no locks, no
/// Swift or Objective-C runtime calls that might allocate, no file system, no waiting. One consumer
/// calls \`render\` at a time; publications and meter reads may run on other threads.
public final class AudioMixer: @unchecked Sendable {
    public let sampleRate: Double
    public let channelCount: Int
    private let state: MixerState

    public init(sampleRate: Double = 48_000, channelCount: Int = 2) {
        self.sampleRate = sampleRate.isFinite && (1...768_000).contains(sampleRate) ? sampleRate : 48_000
        self.channelCount = max(channelCount, 1)
        state = MixerState(rate: self.sampleRate, channels: self.channelCount)
    }

    /// Swaps in a new program. Safe to call from any thread while \`render\` runs; takes effect at the
    /// next render call without a click.
    public func setProgram(_ program: AudioProgram) { state.publish(program) }

    /// Fills \`channels\` (one buffer of \`frameCount\` samples per output channel) with the mix starting
    /// at composition frame \`startFrame\`. Positions outside the program are silence.
    public func render(from startFrame: Int64, frameCount: Int, into channels: UnsafeBufferPointer<UnsafeMutablePointer<Float>>) {
        state.render(startFrame, frameCount, channels, smoothSwap: true)
    }

    /// Set before starting an output. Folds the input sample position into this half-open range
    /// after its upper boundary, while the output's presentation clock remains continuous.
    public func setPlaybackLoop(_ range: TimeRange?) {
        state.setLoop(range, rate: sampleRate)
    }

    func renderShuttle(_ start: Int64, _ count: Int, _ channels: UnsafeBufferPointer<UnsafeMutablePointer<Float>>) {
        state.render(start, count, channels, smoothSwap: false)
    }

    /// The highest absolute sample of each output channel since the last call (for the meters), then resets.
    public func takePeakLevels() -> [Float] { state.peaks.take() }
}

/// Plays a mixer through the Mac's sound output and keeps the clock playback follows: while sound is
/// playing, **the audio device's clock is the playback clock** and pictures are shown to match it.
public final class AudioOutput: @unchecked Sendable {
    public let mixer: AudioMixer
    private let transport: OutputTransport

    /// \`usesDevice\` false = keep time without opening a sound device (tests, exports, diagnostics).
    public init(mixer: AudioMixer, usesDevice: Bool = true) {
        self.mixer = mixer
        transport = OutputTransport(mixer, usesDevice)
    }

    /// Starts playing from composition time \`time\` at \`rate\` (1 = normal).
    public func start(at time: MediaTime, rate: Double = 1) throws {
        try transport.start(time, rate)
    }

    public func stop() { transport.stop() }

    public var isRunning: Bool { transport.clock.running.load(ordering: .acquiring) }

    /// True once the output's first sample has reached its presentation host time.
    public var isPresenting: Bool { transport.clock.isPresenting }

    /// The composition time being heard right now (the time of the sample leaving the speaker).
    /// Holds its last value when stopped.
    public var currentTime: MediaTime { transport.clock.time() }

    /// Output volume, 0…1.
    public var volume: Double {
        get { transport.level.value.load(ordering: .relaxed) }
        set { transport.level.value.store(newValue.isFinite ? min(max(newValue, 0), 1) : 0, ordering: .relaxed) }
    }
}

/// The sound effects Phasma has.
public enum AudioEffects {
    public static let descriptors: [EffectDescriptor] = []

    public static func registerDescriptors() { EffectCatalog.register(descriptors) }
}
