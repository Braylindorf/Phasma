// OWNER: Authoring workstream (B2). One import path for everything File ▸ Import, a Finder drop and the
// Dock take: movies, stills, numbered sequences, folders (as project folders), Lottie animations and SVG
// artwork. Everything chosen together is read first (off the main thread) and then added as one
// undoable step; files that can't be read are named in the status bar and the rest still import.
// Lottie and SVG files become compositions (SVG: of ordinary shape layers), not footage.
import Foundation
import PhasmaCore
import PhasmaEngine
import PhasmaMedia

/// Reads an SVG file as compositions at a frame rate and duration (`SVG.importArtwork`; tests inject
/// hand-built results).
public typealias SVGReader = @Sendable (URL, FrameRate, MediaTime) throws -> SVGImport

extension EditorSession {
    /// What one file became, before anything is committed.
    private enum ReadItem {
        case asset(MediaAsset)
        /// A Lottie or SVG file: its compositions, the main one's id, its images, what was left out.
        case artwork(name: String, main: UUID, compositions: [Composition], assets: [MediaAsset], warnings: [String], isSVG: Bool)
    }

    /// The frame rate and length artwork is read at: the active composition's, or 30 fps and 10 s.
    var artworkTiming: (rate: FrameRate, duration: MediaTime) {
        guard let composition else { return (.fps30, MediaTime(seconds: 10)) }
        return (composition.frameRate, composition.duration)
    }

    /// True for SVG documents (they import as shape layers, not as a still).
    static func isSVG(_ url: URL) -> Bool { SVG.isArtwork(at: url) }

    /// Imports files for a drop on the timeline or the viewer and returns what layers can be made of,
    /// in the order given: each footage file's asset id, and each Lottie or SVG file's main
    /// composition id. The import is one undoable step (see `importItems`); pass the result to
    /// `addItemsAsLayers` so the artwork lands where it was dropped. Nothing is opened.
    @discardableResult
    public func importLayerSources(_ urls: [URL], into folderID: UUID? = nil) async -> [UUID] {
        await runImport(urls, sequences: [], sequenceRate: .fps30, into: folderID, opensArtwork: false).sources
    }

