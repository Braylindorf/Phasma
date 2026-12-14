// OWNER: Authoring workstream (B2). What the status bar says when a render job fails: one sentence that
// names the output the person asked for, says what went wrong in plain words and what to do about it
// ("“Main Title.mov” couldn't be rendered: the folder “Renders” doesn't exist. Choose another place for
// it in the Render Queue."), whatever the engine reported. The checks on the destination come first,
// because they are what a person can act on; the engine's own sentence is kept for everything else.
import Foundation
import PhasmaCore

public enum RenderFailure {
    /// The sentence for a job rendering to `destination` that failed with `error` (the engine's
    /// message, if any). `missingFootage` names footage of the project whose file isn't there.
    public static func sentence(destination: URL, error: String?, missingFootage: [String] = [],
                                fileManager: FileManager = .default) -> String {
        let name = destination.lastPathComponent
        let lead = "“\(name)” couldn't be rendered: "
        let folder = destination.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        if !fileManager.fileExists(atPath: folder.path, isDirectory: &isDirectory) || !isDirectory.boolValue {
            return lead + "the folder “\(folder.lastPathComponent)” doesn't exist. Choose another place for it in the Render Queue."
        }
        if !fileManager.isWritableFile(atPath: folder.path) {
            return lead + "Phasma can't write in the folder “\(folder.lastPathComponent)”. Choose another place for it in the Render Queue."
        }
        let text = (error ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        let free = (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        if lower.contains("space") || lower.contains("disk full") || lower.contains("disk is full") || (free.map { $0 < 50_000_000 } ?? false) {
            let volume = (try? folder.resourceValues(forKeys: [.volumeNameKey]))?.volumeName ?? "the disk"
            return lead + "there isn't enough space on “\(volume)”. Free some space, then render again."
        }
        if let first = missingFootage.first, lower.contains("missing") || lower.contains("offline") || lower.contains("couldn't be read") || lower.contains("not found") {
            return lead + "“\(first)” is missing\(missingFootage.count > 1 ? " (and \(missingFootage.count - 1) more)" : ""). Relink the footage, then render again."
        }
        if text.isEmpty { return lead + "the export stopped before the end. Check its output settings, then render again." }
        // The engine's sentence already names the output: keep it as it is.
        if text.hasPrefix("“\(name)”") { return text }
        var tail = text
        let opening = tail.prefix { $0.isLetter || $0 == "'" || $0 == "’" }
        if let first = tail.first, sentenceOpeners.contains(String(opening)) { tail = first.lowercased() + tail.dropFirst() }
        while tail.hasSuffix(".") { tail.removeLast() }
        return lead + tail + ". Check its output settings in the Render Queue, then render again."
    }

    /// Words that start a sentence and read lower-case after a colon (names keep their capital).
    private static let sentenceOpeners: Set<String> = ["The", "A", "An", "This", "That", "It", "There", "No", "Not", "Could", "Couldn't",
                                                        "Couldn’t", "Can't", "Can’t", "Cannot", "Its", "Some", "One", "Only"]
}
