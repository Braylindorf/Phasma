import Foundation
import PhasmaCore

extension Evaluator {
    /// Captures file identity, size and modification time for the evaluator's media version map.
    /// Call on a worker queue when media is imported or refreshed. Inaccessible files are omitted.
    public static func mediaVersions(for project: Project) -> [URL: ContentKey] {
        let urls = Set(project.assets.flatMap { [$0.url] + ($0.proxyURL.map { [$0] } ?? []) })
        var result: [URL: ContentKey] = [:]
        for url in urls where url.isFileURL {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { continue }
            var hasher = ContentHasher()
            hasher.combine((attributes[.systemNumber] as? UInt64) ?? 0)
            hasher.combine((attributes[.systemFileNumber] as? UInt64) ?? 0)
            hasher.combine((attributes[.size] as? UInt64) ?? 0)
            hasher.combine((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
            result[url] = hasher.finalize()
        }
        return result
    }
}

extension Evaluation {
    func mediaKey(_ asset: MediaAsset, video: VideoStreamInfo, intent: RenderIntent) -> ContentKey {
        var key = ContentHasher()
        key.combine(asset.id)
        key.combine(asset.url.absoluteString)
        key.combine(evaluator.mediaVersions[asset.url] ?? .empty)
        key.combine(asset.info.fileSize)
        key.combine(asset.kind.rawValue)
        key.combine(video.encodedSize)
        key.combine(video.displaySize)
        key.combine(video.rotationDegrees)
        key.combine(video.bitDepth)
        key.combine(video.hasAlpha)
        let color = asset.interpretation.effectiveColor(video.color)
        key.combine(color.primaries.rawValue)
        key.combine(color.transfer.rawValue)
        key.combine(color.matrix.rawValue)
        key.combine(color.isFullRange)
        switch asset.interpretation.alpha {
        case .automatic: key.combine(0)
        case .straight: key.combine(1)
        case .premultiplied(let matte):
            key.combine(2)
            key.combine(matte)
        case .ignore: key.combine(3)
        }
        if intent != .final, evaluator.usesProxies, let proxy = asset.proxyURL {
            key.combine(proxy.absoluteString)
            key.combine(evaluator.mediaVersions[proxy] ?? .empty)
            // A proxy can have different tags from the original.
            key.combine(asset.interpretation.primariesOverride?.rawValue ?? "")
            key.combine(asset.interpretation.transferOverride?.rawValue ?? "")
        }
        return key.finalize()
    }
}
