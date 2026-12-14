// Program publication follows the retained-revision mailbox in BSuite KinemaAudio.
import Foundation
import PhasmaCore
import Synchronization

private final class MixRevision {
    let program: AudioProgram
    let number: UInt64

    init(_ program: AudioProgram, number: UInt64) {
        self.program = program
        self.number = number
    }
}

/// Publishers serialize with one another. One realtime consumer borrows a retained revision,
/// and acknowledges retirement only after the last read. Reclamation runs on a publisher.
final class MixerState {
    let peaks: PeakBank
    private let capacity = Planes.quantum
    private let control = NSLock()
    private let pending = Atomic<UnsafeRawPointer?>(nil)
    private let retired = Atomic<UInt64>(0)
    private let loop = Atomic<UInt128>(0)
    private var owners: [UInt64: MixRevision] = [:]
    private var serial: UInt64 = 0
    private var current: UnsafeRawPointer?
    private let scratch = UnsafeMutablePointer<Float>.allocate(capacity: MixVoice.readCapacity)
    private let gains = UnsafeMutablePointer<Float>.allocate(capacity: Planes.quantum)
    private let resampled = UnsafeMutablePointer<Float>.allocate(capacity: Planes.quantum)
    private let last: Planes
    private let held: Planes
    private let ramp: Int
    private var remaining = 0
    private var next: Int64?

    init(rate: Double, channels: Int) {
        peaks = PeakBank(channels)
        last = Planes(channels, capacity: 1)
        held = Planes(channels, capacity: 1)
        ramp = max(1, Int(rate * 0.004))
        scratch.initialize(repeating: 0, count: MixVoice.readCapacity)
        gains.initialize(repeating: 0, count: Planes.quantum)
        resampled.initialize(repeating: 0, count: Planes.quantum)
    }

    deinit {
        scratch.deallocate()
        gains.deallocate()
        resampled.deallocate()
    }

    private func borrow(_ pointer: UnsafeRawPointer) -> MixRevision {
        Unmanaged<MixRevision>.fromOpaque(pointer).takeUnretainedValue()
    }

    // End the temporary strong borrow before publishing an acknowledgement.
    @inline(never)
    private func revisionNumber(_ pointer: UnsafeRawPointer) -> UInt64 { borrow(pointer).number }

    func publish(_ program: AudioProgram) {
        control.withLock {
            serial &+= 1
            let revision = MixRevision(program, number: serial)
            owners[serial] = revision
            let address = UnsafeRawPointer(Unmanaged.passUnretained(revision).toOpaque())
            if let displaced = pending.exchange(address, ordering: .acquiringAndReleasing) {
                owners[borrow(displaced).number] = nil
            }
            let done = retired.load(ordering: .acquiring)
            owners = owners.filter { $0.key > done }
        }
    }

    func setLoop(_ range: TimeRange?, rate: Double) {
        guard let range, !range.isEmpty else { loop.store(0, ordering: .releasing); return }
        let start = UInt128(UInt64(bitPattern: range.start.sampleIndex(at: rate)))
        let end = UInt128(UInt64(bitPattern: range.end.sampleIndex(at: rate)))
        loop.store(start << 64 | end, ordering: .releasing)
    }

    func render(_ start: Int64, _ count: Int, _ channels: UnsafeBufferPointer<UnsafeMutablePointer<Float>>, smoothSwap: Bool) {
        guard count > 0 else { return }
        if let incoming = pending.exchange(nil, ordering: .acquiringAndReleasing) {
            let previous = current
            current = incoming
            if let previous {
                let number = revisionNumber(previous)
                retired.store(number, ordering: .releasing)
            }
            remaining = smoothSwap && next == start ? ramp : 0
            held.samples.update(from: last.samples, count: held.channels)
        } else if next != start {
            remaining = 0
        }

        let range = loop.load(ordering: .acquiring)
        let lower = Int64(bitPattern: UInt64(truncatingIfNeeded: range >> 64))
        let upper = Int64(bitPattern: UInt64(truncatingIfNeeded: range))
        next = start + Int64(count)
        var offset = 0
        while offset < count {
            let absolute = start + Int64(offset)
            let usesLoop = upper > lower
            let frame = usesLoop && absolute >= upper ? lower + (absolute - upper) % (upper - lower) : absolute
            let limit = min(capacity, count - offset)
            let length = usesLoop ? min(limit, Int(upper - frame)) : limit
            var channel = 0
            while channel < channels.count {
                (channels[channel] + offset).update(repeating: 0, count: length)
                channel += 1
            }
            if let current {
                let voices = borrow(current).program.voices
                var index = 0
                while index < voices.count {
                    voices[index].mix(frame, length, into: channels, offset: offset, scratch: scratch,
                                      gains: gains, resampled: resampled)
                    index += 1
                }
            }

            let fade = min(remaining, length)
            channel = 0
            while channel < min(channels.count, last.channels) {
                let dest = channels[channel] + offset
                var i = 0
                while i < fade {
                    let amount = Float(ramp - remaining + i + 1) / Float(ramp)
                    dest[i] = held[channel][0] + amount * (dest[i] - held[channel][0])
                    i += 1
                }
                last[channel][0] = dest[length - 1]
                peaks.observe(dest, length, channel)
                channel += 1
            }
            remaining -= fade
            offset += length
        }
    }
}
