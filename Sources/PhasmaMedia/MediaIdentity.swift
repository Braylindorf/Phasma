import Foundation
import PhasmaCore

/// Filesystem identity of a source, suitable for folding into a plan's content key.
/// Samples metadata and does not decode or hash the file's contents.
public struct MediaFileFingerprint: Hashable, Sendable {
    public let path: String
    public let bytes: Int64
    public let modified: Date
    public let inode: UInt64

    public init(url: URL) throws {
        let resolved = url.standardizedFileURL
        let attributes = try FileManager.default.attributesOfItem(atPath: resolved.path)
        path = resolved.path
        bytes = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        modified = attributes[.modificationDate] as? Date ?? .distantPast
        inode = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
    }

    public var key: ContentKey {
        var hash = ContentHasher()
        hash.combine(path)
        hash.combine(inode)
        hash.combine(bytes)
        hash.combine(modified.timeIntervalSince1970)
        return hash.finalize()
    }
}

/// A picture's current filesystem and interpretation identity.
public struct MediaPictureIdentity: Sendable {
    public let key: ContentKey
    public let changedOnDisk: Bool
    public let isAvailable: Bool
}

final class MediaRevisions: @unchecked Sendable {
    private let lock = NSLock()
    private struct Entry {
        let key: ContentKey
        let changed: Bool
    }
    private var assets: [UUID: [String: Entry]] = [:]
    private struct Manifest {
        let url: URL
        let directoryKey: ContentKey
        let rate: FrameRate
        let frames: ImageFrames
    }
    private var manifests: [UUID: Manifest] = [:]

    func sequence(for asset: MediaAsset, at url: URL, info: VideoStreamInfo) -> ImageFrames? {
        let folder = url.hasDirectoryPath || (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            ? url : url.deletingLastPathComponent()
        guard let directory = try? MediaFileFingerprint(url: folder) else { return nil }
        let key = directory.key
        if let entry = lock.withLock({ manifests[asset.id] }),
           entry.url == url, entry.directoryKey == key, entry.rate == info.frameRate {
            return entry.frames
        }
        guard let frames = try? ImageFrames(url, info: info) else { return nil }
        lock.withLock { manifests[asset.id] = Manifest(url: url, directoryKey: key, rate: info.frameRate, frames: frames) }
        return frames
    }

    func update(_ id: UUID, path: String, key: ContentKey, invalidate: () -> Void) -> Bool {
        lock.withLock {
            let old = assets[id]?[path]
            let different = old.map { $0.key != key } ?? false
            let changed = different || old?.changed == true
            if different { invalidate() }
            assets[id, default: [:]][path] = Entry(key: key, changed: changed)
            return changed
        }
    }

    func forget(_ id: UUID) {
        lock.withLock {
            assets[id] = nil
            manifests[id] = nil
        }
    }
}

extension MediaLibrary {
    /// Reads current metadata off the main thread and invalidates derivatives when a file changed
    /// on disk. The key also includes the active proxy and source cadence where they affect pixels.
    public func pictureIdentity(for asset: MediaAsset, at time: MediaTime, originalsOnly: Bool = false) -> MediaPictureIdentity {
        pictureIdentity(for: asset, at: time, useProxy: !originalsOnly && useProxies)
    }

