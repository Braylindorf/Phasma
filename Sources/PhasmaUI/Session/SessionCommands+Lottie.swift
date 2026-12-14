// OWNER: Interface workstream (A1). Lottie animations in and out: File ▸ Import takes Lottie files beside
// footage (each becomes its compositions and images, added as one undoable step, with the main
// composition opened), and File ▸ Export ▸ Lottie Animation writes the active composition. Problems go
// to the status bar, the one place messages go.
import Foundation
import PhasmaCore
import PhasmaMedia

extension EditorSession {
    /// Imports a Lottie animation: its compositions and images in one undoable step ("Import Lottie
    /// Animation"), opening its main composition. What couldn't come across is said in the status bar.
    /// Returns the main composition's id, or nil when the file couldn't be read (the reason is in
    /// `statusMessage`).
    @discardableResult
    public func importLottie(at url: URL, into folderID: UUID? = nil) async -> UUID? {
        guard Self.isLottie(url) else {
            statusMessage = "“\(url.lastPathComponent)” isn't a Lottie animation."
            return nil
        }
        return await runImport([url], sequences: [], sequenceRate: .fps30, into: folderID, opensArtwork: true).sources.first
    }

    /// File ▸ Export ▸ Lottie Animation: the active composition as Lottie JSON. What Lottie can't carry
    /// is said in the status bar; a refusal too.
    @discardableResult
    public func exportLottie(to url: URL) async -> Bool {
        guard let id = activeCompositionID else { statusMessage = CommandReason.noComposition; return false }
        let snapshot = project
        let result: Result<[String], Error> = await Task.detached(priority: .userInitiated) {
            Result { try Lottie.export(compositionID: id, project: snapshot, to: url) }
        }.value
        switch result {
        case .failure(let error):
            statusMessage = (error as? PhasmaError)?.description ?? "“\(url.lastPathComponent)” couldn't be written: \(error.localizedDescription)"
            return false
        case .success(let warnings):
            statusMessage = warnings.isEmpty ? "Exported “\(url.lastPathComponent)”."
                : warnings.count == 1 ? "Exported “\(url.lastPathComponent)”. \(warnings[0])"
                : "Exported “\(url.lastPathComponent)” with \(warnings.count) things left out. \(warnings[0])"
            return true
        }
    }

    /// True for files the Lottie importer takes (rather than the media library).
    static func isLottie(_ url: URL) -> Bool { Lottie.isAnimation(at: url) }
}