    /// The shared import. `opensArtwork`: open the first Lottie or SVG composition imported (File ▸
    /// Import), as opening a project would; a drop leaves the active composition open.
    func runImport(_ urls: [URL], sequences sequenceURLs: [URL], sequenceRate: FrameRate, into folderID: UUID?,
                   opensArtwork: Bool) async -> (assets: [MediaAsset], sources: [UUID]) {
        var files: [(url: URL, folder: UUID?)] = []
        var newFolders: [ProjectFolder] = []
        func walk(_ url: URL, into folder: UUID?) {
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            guard isDirectory else { files.append((url, folder)); return }
            if url.pathExtension.lowercased() == ProjectFile.fileExtension { return }
            let made = ProjectFolder(name: url.lastPathComponent, parentID: folder)
            newFolders.append(made)
            let children = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                                                          options: [.skipsHiddenFiles]))?.sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
            for child in children { walk(child, into: made.id) }
        }
        for url in urls { walk(url, into: folderID) }

        enum Kind { case lottie, svg, media }
        let classified: [(url: URL, folder: UUID?, kind: Kind)] = files.compactMap { entry in
            if Self.isSVG(entry.url) { return (entry.url, entry.folder, .svg) }
            if Self.isLottie(entry.url) { return (entry.url, entry.folder, .lottie) }
            if Self.isImportable(entry.url) { return (entry.url, entry.folder, .media) }
            return nil
        }
        let total = classified.count + sequenceURLs.count
        guard total > 0 else {
            statusMessage = urls.isEmpty ? nil : "Nothing there can be imported."
            return ([], [])
        }

        let job = SessionJob(title: total == 1 ? "Importing \((classified.first?.url ?? sequenceURLs[0]).lastPathComponent)" : "Importing \(total) files")
        extras.beginJob(job)
        defer { extras.endJob(job.id) }
        let timing = artworkTiming
        let reader = extras.svgReader
        var read: [ReadItem] = []
        var failures: [String] = []
        for (index, entry) in classified.enumerated() {
            let url = entry.url
            let name = url.deletingPathExtension().lastPathComponent
            do {
                switch entry.kind {
                case .media:
                    var asset = try await services.media.importAsset(at: url)
                    asset.folderID = entry.folder
                    read.append(.asset(asset))
                case .lottie:
                    let imported = try await Task.detached(priority: .userInitiated) { try Lottie.importAnimation(at: url) }.value
                    read.append(.artwork(name: name, main: imported.compositionID,
                                         compositions: imported.compositions.map { Self.placing($0, in: entry.folder) },
                                         assets: imported.assets.map { Self.placing($0, in: entry.folder) },
                                         warnings: imported.warnings, isSVG: false))
                case .svg:
                    let imported = try await Task.detached(priority: .userInitiated) { try reader(url, timing.rate, timing.duration) }.value
                    guard imported.compositions.contains(where: { $0.id == imported.compositionID }) else {
                        throw PhasmaError("“\(url.lastPathComponent)” has no artwork to import.")
                    }
                    read.append(.artwork(name: name, main: imported.compositionID,
                                         compositions: imported.compositions.map { Self.placing($0, in: entry.folder) },
                                         assets: [], warnings: imported.warnings, isSVG: true))
                }
            } catch {
                failures.append(Self.importFailure(error, url: url))
            }
            extras.updateJob(job.id, progress: Double(index + 1) / Double(total))
        }
        for (index, url) in sequenceURLs.enumerated() {
            do {
                var asset = try await services.media.importImageSequence(at: url, frameRate: sequenceRate)
                asset.folderID = folderID
                read.append(.asset(asset))
            } catch { failures.append(Self.importFailure(error, url: url)) }
            extras.updateJob(job.id, progress: Double(classified.count + index + 1) / Double(total))
        }

        var assets: [MediaAsset] = []
        var compositions: [Composition] = []
        var sources: [UUID] = []
        var artworkMains: [UUID] = []
        for item in read {
            switch item {
            case .asset(let asset):
                assets.append(asset)
                sources.append(asset.id)
            case .artwork(_, let main, let comps, let images, _, _):
                compositions += comps
                assets += images
                sources.append(main)
                artworkMains.append(main)
            }
        }

        // Keep only folders that ended up holding something.
        let used = Set(assets.compactMap(\.folderID) + compositions.compactMap(\.folderID))
        var kept = newFolders.filter { used.contains($0.id) }
        var grew = true
        while grew {
            grew = false
            for folder in newFolders where !kept.contains(folder) && kept.contains(where: { $0.parentID == folder.id }) {
                kept.append(folder)
                grew = true
            }
        }
        let folders = newFolders.filter { kept.contains($0) }

        if !read.isEmpty {
            let name: String
            if read.count == 1, case .artwork(_, _, _, _, _, let isSVG) = read[0] { name = isSVG ? "Import SVG Artwork" : "Import Lottie Animation" }
            else { name = read.count == 1 ? "Import" : "Import \(read.count) Files" }
            let media = assets, comps = compositions
            guard edit(name, { project in
                project.folders.append(contentsOf: folders)
                project.assets.append(contentsOf: media)
                for composition in comps { project.addComposition(composition) }
            }) else { return ([], []) }
            if opensArtwork, let first = artworkMains.first {
                activateComposition(first)
                extras.reconcile(project: project, active: activeCompositionID)
            }
            selectedItemIDs = Set(sources)
        }

        // One sentence for the status bar: a failure first, then what an artwork left out.
        let warnings: [(name: String, list: [String])] = read.compactMap {
            if case .artwork(let name, _, _, _, let warnings, _) = $0 { return (name, warnings) } else { return nil }
        }
        if let failure = failures.first {
            statusMessage = failures.count == 1 ? failure : "\(failures.count) files couldn't be imported. \(failure)"
        } else if read.count == 1, let only = warnings.first {
            statusMessage = Self.importedSentence(only.name, warnings: only.list)
        } else {
            let leftOut = warnings.flatMap(\.list)
            let base = "Imported \(read.count) \(read.count == 1 ? "file" : "files")."
            statusMessage = leftOut.isEmpty ? base : base + " " + Self.leftOutClause(leftOut)
        }
        return (assets.filter { asset in read.contains { if case .asset(let a) = $0 { a.id == asset.id } else { false } } }, sources)
    }

    /// "Imported “logo”." or "Imported “logo”. 2 things were left out: …".
    static func importedSentence(_ name: String, warnings: [String]) -> String {
        let base = "Imported “\(name)”."
        return warnings.isEmpty ? base : base + " " + leftOutClause(warnings)
    }

    /// "1 thing was left out: the text “Tagline”." / "3 things were left out: a; b; and one more."
    static func leftOutClause(_ warnings: [String]) -> String {
        let unique = warnings.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        func clean(_ s: String) -> String {
            var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            while t.hasSuffix(".") { t.removeLast() }
            return t
        }
        let shown = unique.prefix(2).map(clean)
        let rest = unique.count - shown.count
        let list = shown.joined(separator: "; ") + (rest > 0 ? "; and \(rest) more" : "")
        return unique.count == 1 ? "1 thing was left out: \(list)." : "\(unique.count) things were left out: \(list)."
    }

    static func importFailure(_ error: Error, url: URL) -> String {
        if let error = error as? PhasmaError { return error.description }
        return "“\(url.lastPathComponent)” couldn't be imported: \(error.localizedDescription)"
    }

    private static func placing(_ composition: Composition, in folder: UUID?) -> Composition {
        var c = composition
        if c.folderID == nil { c.folderID = folder }
        return c
    }

    private static func placing(_ asset: MediaAsset, in folder: UUID?) -> MediaAsset {
        var a = asset
        if a.folderID == nil { a.folderID = folder }
        return a
    }
}
