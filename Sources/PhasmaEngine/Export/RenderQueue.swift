// Frozen jobs and the single runner follow the BSuite KinemaEngine export queue.
import Foundation
import Observation
import PhasmaCore

/// One frozen composition delivery and its current state.
public struct RenderJob: Identifiable, Sendable {
    public enum State: Hashable, Sendable {
        case queued, rendering, paused, completed, cancelled, failed
    }

    public let id: UUID
    public let compositionID: UUID
    public let range: TimeRange?
    public let settings: RenderSettings
    public let destination: URL
    public fileprivate(set) var state: State
    public fileprivate(set) var progress: Double
    public fileprivate(set) var error: String?
    fileprivate let project: Project
    fileprivate var checkpoint: SequenceCheckpoint?
}

/// An observable queue with one running delivery. Image sequences keep their staged frames
/// when paused. Movies restart their writer from the same frozen snapshot. Completed deliveries
/// remain in the list.
@MainActor @Observable
public final class RenderQueue {
    public private(set) var jobs: [RenderJob] = []
    public private(set) var isRunning = false
    private let services: EngineServices
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var active: UUID?
    @ObservationIgnored private var lastProgress: Double = 0

    public init(services: EngineServices) { self.services = services }

    /// Adds a frozen snapshot. If the queue is running, it will be picked up in list order.
    @discardableResult
    public func add(compositionID: UUID, project: Project, range: TimeRange? = nil, settings: RenderSettings,
                    to destination: URL) -> UUID {
        let id = UUID()
        jobs.append(RenderJob(id: id, compositionID: compositionID, range: range, settings: settings, destination: destination,
                              state: .queued, progress: 0, error: nil, project: project))
        runNext()
        return id
    }

    /// Cancels staging work for this job, if any, and removes it from the list.
    public func remove(_ id: UUID) {
        cancel(id)
        jobs.removeAll { $0.id == id }
    }

    /// Moves a job to the given zero-based list position.
    public func move(_ id: UUID, to index: Int) {
        guard let source = jobs.firstIndex(where: { $0.id == id }) else { return }
        let job = jobs.remove(at: source)
        jobs.insert(job, at: max(0, min(index, jobs.count)))
    }

    public func start() {
        isRunning = true
        runNext()
    }

    public func pause() {
        isRunning = false
        guard let active, let index = jobs.firstIndex(where: { $0.id == active }), jobs[index].state == .rendering else { return }
        jobs[index].state = .paused
        if jobs[index].checkpoint == nil {
            jobs[index].error = "This format restarts from the first frame when resumed."
        }
        worker?.cancel()
    }

    public func cancel(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }),
              [.queued, .rendering, .paused].contains(jobs[index].state) else { return }
        jobs[index].state = .cancelled
        jobs[index].checkpoint = nil
        if active == id { worker?.cancel() }
    }

    public func retry(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }),
              [.cancelled, .failed, .paused].contains(jobs[index].state) else { return }
        jobs[index].state = .queued
        jobs[index].progress = 0
        jobs[index].error = nil
        jobs[index].checkpoint = nil
        runNext()
    }

    private func runNext() {
        guard isRunning, worker == nil else { return }
        guard let index = jobs.firstIndex(where: { $0.state == .queued || $0.state == .paused }) else {
            isRunning = false
            return
        }
        if case .imageSequence = jobs[index].settings.destination, jobs[index].checkpoint == nil {
            jobs[index].checkpoint = SequenceCheckpoint(beside: jobs[index].destination)
        }
        if jobs[index].checkpoint == nil { jobs[index].progress = 0 }
        let job = jobs[index]
        active = job.id
        lastProgress = job.progress
        jobs[index].state = .rendering
        jobs[index].error = nil
        worker = Task.detached(priority: .userInitiated) { [weak self, services] in
            let error: String?
            do {
                try await Exporter.export(compositionID: job.compositionID, project: job.project, range: job.range,
                                          settings: job.settings, to: job.destination, services: services,
                                          context: WorkContext(progress: { [weak self] amount in
                    Task { @MainActor in self?.progress(amount, id: job.id) }
                }), checkpoint: job.checkpoint)
                error = nil
            } catch let failure {
                error = failure.localizedDescription
            }
            await self?.finished(job.id, error: error)
        }
    }

    private func progress(_ amount: Double, id: UUID) {
        guard id == active, amount >= lastProgress + 0.01,
              let index = jobs.firstIndex(where: { $0.id == id && $0.state == .rendering }) else { return }
        lastProgress = amount
        jobs[index].progress = amount
    }

    private func finished(_ id: UUID, error: String?) {
        if let index = jobs.firstIndex(where: { $0.id == id && $0.state == .paused }),
           let checkpoint = jobs[index].checkpoint {
            jobs[index].progress = checkpoint.progress
        }
        if let index = jobs.firstIndex(where: { $0.id == id && (error == nil || $0.state == .rendering) }) {
            jobs[index].state = error == nil ? .completed : .failed
            jobs[index].error = error
            jobs[index].checkpoint = nil
            if error == nil { jobs[index].progress = 1 }
        }
        worker = nil
        active = nil
        runNext()
    }

    deinit { worker?.cancel() }
}
