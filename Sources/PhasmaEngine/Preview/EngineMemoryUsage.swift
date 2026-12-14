import Foundation
import PhasmaMedia
import PhasmaRender

/// Resident cache accounting for a preview and the render and media services it uses.
public struct EngineMemoryUsage: Hashable, Sendable {
    public let previewBytes: Int64
    public let auditionBytes: Int64
    public let mediaBytes: Int64
    public let layerBytes: Int64
    public let texturePoolBytes: Int64

    public var totalBytes: Int64 { previewBytes + auditionBytes + mediaBytes + layerBytes + texturePoolBytes }

    public init(previewBytes: Int64, auditionBytes: Int64 = 0, mediaBytes: Int64, layerBytes: Int64, texturePoolBytes: Int64) {
        self.previewBytes = previewBytes
        self.auditionBytes = auditionBytes
        self.mediaBytes = mediaBytes
        self.layerBytes = layerBytes
        self.texturePoolBytes = texturePoolBytes
    }
}

extension EngineServices {
    /// Resident cache accounting across all attached previews, text recipe auditions, and shared render/media services.
    public var memoryCacheUsage: EngineMemoryUsage {
        let render = compositor.cacheUsage
        return EngineMemoryUsage(previewBytes: cacheLedger.previewBytes, auditionBytes: cacheLedger.auditionBytes,
                                 mediaBytes: media.memoryCacheUsageBytes, layerBytes: render.layerCacheBytes,
                                 texturePoolBytes: render.poolBytes)
    }
}

/// Partitions a service's resident cache budget. Preview overrides can borrow from the layer
/// reserve. A second open preview gets its own share of the same cap.
final class EngineCacheLedger: @unchecked Sendable {
    private struct Preview {
        var requested: Int64?
        weak var engine: PreviewEngine?
    }
    private struct Audition {
        weak var service: TextRecipeAudition?
    }
    private let lock = NSLock()
    private let compositor: Compositor
    private let available: Int64
    private let defaultPreview: Int64
    private var previews: [UUID: Preview] = [:]
    private var auditions: [UUID: Audition] = [:]

    init(cap: Int64, media: MediaLibrary, compositor: Compositor) {
        self.compositor = compositor
        let mediaAllowance = cap / 4
        let textureAllowance = cap / 16
        available = cap - mediaAllowance - textureAllowance
        defaultPreview = cap / 4
        media.setFrameCacheBudget(bytes: max(0, mediaAllowance - media.thumbnailCacheBudgetBytes))
        if let device = try? RenderDevice.shared() {
            device.textures.budgetBytes = Int(clamping: textureAllowance)
        }
        compositor.setLayerCacheBudget(bytes: available - defaultPreview)
    }

    func attach(_ id: UUID, engine: PreviewEngine) {
        update { $0[id] = Preview(requested: nil, engine: engine) }
    }

    func detach(_ id: UUID) {
        update { $0[id] = nil }
    }

    func request(_ bytes: Int64?, for id: UUID) {
        update { $0[id]?.requested = bytes }
    }

    func attachAudition(_ id: UUID, audition: TextRecipeAudition) {
        lock.withLock { auditions[id] = Audition(service: audition) }
    }

    func detachAudition(_ id: UUID) {
        lock.withLock { auditions[id] = nil }
    }

    var previewBytes: Int64 {
        let live = lock.withLock { previews.values.compactMap(\.engine) }
        return live.reduce(0) { $0 + $1.cacheUsageBytes }
    }

    var auditionBytes: Int64 {
        let live = lock.withLock { auditions.values.compactMap(\.service) }
        return live.reduce(0) { $0 + Int64($1.bytesInUse) }
    }

    func purgeAuditions() {
        let live = lock.withLock { auditions.values.compactMap(\.service) }
        for audition in live { audition.purge() }
    }

    private func update(_ mutation: (inout [UUID: Preview]) -> Void) {
        let retained = lock.withLock { () -> [PreviewEngine] in
            mutation(&previews)
            return rebalance()
        }
        // Releasing the last reference to a preview may call detach from its deinitializer.
        withExtendedLifetime(retained) {}
    }

    // The ledger is always locked before an individual preview cache. No preview calls this
    // while holding its lock. Shrink layer allocations first and grant preview shares afterward.
    private func rebalance() -> [PreviewEngine] {
        let engines = previews.values.compactMap { preview in
            preview.engine.map { (engine: $0, requested: preview.requested) }
        }
        let participants = Int64(max(1, engines.count))
        let defaultShare = defaultPreview / participants
        let fairShare = available / participants
        let allocations = engines.map { min(fairShare, max(0, $0.requested ?? defaultShare)) }
        let used = allocations.reduce(0, +)
        compositor.setLayerCacheBudget(bytes: min(available - defaultPreview, available - used))
        for (preview, grant) in zip(engines, allocations) {
            preview.engine.applyCacheAllowance(requested: preview.requested, granted: grant)
        }
        return engines.map(\.engine)
    }
}
