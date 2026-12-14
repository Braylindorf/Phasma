// OWNER: lead (contract). The public API is fixed; the Engine & Media workstream owns the body.
import Foundation
import PhasmaCore

/// Reading and writing project files. A project is a package (a folder that looks like one file):
/// `Name.phasma/project.json`, with room beside it for caches.
public enum ProjectFile {
    public static let fileExtension = "phasma"
    public static let typeIdentifier = "com.bsuite.phasma.project"

    private static let saves = NSLock()

    /// Rotates the last successfully saved document into project.previous.json.
    public static func write(_ project: Project, to url: URL) throws {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let bytes = try encoder.encode(relativeMedia(in: project, package: url))
            try saves.withLock {
                let current = url.appending(path: "project.json")
                if FileManager.default.fileExists(atPath: current.path) {
                    try Data(contentsOf: current).write(to: url.appending(path: "project.previous.json"), options: .atomic)
                }
                try bytes.write(to: current, options: .atomic)
            }
        } catch {
            throw PhasmaError("Couldn't save “\(url.lastPathComponent)”: \(error.localizedDescription)")
        }
    }

    /// Replaces the recovery snapshot inside the package without rotating or changing the manual save.
    public static func autosave(_ project: Project, to url: URL) throws {
        do {
            let directory = url.appending(path: "Autosave")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let bytes = try JSONEncoder().encode(relativeMedia(in: project, package: url))
            try saves.withLock {
                try bytes.write(to: directory.appending(path: "project.json"), options: .atomic)
            }
        } catch { throw PhasmaError("Couldn’t autosave “\(url.lastPathComponent)”: \(error.localizedDescription)") }
    }

    private struct Version: Decodable { let formatVersion: Int }

    public static func read(from url: URL) throws -> Project {
        try readDocument(url.appendingPathComponent("project.json"), package: url)
    }

    static func readDocument(_ document: URL, package url: URL) throws -> Project {
        do {
            let data = try Data(contentsOf: document)
            let decoder = JSONDecoder()
            let version = try decoder.decode(Version.self, from: data).formatVersion
            switch version {
            case Project.currentFormatVersion:
                var project = absoluteMedia(in: try decoder.decode(Project.self, from: data), package: url)
                if let issue = project.validate().first(where: { $0.severity == .error }) {
                    throw PhasmaError(issue.message)
                }
                for index in project.assets.indices {
                    let asset = project.assets[index]
                    guard asset.url.isFileURL, asset.proxyURL?.isFileURL != false else {
                        throw PhasmaError("The project contains a media reference that isn’t a file.")
                    }
                    guard let prior = project.assets[index].proxyURL,
                          prior.deletingLastPathComponent().lastPathComponent == "Proxies" else { continue }
                    let local = url.appending(path: "Proxies").appending(path: prior.lastPathComponent)
                    if FileManager.default.fileExists(atPath: local.path) { project.assets[index].proxyURL = local }
                }
                return project
            case (Project.currentFormatVersion + 1)...:
                throw PhasmaError("“\(url.lastPathComponent)” was saved by a newer version of Phasma.")
            default:
                // Add historical schema migrations here before decoding the current model.
                throw PhasmaError("“\(url.lastPathComponent)” uses an unknown project format.")
            }
        } catch let error as PhasmaError {
            throw error
        } catch {
            throw PhasmaError("Couldn't open “\(url.lastPathComponent)”: \(error.localizedDescription)")
        }
    }
}
