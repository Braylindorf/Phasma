import Foundation
import PhasmaCore

/// Associates an attached proxy with the revisions that were approved together. A proxy from a
/// project saved before receipts existed remains usable after validation on its first read.
final class ProxyVersions: @unchecked Sendable {
    struct Pair: Hashable, Sendable {
        let original: URL
        let proxy: URL

        init(_ original: URL, _ proxy: URL) {
            self.original = original.standardizedFileURL
            self.proxy = proxy.standardizedFileURL
        }

        var cacheName: String {
            var key = ContentHasher()
            key.combine(original.path)
            key.combine(proxy.path)
            return key.finalize().description + ".json"
        }
    }

    struct Revision: Hashable, Codable, Sendable {
        let original: String
        let proxy: String

        init(original: ContentKey, proxy: ContentKey) {
            self.original = original.description
            self.proxy = proxy.description
        }
    }

    private enum Receipt { case legacy, recorded(Revision) }
    private let lock = NSLock()
    private var receipts: [Pair: Receipt] = [:]
    private var rejected: [Pair: Revision] = [:]

    func accepts(_ pair: Pair, original: ContentKey, proxy: ContentKey, in directory: URL) -> Bool {
        guard proxy != .empty, pair.original != pair.proxy else { return false }
        let revision = Revision(original: original, proxy: proxy)
        let known = lock.withLock { receipts[pair] }
        let receipt: Receipt
        if let known {
            receipt = known
        } else {
            let file = directory.appending(path: "ProxyVersions").appending(path: pair.cacheName)
            let saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Revision.self, from: $0) }
            receipt = lock.withLock {
                if let latest = receipts[pair] { return latest }
                let candidate = saved.map(Receipt.recorded) ?? .legacy
                receipts[pair] = candidate
                return candidate
            }
        }
        guard lock.withLock({ rejected[pair] != revision }) else { return false }
        switch receipt {
        case .legacy: return true
        case .recorded(let saved):
            return revision.proxy == saved.proxy && (original == .empty || revision.original == saved.original)
        }
    }

    func reject(_ pair: Pair, original: ContentKey, proxy: ContentKey) {
        lock.withLock { rejected[pair] = Revision(original: original, proxy: proxy) }
    }

    func remember(_ pair: Pair, original: ContentKey, proxy: ContentKey, in directory: URL, replacing: Bool) {
        guard original != .empty, proxy != .empty else { return }
        let revision = Revision(original: original, proxy: proxy)
        let folder = directory.appending(path: "ProxyVersions")
        let file = folder.appending(path: pair.cacheName)
        lock.withLock {
            if !replacing, case .recorded? = receipts[pair] { return }
            receipts[pair] = .recorded(revision)
            rejected[pair] = nil
            // Provenance writes are infrequent and serialized with explicit reattachments.
            if let data = try? JSONEncoder().encode(revision) {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
            }
        }
    }
}
