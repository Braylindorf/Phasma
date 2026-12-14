// OWNER: Authoring workstream (B2). Background jobs of the interface's own commands (imports, proxies,
// motion tracking) with their progress. `EditorSession.jobs` can only be added to inside the lead's
// contract file, so these live in `SessionExtras.jobs`; `allJobs` is both, for the status area.
import Foundation
import PhasmaCore

extension SessionExtras {
    func beginJob(_ job: SessionJob) { jobs.append(job) }

    /// Progress moves in whole percents, so observers hear at most a hundred changes per job.
    func updateJob(_ id: UUID, progress: Double) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        let value = (min(max(progress, 0), 1) * 100).rounded() / 100
        if jobs[i].progress != value { jobs[i].progress = value }
    }

    func endJob(_ id: UUID) { jobs.removeAll { $0.id == id } }
}

extension EditorSession {
    /// Every job in progress: the session's own (imports, exports) and the interface's (proxies,
    /// tracking, artwork), oldest first.
    public var allJobs: [SessionJob] { jobs + extras.jobs }
}
