import Foundation
import PhasmaCore

/// Serializes audition renders to at most one in-flight render at a time so audition bursts
/// never fill the shared `RenderGate` ahead of interactive frames, while supporting immediate
/// cancellation of queued requests before they ever reach the gate or compositor.
final class AuditionQueue: @unchecked Sendable {
    private struct Waiter {
        let id: UInt64
        let continuation: CheckedContinuation<Void, any Error>
    }

    private enum EnqueueAction {
        case resumeNow(Result<Void, any Error>)
        case notifyEnqueued(Int, (@Sendable (Int) -> Void)?)
    }

    private let lock = NSLock()
    private var active = false
    private var nextID: UInt64 = 0
    private var waiters: [Waiter] = []
    private var enqueueHandler: (@Sendable (Int) -> Void)?

    var queuedCount: Int { lock.withLock { waiters.count } }
    var isActive: Bool { lock.withLock { active } }

    func setEnqueueHandler(_ handler: (@Sendable (Int) -> Void)?) {
        lock.withLock { enqueueHandler = handler }
    }

    func acquire(context: WorkContext) async throws {
        try Task.checkCancellation()
        try context.checkCancelled()

        let ticket: UInt64? = lock.withLock {
            if !active {
                active = true
                return nil
            }
            nextID &+= 1
            return nextID
        }
        guard let id = ticket else { return }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let action = enqueue(id: id, context: context, continuation: continuation)
                switch action {
                case .resumeNow(let result):
                    continuation.resume(with: result)
                case .notifyEnqueued(let count, let handler):
                    handler?(count)
                }
            }
        } onCancel: {
            let cancelled: CheckedContinuation<Void, any Error>? = lock.withLock {
                guard let index = waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return waiters.remove(at: index).continuation
            }
            cancelled?.resume(throwing: CancellationError())
        }
    }

    private func enqueue(id: UInt64, context: WorkContext, continuation: CheckedContinuation<Void, any Error>) -> EnqueueAction {
        lock.withLock {
            if Task.isCancelled || context.isCancelled() {
                return .resumeNow(.failure(CancellationError()))
            }
            if !active {
                active = true
                return .resumeNow(.success(()))
            }
            waiters.append(Waiter(id: id, continuation: continuation))
            return .notifyEnqueued(waiters.count, enqueueHandler)
        }
    }

    func release() {
        let next: CheckedContinuation<Void, any Error>? = lock.withLock {
            if !waiters.isEmpty {
                return waiters.removeFirst().continuation
            }
            active = false
            return nil
        }
        next?.resume()
    }
}
