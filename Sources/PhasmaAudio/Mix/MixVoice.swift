import Accelerate
import Foundation
import PhasmaCore

struct MixVoice: Sendable {
    struct Level: Sendable {
        let frame: Double
        let gain: SIMD2<Double>
    }

    let source: any AudioSampleSource
    let first: Int64
    let last: Int64
    let origin: Double
    let sourceStart: Double
    let step: Double
    let levels: [Level]
    let channelCount: Int
    let kernel: SampleKernel?
    static let readCapacity = 4096

    init?(_ span: AudioSpan, source: any AudioSampleSource, rate: Double, end: Int64) {
        guard span.rate.isFinite, source.sampleRate.isFinite, source.sampleRate > 0, source.channelCount > 0 else { return nil }
        let origin = Double(span.range.start.ticks) * rate / Double(MediaTime.ticksPerSecond)
        self.origin = origin
        first = max(0, MediaTime.mulDiv(span.range.start.ticks, Int64(rate.rounded()), MediaTime.ticksPerSecond, rounding: .up))
        last = min(end, MediaTime.mulDiv(span.range.end.ticks, Int64(rate.rounded()), MediaTime.ticksPerSecond, rounding: .up))
        guard last > first else { return nil }
        self.source = source
        channelCount = source.channelCount
        sourceStart = Double(span.sourceStart.ticks) * source.sampleRate / Double(MediaTime.ticksPerSecond)
        step = span.rate * source.sampleRate / rate
        guard step.isFinite else { return nil }
        let aligned = abs(step) == 1 && abs((sourceStart - origin * step).rounded() - (sourceStart - origin * step)) < 1e-9
        kernel = aligned ? nil : SampleKernel(speed: abs(step))
        levels = span.levels.map {
            Level(frame: Double($0.time.ticks) * rate / Double(MediaTime.ticksPerSecond),
                  gain: SIMD2($0.left.isFinite ? $0.left : -120, $0.right.isFinite ? $0.right : -120))
        }
    }

    private func position(_ frame: Int64) -> Double {
        sourceStart + (Double(frame) - origin) * step
    }

    func mix(_ start: Int64, _ count: Int, into output: UnsafeBufferPointer<UnsafeMutablePointer<Float>>,
             offset: Int, scratch: UnsafeMutablePointer<Float>, gains: UnsafeMutablePointer<Float>,
             resampled: UnsafeMutablePointer<Float>) {
        let begin = max(start, first), end = min(start + Int64(count), last)
        guard begin < end else { return }
        let n = Int(end - begin)
        let at = offset + Int(begin - start)
        let initial = position(begin), final = initial + Double(n - 1) * step
        guard initial.isFinite, final.isFinite,
              max(abs(initial), abs(final)) < Double(Int64.max / 2) else { return }
        // Swift's generic Range iterator allocates in an unoptimized callback.
        var c = 0
        while c < output.count {
            let channel = min(c, channelCount - 1)
            if let kernel {
                interpolate(initial, final, count: n, channel: channel, kernel: kernel, scratch: scratch, out: resampled)
            } else {
                source.read(channel: channel, from: Int64(min(initial, final).rounded()), count: n, into: resampled)
                if step < 0 { vDSP_vrvrs(resampled, 1, vDSP_Length(n)) }
            }

            let destination = output[c] + at
            if levels.isEmpty {
                vDSP_vadd(resampled, 1, destination, 1, destination, 1, vDSP_Length(n))
            } else {
                envelope(begin, n, channel: c == 0 ? 0 : 1, into: gains)
                vDSP_vma(resampled, 1, gains, 1, destination, 1, destination, 1, vDSP_Length(n))
            }
            c += 1
        }
    }

    private func interpolate(_ start: Double, _ end: Double, count: Int, channel: Int, kernel: SampleKernel,
                             scratch: UnsafeMutablePointer<Float>, out: UnsafeMutablePointer<Float>) {
        let base = Int64(floor(min(start, end))) - Int64(kernel.radius)
        let samples = Int64(floor(max(start, end))) - base + Int64(kernel.radius) + 1
        let contiguous = samples <= Self.readCapacity
        if contiguous { source.read(channel: channel, from: base, count: Int(samples), into: scratch) }
        kernel.table.withUnsafeBufferPointer { coefficients in
            guard let table = coefficients.baseAddress else { return }
            var i = 0
            while i < count {
                let position = start + Double(i) * step
                let integral = floor(position)
                let first = Int64(integral) - Int64(kernel.radius)
                let phase = Int(((position - integral) * Double(kernel.phases)).rounded())
                if !contiguous { source.read(channel: channel, from: first, count: kernel.taps, into: scratch) }
                let input = contiguous ? scratch + Int(first - base) : scratch
                vDSP_dotpr(input, 1, table + phase * kernel.taps, 1, out + i, vDSP_Length(kernel.taps))
                i += 1
            }
        }
    }

    private func envelope(_ start: Int64, _ count: Int, channel: Int, into output: UnsafeMutablePointer<Float>) {
        var low = 0, high = levels.count
        while low < high {
            let middle = (low + high) / 2
            if levels[middle].frame <= Double(start) { low = middle + 1 }
            else { high = middle }
        }
        var next = low
        var offset = 0
        while offset < count {
            let frame = Double(start + Int64(offset))
            while next < levels.count, levels[next].frame <= frame { next += 1 }
            let previous = levels[max(0, next - 1)]
            let target = levels[min(next, levels.count - 1)]
            let length = next == levels.count ? count - offset : min(count - offset, max(1, Int(min(Double(count), ceil(target.frame - frame)))))
            let slope = next > 0 && target.frame > previous.frame ? (target.gain[channel] - previous.gain[channel]) / (target.frame - previous.frame) : 0
            var level = previous.gain[channel] + (slope == 0 ? 0 : (frame - previous.frame) * slope)
            let ratio = pow(10, slope / 20)
            var gain = pow(10, level / 20)
            var i = 0
            while i < length {
                output[offset + i] = level <= -120 ? 0 : Float(gain)
                level += slope
                gain *= ratio
                i += 1
            }
            offset += length
        }
    }
}