    func pictureIdentity(for asset: MediaAsset, at time: MediaTime, useProxy wantsProxy: Bool) -> MediaPictureIdentity {
        let scope: FileScope? = FileManager.default.isReadableFile(atPath: asset.url.path) ? nil : FileScope(asset)
        defer { withExtendedLifetime(scope) {} }
        let url = scope?.url ?? asset.url
        var sampleURL: URL? = url
        let sequence = asset.info.video?.codec == ImageFrames.numbered
        if sequence, let video = asset.info.video {
            sampleURL = revisions.sequence(for: asset, at: url, info: video)?.sample(time).url
        }
        let fingerprint = sampleURL.flatMap { try? MediaFileFingerprint(url: $0) }
        var hash = ContentHasher()
        hash.combine(sampleURL?.standardizedFileURL.path ?? url.standardizedFileURL.path)
        hash.combine(fingerprint?.key ?? .empty)
        if let video = asset.info.video {
            hash.combine(video.codec)
            hash.combine(video.encodedSize)
            hash.combine(video.displaySize)
            hash.combine(video.frameRate.numerator)
            hash.combine(video.frameRate.denominator)
            hash.combine(video.rotationDegrees)
            let color = asset.interpretation.effectiveColor(video.color)
            hash.combine(color.primaries.rawValue)
            hash.combine(color.transfer.rawValue)
            hash.combine(color.matrix.rawValue)
            hash.combine(color.isFullRange)
            hash.combine(video.hasAlpha)
            hash.combine(video.bitDepth)
        }
        hash.combine(asset.info.duration)
        combineAlpha(asset.interpretation.alpha, into: &hash)
        let original = sequence ? self.fingerprint(url, for: asset) : fingerprint?.key ?? .empty
        let sourceChanged = track(asset, url: url, version: original, proxy: false)

        var proxyChanged = false
        var hasProxy = false
        if wantsProxy, let proxy = asset.proxyURL {
            let scope = FileScope(proxy)
            defer { withExtendedLifetime(scope) {} }
            let fingerprint = try? MediaFileFingerprint(url: scope.url)
            hasProxy = proxies.versions.accepts(.init(asset.url, proxy), original: original,
                                                 proxy: fingerprint?.key ?? .empty, in: cacheDirectory)
            var identity = ContentHasher()
            identity.combine(proxy.standardizedFileURL.path)
            identity.combine(fingerprint?.key ?? .empty)
            let proxyKey = identity.finalize()
            proxyChanged = track(asset, url: proxy, version: fingerprint?.key ?? .empty, proxy: true)
            hash.combine(proxyKey)
            hash.combine(hasProxy)
        }
        // The selected proxy may fall back to the original; include both identities.
        return MediaPictureIdentity(key: hash.finalize(), changedOnDisk: sourceChanged || proxyChanged,
                                    isAvailable: fingerprint != nil || hasProxy)
    }
}

extension MediaLibrary {
    /// Snapshots the filesystem versions used by frame planning, invalidating decoded derivatives
    /// when a file is replaced. Call off the main thread. A numbered sequence is one decode source.
    package func planningVersions(for assets: [MediaAsset], useProxies: Bool) -> (keys: [URL: ContentKey], changed: Set<UUID>, proxyFallbacks: Set<UUID>) {
        var keys: [URL: ContentKey] = [:]
        var availableFiles: [URL: ContentKey] = [:]
        var changed = Set<UUID>()
        var proxyFallbacks = Set<UUID>()
        for asset in assets where asset.hasVideo {
            let scope = FileScope(asset)
            let file = scope.url.standardizedFileURL
            let original = availableFiles[file] ?? fingerprint(file, for: asset)
            availableFiles[file] = original
            keys[asset.url] = original
            if track(asset, url: scope.url, version: original, proxy: false) { changed.insert(asset.id) }
            withExtendedLifetime(scope) {}

            if useProxies, let url = asset.proxyURL {
                let proxyScope = FileScope(url)
                let version = (try? MediaFileFingerprint(url: proxyScope.url).key) ?? .empty
                keys[url] = version
                if !proxies.versions.accepts(.init(asset.url, url), original: original, proxy: version, in: cacheDirectory) {
                    proxyFallbacks.insert(asset.id)
                }
                if track(asset, url: url, version: version, proxy: true) { changed.insert(asset.id) }
                withExtendedLifetime(proxyScope) {}
            }
        }
        return (keys, changed, proxyFallbacks)
    }

    private func fingerprint(_ url: URL, for asset: MediaAsset) -> ContentKey {
        guard let info = asset.info.video, info.codec == ImageFrames.numbered else {
            return (try? MediaFileFingerprint(url: url).key) ?? .empty
        }
        guard let sequence = revisions.sequence(for: asset, at: url, info: info) else { return .empty }
        var hasher = ContentHasher()
        for member in sequence.urls {
            hasher.combine(member.standardizedFileURL.path)
            hasher.combine((try? MediaFileFingerprint(url: member).key) ?? .empty)
        }
        return hasher.finalize()
    }

    private func track(_ asset: MediaAsset, url: URL, version: ContentKey, proxy: Bool) -> Bool {
        let slot = (proxy ? "proxy:" : "source:") + url.standardizedFileURL.path
        return revisions.update(asset.id, path: slot, key: version) { invalidateDerivatives(asset.id) }
    }
}


private func combineAlpha(_ alpha: AlphaInterpretation, into key: inout ContentHasher) {
    switch alpha {
    case .automatic: key.combine(0)
    case .straight: key.combine(1)
    case .premultiplied(let matte): key.combine(2); key.combine(matte)
    case .ignore: key.combine(3)
    }
}
