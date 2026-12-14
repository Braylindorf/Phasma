import Foundation
import PhasmaCore

/// A saved recovery candidate inside a project package.
public struct ProjectRecovery: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable { case autosave, previousSave }

    public let id: URL
    public let kind: Kind
    public let modifiedAt: Date
    let package: URL

    /// Decodes the candidate, resolving references relative to the original package.
    public func read() throws -> Project { try ProjectFile.readDocument(id, package: package) }
}

extension ProjectFile {
    /// Resolve autosaved media against the saved package, just as for a manual open.
    package static func readAutosave(in package: URL) throws -> Project {
        try readDocument(package.appending(path: "Autosave/project.json"), package: package)
    }

    /// Lists recovery snapshots newest first. An invalid or interrupted snapshot is omitted.
    public static func recoverySnapshots(in package: URL) -> [ProjectRecovery] {
        let candidates: [(String, ProjectRecovery.Kind)] = [
            ("Autosave/project.json", .autosave),
            ("project.previous.json", .previousSave),
        ]
        return candidates.compactMap { path, kind in
            let file = package.appending(path: path)
            guard let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  (try? readDocument(file, package: package)) != nil else { return nil }
            return ProjectRecovery(id: file, kind: kind, modifiedAt: modified, package: package)
        }.sorted { $0.modifiedAt > $1.modifiedAt }
    }

    static func relativeMedia(in project: Project, package: URL) -> Project {
        let inside = package.standardizedFileURL.pathComponents
        let beside = package.deletingLastPathComponent().standardizedFileURL.pathComponents
        func relative(_ url: URL) -> URL {
            guard url.isFileURL else { return url }
            let path = url.standardizedFileURL.pathComponents
            let name: String
            if path.starts(with: inside), path.count > inside.count {
                name = "./" + path.dropFirst(inside.count).joined(separator: "/")
            } else if path.starts(with: beside), path.count > beside.count {
                name = "../" + path.dropFirst(beside.count).joined(separator: "/")
            } else {
                return url
            }
            var parts = URLComponents()
            parts.path = name
            return parts.url ?? url
        }

        var result = project
        for index in result.assets.indices {
            let original = result.assets[index].url
            result.assets[index].url = relative(original)
            result.assets[index].proxyURL = result.assets[index].proxyURL.map(relative)
        }
        return result
    }

    static func absoluteMedia(in project: Project, package: URL) -> Project {
        func resolve(_ url: URL) -> URL {
            guard url.scheme == nil, url.path.hasPrefix("./") || url.path.hasPrefix("../") else { return url }
            let sibling = url.path.hasPrefix("../")
            let directory = sibling ? package.deletingLastPathComponent() : package
            let relative = String(url.path.dropFirst(sibling ? 3 : 2))
            guard !relative.isEmpty, !relative.split(separator: "/").contains("..") else { return url }
            return directory.appending(path: relative).standardizedFileURL
        }
        var result = project
        for index in result.assets.indices {
            result.assets[index].url = resolve(result.assets[index].url)
            result.assets[index].proxyURL = result.assets[index].proxyURL.map(resolve)
        }
        return result
    }
}
