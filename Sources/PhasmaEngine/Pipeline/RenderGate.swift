import Foundation
import PhasmaCore
import PhasmaRender

enum RenderUrgency: Int {
    case interactive, playback, export, utility
}

/// Shared by all previews and exporters using these services. Retains no surfaces of its own.
actor RenderGate {
    private struct Waiter {
        let urgency: RenderUrgency
        let continuation: CheckedContinuation<Void, Never>
    }

    private var queued: [Waiter] = []
    private var running = 0
    private var runningPreviews = 0
    private var previewSessions = 0

    var isIdle: Bool { queued.isEmpty && running == 0 && previewSessions == 0 }

    func beginPreview() { previewSessions += 1 }

    func endPreview() {
        previewSessions -= 1
        advance()
    }

    func run<T: Sendable>(urgency: RenderUrgency, _ render: @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        await withCheckedContinuation { continuation in
            let index = queued.firstIndex { $0.urgency.rawValue > urgency.rawValue } ?? queued.endIndex
            queued.insert(Waiter(urgency: urgency, continuation: continuation), at: index)
            advance()
        }
        defer {
            running -= 1
            if urgency != .export { runningPreviews -= 1 }
            advance()
        }
        try Task.checkCancellation()
        return try await render()
    }

    /// Playback may spend spare time on one exact frame. It never queues that work ahead of
    /// a frame the user is waiting for, and starts only when no command buffer is outstanding.
    func runIfIdle<T: Sendable>(_ render: @Sendable () async throws -> T) async throws -> T? {
        try Task.checkCancellation()
        guard running == 0, queued.isEmpty else { return nil }
        running += 1
        runningPreviews += 1
        defer {
            running -= 1
            runningPreviews -= 1
            advance()
        }
        return try await render()
    }

    private func advance() {
        while let next = queued.first {
            let hasPreview = previewSessions > 0 || runningPreviews > 0 || next.urgency != .export
            let cap = hasPreview ? 2 : 3
            guard running < cap else { return }
            running += 1
            if next.urgency != .export { runningPreviews += 1 }
            queued.removeFirst().continuation.resume()
        }
    }
}
