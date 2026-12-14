#if DEBUG
import Darwin
import Foundation
import PhasmaAudio
import PhasmaCore
import Synchronization
import Testing

// libmalloc exports its diagnostic logger slot on macOS. The hook counts this synchronous
// test thread only, and is restored before Swift Testing receives the results.
private typealias MallocLogger = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
private let monitoredThread = Atomic<mach_port_t>(0)
private let allocations = Atomic<Int>(0)
private let recordAllocation: MallocLogger = { flags, _, _, _, _, _ in
    if flags & 2 != 0, monitoredThread.load(ordering: .relaxed) == pthread_mach_thread_np(pthread_self()) {
        allocations.wrappingAdd(1, ordering: .relaxed)
    }
}

@Suite struct MixerAllocationTests {
    @Test func warmRealtimeRenderAllocatesNothing() throws {
        let slot = try #require(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger"))
            .assumingMemoryBound(to: MallocLogger?.self)
        let earlier = slot.pointee
        try #require(earlier == nil, "The allocation test needs exclusive use of libmalloc's diagnostic hook.")
        let id = UUID()
        let duration = MediaTime(seconds: 1)
        let source = MemoryAudioSource(sampleRate: 48_000, channels: [[Float](repeating: 0.5, count: 48_000)])
        let span = AudioSpan(assetID: id, range: TimeRange(start: .zero, duration: duration),
                             sourceStart: MediaTime(seconds: 0.5), rate: -0.75,
                             levels: [AudioLevelPoint(time: .zero, left: -6, right: 0),
                                      AudioLevelPoint(time: duration, left: 0, right: -6)])
        let mixer = AudioMixer()
        let program = AudioProgram(plan: AudioPlan(duration: duration, spans: [span]), sources: [id: source])
        mixer.setProgram(program)
        let left = UnsafeMutablePointer<Float>.allocate(capacity: 512)
        let right = UnsafeMutablePointer<Float>.allocate(capacity: 512)
        left.initialize(repeating: 0, count: 512)
        right.initialize(repeating: 0, count: 512)
        defer { left.deallocate(); right.deallocate() }
        let result = [left, right].withUnsafeBufferPointer { channels -> (calibration: Int, render: Int) in
            mixer.render(from: 0, frameCount: 512, into: channels)
            mixer.setProgram(program)
            let thread = pthread_mach_thread_np(pthread_self())
            slot.pointee = recordAllocation
            defer {
                monitoredThread.store(0, ordering: .relaxed)
                slot.pointee = earlier
            }
            monitoredThread.store(thread, ordering: .relaxed)
            if let probe = malloc(149) { free(probe) }
            let calibration = allocations.exchange(0, ordering: .relaxed)
            var index = 1
            while index <= 8 {
                mixer.render(from: Int64(index * 512), frameCount: 512, into: channels)
                index += 1
            }
            return (calibration, allocations.exchange(0, ordering: .relaxed))
        }
        #expect(result.calibration >= 1)
        #expect(result.render == 0)
    }
}
#endif
