import Dispatch
import Synchronization

/// Synchronous media framework calls can wait on work that needs another thread. Keep them
/// off Swift's cooperative pool, and bound the number of blocking calls across media libraries.
enum MediaWorkQueues {
    private static let pictures = (0..<2).map { PictureExecutor(index: $0) }
    static let sound = DispatchQueue(label: "Phasma.media.sound", qos: .utility)
    static let peaks = DispatchQueue(label: "Phasma.media.peaks", qos: .utility)
    static let thumbnails = DispatchQueue(label: "Phasma.media.thumbnails", qos: .utility)
    static let inspection = DispatchQueue(label: "Phasma.media.inspection", qos: .utility)
    static let proxy = DispatchQueue(label: "Phasma.media.proxy", qos: .utility)

    static func pictureExecutor(for identity: Int) -> PictureExecutor {
        pictures[Int(UInt(bitPattern: identity) % UInt(pictures.count))]
    }
}

/// Each decoder stays on one serial lane for its lifetime. Playback and scrub jobs can raise
/// the lane's QoS when they share a warm decoder with utility read-ahead.
final class PictureExecutor: SerialExecutor {
    private let queue: DispatchQueue

    init(index: Int) {
        queue = DispatchQueue(label: "Phasma.media.picture.\(index)", qos: .utility, autoreleaseFrequency: .workItem)
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let qos: DispatchQoS = job.priority > JobPriority(.utility) ? .userInitiated : .utility
        let job = UnownedJob(job)
        queue.async(qos: qos, flags: .enforceQoS) {
            job.runSynchronously(on: self.asUnownedSerialExecutor())
        }
    }
}

extension DispatchQueue {
    /// Run a synchronous block on a media queue, propagating cancellation into its inner loop.
    func mediaRead<Value: Sendable>(
        _ read: @escaping @Sendable (_ checkCancellation: () throws -> Void) throws -> Value
    ) async throws -> Value {
        let cancellation = MediaReadCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                async(qos: qos, flags: .enforceQoS) {
                    continuation.resume(with: Result {
                        try cancellation.check()
                        let value = try read(cancellation.check)
                        try cancellation.check()
                        return value
                    })
                }
            }
        } onCancel: {
            cancellation.cancelled.store(true, ordering: .relaxed)
        }
    }
}

private final class MediaReadCancellation: Sendable {
    let cancelled = Atomic(false)

    func check() throws {
        if cancelled.load(ordering: .relaxed) { throw CancellationError() }
    }
}
