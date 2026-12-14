import Darwin
import Foundation
import PhasmaCore

/// A preview's event-driven notification of source changes. Access and vnode handles are confined
/// to a utility queue. Exact requests still fingerprint their files when a vnode cannot be opened.
package final class MediaFileWatch: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Phasma.media.files", qos: .utility)
    private var assets: [MediaAsset] = []
    private var watchers: [URL: any DispatchSourceFileSystemObject] = [:]
    private var changed: (@Sendable () -> Void)?
    private var pending = false
    private let work = DispatchGroup()
    package var isIdle: Bool { work.wait(timeout: .now()) == .success }

    package init() {}

    package func update(_ assets: [MediaAsset], changed: @escaping @Sendable () -> Void) {
        queue.async(group: work) { [weak self] in
            guard let self else { return }
            self.assets = assets
            self.changed = changed
            rebuild()
        }
    }

    package func waitUntilConfigured() async {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }

    private func rebuild() {
        var retained = Set<URL>()
        // File-backed compositions normally use few distinct sources. Keep a reserve of handles
        // for large sequence folders and other components of the app.
        let limit = 192
        func keep(_ url: URL) {
            guard retained.count < limit else { return }
            let key = url.standardizedFileURL
            if watchers[key] != nil || openWatch(for: key) { retained.insert(key) }
        }
        for asset in assets where asset.hasVideo {
            let scope = FileScope(asset)
            keep(scope.url)
            if watchers[scope.url.standardizedFileURL] == nil { keep(scope.url.deletingLastPathComponent()) }
            if let proxy = asset.proxyURL {
                let proxyScope = FileScope(proxy)
                keep(proxyScope.url)
                if watchers[proxyScope.url.standardizedFileURL] == nil { keep(proxyScope.url.deletingLastPathComponent()) }
                withExtendedLifetime(proxyScope) {}
            }
            if asset.info.video?.codec == ImageFrames.numbered {
                if let members = try? ImageFrames.run(at: scope.url), let first = members.first {
                    keep(first.deletingLastPathComponent())
                    for url in members.prefix(max(0, limit - retained.count)) { keep(url) }
                }
            }
            withExtendedLifetime(scope) {}
        }
        for url in watchers.keys where !retained.contains(url) { watchers.removeValue(forKey: url)?.cancel() }
    }

    private func openWatch(for url: URL) -> Bool {
        let fd = open(url.path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        let flags: DispatchSource.FileSystemEvent = [.write, .extend, .attrib, .delete, .rename, .revoke]
        let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: flags, queue: queue)
        watcher.setCancelHandler { close(fd) }
        watcher.setEventHandler { [weak self] in self?.receive(url) }
        watchers[url] = watcher
        watcher.resume()
        return true
    }

    private func receive(_ url: URL) {
        let invalid: DispatchSource.FileSystemEvent = [.rename, .delete, .revoke]
        if let watcher = watchers[url], !watcher.data.intersection(invalid).isEmpty {
            watchers.removeValue(forKey: url)?.cancel()
        }
        guard !pending else { return }
        pending = true
        work.enter()
        queue.asyncAfter(deadline: .now() + .milliseconds(40)) { [weak self, work] in
            defer { work.leave() }
            guard let self else { return }
            pending = false
            rebuild()
            changed?()
        }
    }

    deinit { for watcher in watchers.values { watcher.cancel() } }
}
