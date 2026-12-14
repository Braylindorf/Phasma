// OWNER: Shell workstream (W8). Autosave and recovery. While there are unsaved changes, a snapshot of the
// project is written every few minutes: inside a saved project's package (`ProjectFile.autosave`, which
// never touches the manual save), or for an untitled project into the recovery folder. On launch, a
// snapshot newer than its saved project is offered back; recovering it is one undo step on top of the
// saved version, so Undo shows what the save had.
import Foundation
import PhasmaCore
import PhasmaMedia

/// A project that can be recovered.
public struct RecoverableProject: Hashable, Sendable, Identifiable {
    /// The snapshot package to read.
    public var snapshotURL: URL
    /// The saved project it belongs to (nil = it was never saved).
    public var savedURL: URL?
    public var name: String
    public var date: Date
    public var id: URL { snapshotURL }
}

@MainActor
public final class Autosave {
    public let session: EditorSession
    /// Where untitled projects' snapshots go.
    public let recoveryDirectory: URL
    public var interval: TimeInterval
    public var isEnabled: Bool
    private var observer: UUID?
    private(set) var timer: Timer?
    public private(set) var lastSnapshot: Date?

    public init(session: EditorSession, recoveryDirectory: URL = Autosave.defaultRecoveryDirectory, interval: TimeInterval = 5 * 60, isEnabled: Bool = true) {
        self.session = session
        self.recoveryDirectory = recoveryDirectory
        self.interval = interval
        self.isEnabled = isEnabled
    }

    public static var defaultRecoveryDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        return base.appending(path: "Phasma/Recovery", directoryHint: .isDirectory)
    }

    /// Arm once per batch of edits. Continuous editing never pushes the deadline back.
    public func start() {
        stop()
        guard isEnabled, interval > 0 else { return }
        observer = session.observeChanges { [weak self] change in
            guard case .committed = change.phase else { return }
            self?.scheduleIfNeeded()
        }
        scheduleIfNeeded()
    }

    private func scheduleIfNeeded() {
        guard session.hasUnsavedChanges else { cancelTimer(); return }
        guard timer == nil, isEnabled, interval > 0 else { return }
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.timer = nil
                do { try self.saveSnapshotIfNeeded() }
                catch {
                    self.session.statusMessage = error.localizedDescription
                    self.scheduleIfNeeded()
                }
            }
        }
        timer?.tolerance = interval / 10
    }

    private func cancelTimer() {
        timer?.invalidate()
        timer = nil
    }

    public func stop() {
        if let observer { session.removeChangeObserver(observer) }
        observer = nil
        cancelTimer()
    }

    /// The package an untitled project's snapshot goes to.
    func untitledSnapshotURL() -> URL {
        recoveryDirectory.appending(path: "\(session.project.id.uuidString).\(ProjectFile.fileExtension)", directoryHint: .isDirectory)
    }

    /// Writes a snapshot now if there are unsaved changes. Returns where it went.
    @discardableResult
    public func saveSnapshotIfNeeded() throws -> URL? {
        guard session.hasUnsavedChanges else { return nil }
        return try saveSnapshot()
    }

    @discardableResult
    public func saveSnapshot() throws -> URL {
        let project = session.project
        let target: URL
        if let saved = session.fileURL, FileManager.default.fileExists(atPath: saved.path) {
            try ProjectFile.autosave(project, to: saved)
            target = saved.appending(path: "Autosave")
        } else {
            target = untitledSnapshotURL()
            try FileManager.default.createDirectory(at: recoveryDirectory, withIntermediateDirectories: true)
            try ProjectFile.write(project, to: target)
        }
        cancelTimer()
        lastSnapshot = Date()
        return target
    }

    /// After a manual save: the snapshot for this project is no longer needed.
    public func discardSnapshots() {
        cancelTimer()
        if let saved = session.fileURL { try? FileManager.default.removeItem(at: saved.appending(path: "Autosave")) }
        try? FileManager.default.removeItem(at: untitledSnapshotURL())
    }

    /// Snapshots newer than their saved project: untitled ones in the recovery folder, and those
    /// inside `savedProjects` (recently opened files).
    public static func recoverable(in recoveryDirectory: URL = defaultRecoveryDirectory, savedProjects: [URL] = []) -> [RecoverableProject] {
        var found: [RecoverableProject] = []
        let fm = FileManager.default
        func modified(_ url: URL) -> Date? { try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        for url in (try? fm.contentsOfDirectory(at: recoveryDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        where url.pathExtension == ProjectFile.fileExtension {
            let name = (try? ProjectFile.read(from: url))?.name ?? "Untitled"
            found.append(RecoverableProject(snapshotURL: url, savedURL: nil, name: name, date: modified(url.appending(path: "project.json")) ?? .distantPast))
        }
        for saved in savedProjects {
            let snapshot = saved.appending(path: "Autosave")
            guard let snapshotDate = modified(snapshot.appending(path: "project.json")) else { continue }
            let savedDate = modified(saved.appending(path: "project.json")) ?? .distantPast
            if snapshotDate > savedDate {
                found.append(RecoverableProject(snapshotURL: snapshot, savedURL: saved, name: saved.deletingPathExtension().lastPathComponent, date: snapshotDate))
            }
        }
        return found.sorted { $0.date > $1.date }
    }

    /// Opens a recovered snapshot into `session`: the saved project first (when there is one), then the
    /// snapshot as one undoable step, "Recover Autosave". The project is then unsaved.
    public static func recover(_ item: RecoverableProject, into session: EditorSession) throws {
        let recovered: Project
        if let saved = item.savedURL {
            // Relative paths in a saved project's snapshot are based at the package root.
            recovered = try ProjectFile.readAutosave(in: saved)
            try session.open(saved)
        } else {
            recovered = try ProjectFile.read(from: item.snapshotURL)
        }
        session.edit("Recover Autosave") { $0 = recovered }
        if session.activeCompositionID == nil, let first = session.project.compositions.first?.id { session.activateComposition(first) }
        if item.savedURL == nil { try? FileManager.default.removeItem(at: item.snapshotURL) }
        session.statusMessage = "Recovered “\(item.name)” from \(item.date.formatted(date: .abbreviated, time: .shortened))."
    }
}
