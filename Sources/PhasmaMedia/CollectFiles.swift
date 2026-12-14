import Darwin
import Foundation
import PhasmaCore

extension ProjectFile {
    /// Copies the original files used by the project's footage layers into a new portable package,
    /// saves it, and returns the repointed project. The destination must be new.
    @discardableResult
    public static func collectFiles(_ project: Project, into destination: URL, context: WorkContext = WorkContext()) async throws -> Project {
        let task = Task.detached(priority: .utility) {
            try collect(project, destination: destination, context: context)
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private static func collect(_ project: Project, destination: URL, context: WorkContext) throws -> Project {
        try context.checkCancelled()
        let files = FileManager.default
        guard !files.fileExists(atPath: destination.path) else {
            throw PhasmaError("Choose a new project package for the collected files.")
        }
        let stage = destination.deletingLastPathComponent().appending(path: ".phasma-collect-\(UUID().uuidString)", directoryHint: .isDirectory)
        let media = stage.appending(path: "Media", directoryHint: .isDirectory)
        try files.createDirectory(at: media, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: stage) }

        let used = Set(project.compositions.flatMap { composition in
            composition.layers.compactMap { layer -> UUID? in
                if case .footage(let id) = layer.source { return id }
                return nil
            }
        })
        var result = project
        var count = 0
        for index in result.assets.indices where used.contains(result.assets[index].id) {
            try context.checkCancelled()
            let asset = result.assets[index]
            let scope = FileScope(asset)
            let folder = media.appending(path: asset.id.uuidString, directoryHint: .isDirectory)
            let sources = asset.info.video?.codec == ImageFrames.numbered ? try ImageFrames.run(at: scope.url) : [scope.url]
            try files.createDirectory(at: folder, withIntermediateDirectories: false)
            for source in sources {
                try context.checkCancelled()
                // Resolve symbolic links so the collected package is portable.
                try files.copyItem(at: source.resolvingSymlinksInPath(), to: folder.appending(path: source.lastPathComponent))
            }
            defer { withExtendedLifetime(scope) {} }
            let stagedURL = sources.count == 1 && asset.info.video?.codec != ImageFrames.numbered
                ? folder.appending(path: scope.url.lastPathComponent) : folder
            result.assets[index].url = stagedURL
            result.assets[index].bookmark = nil
            result.assets[index].proxyURL = nil
            count += 1
            context.progress(0.95 * Double(count) / Double(max(used.count, 1)))
        }
        try write(result, to: stage)
        try context.checkCancelled()
        guard renamex_np(stage.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw PhasmaError("The collected project could not be saved: \(String(cString: strerror(errno))).")
        }
        context.progress(1)
        return try read(from: destination)
    }
}
