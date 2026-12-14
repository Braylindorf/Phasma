import Foundation
import Metal
import PhasmaCore

struct LayerPicture {
    var texture: (any MTLTexture)?
    var rect: Rect
    var solid = SIMD4<Float>.zero
    /// A top-left raster inside a larger pooled backing. Placement clamps to this raster's edge.
    var rasterSize: PixelSize?
}

struct LayerCacheKey: Hashable {
    enum Stage: Hashable {
        case picture, source(BlendDomain), nearbySource(BlendDomain), nativeMix(BlendDomain), vector, linearVector
        case composition(Int?, BlendDomain), adjustment(Int?)
    }
    var content: ContentKey
    var stage: Stage
    var scale: Double
    var size: PixelSize? = nil
}

/// Built on Chroma's RenderTextureLRU access clock. Only successfully completed pictures enter
/// the shared cache. Command buffers retain pictures that are evicted while still in use.
final class LayerPictureCache: @unchecked Sendable {
    private struct Entry {
        var picture: LayerPicture
        var bytes: Int64
        var used: UInt64
    }

    struct VectorSlot: Hashable {
        let layer: UUID
        let stage: LayerCacheKey.Stage
        let shutterIndex: Int?
    }

    private static let defaultBudget = min(Int64(ProcessInfo.processInfo.physicalMemory / 32), 512 << 20)
    private let lock = NSLock()
    private var entries: [LayerCacheKey: Entry] = [:]
    // Admission history only. A slot can keep the first picture or a consecutive hold;
    // every cache read still requires the full content key, including its stage and scale.
    private var observedVectors: [VectorSlot: LayerCacheKey] = [:]
    // Two prepared frames for each of two previews can reuse short cadence holds. Charge these
    // textures to the same byte ledger, and limit how many can outlive neighboring frames.
    private var nearbySources: Set<LayerCacheKey> = []
    private var clock: UInt64 = 0
    private var budget = defaultBudget
    private var bytes: Int64 = 0
    private var generation: UInt64 = 0
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))

    init() {
        pressure.setEventHandler { [weak self] in self?.purge() }
        pressure.resume()
    }

    var usage: Int64 { lock.withLock { bytes } }
    var epoch: UInt64 { lock.withLock { generation } }

    func mayStore(cost: Int64) -> Bool { lock.withLock { cost <= budget } }

    func contains(_ key: LayerCacheKey) -> Bool { lock.withLock { entries[key] != nil } }

    func admitVector(_ key: LayerCacheKey, in slot: VectorSlot) -> Bool {
        lock.withLock {
            let previous = observedVectors[slot]
            if previous == nil, observedVectors.count >= 8192 {
                // Over the metadata limit, leave new slots transient.
                return false
            }
            observedVectors[slot] = key
            return previous == nil || previous == key
        }
    }

    func picture(for key: LayerCacheKey) -> LayerPicture? {
        lock.withLock {
            guard var entry = entries[key] else { return nil }
            clock &+= 1
            entry.used = clock
            entries[key] = entry
            return entry.picture
        }
    }

    func publish(_ pictures: [(LayerCacheKey, LayerPicture)], epoch: UInt64) -> (admissions: Int, evictions: Int) {
        lock.withLock {
            guard epoch == generation else { return (0, 0) }
            var admissions = 0
            for (key, picture) in pictures {
                guard let texture = picture.texture else { continue }
                let cost = Int64(texture.allocatedSize)
                guard cost <= budget else { continue }
                clock &+= 1
                let old = entries.updateValue(Entry(picture: picture, bytes: cost, used: clock), forKey: key)
                bytes += cost - (old?.bytes ?? 0)
                if old == nil { admissions += 1 }
                if case .nearbySource = key.stage { nearbySources.insert(key) }
            }
            var evictions = 0
            while nearbySources.count > 4, let victim = nearbySources.min(by: {
                (entries[$0]?.used ?? 0) < (entries[$1]?.used ?? 0)
            }) {
                remove(victim)
                evictions += 1
            }
            return (admissions, evictions + trim())
        }
    }

    func setBudget(_ bytes: Int64?) {
        lock.withLock {
            budget = max(0, bytes ?? Self.defaultBudget)
            _ = trim()
        }
    }

    func purge() {
        lock.withLock {
            generation &+= 1
            entries.removeAll(keepingCapacity: true)
            observedVectors.removeAll(keepingCapacity: true)
            nearbySources.removeAll(keepingCapacity: true)
            bytes = 0
        }
    }

    private func trim() -> Int {
        guard bytes > budget else { return 0 }
        var evicted = 0
        for (key, _) in entries.sorted(by: { $0.value.used < $1.value.used }) {
            remove(key)
            evicted += 1
            if bytes <= budget { break }
        }
        return evicted
    }

    private func remove(_ key: LayerCacheKey) {
        if let entry = entries.removeValue(forKey: key) { bytes -= entry.bytes }
        if case .nearbySource = key.stage { nearbySources.remove(key) }
    }
}

/// Admits one compositor command buffer at a time. Overlapping callers suspend and interactive
/// callers go ahead of queued background work, so every cache miss has exactly one producer.
actor RenderAdmission {
    private var busy = false
    private var interactive: [CheckedContinuation<Void, Never>] = []
    private var queued: [CheckedContinuation<Void, Never>] = []

    func enter(urgent: Bool) async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation {
            if urgent { interactive.append($0) } else { queued.append($0) }
        }
    }

    func leave() {
        if !interactive.isEmpty { interactive.removeFirst().resume() }
        else if !queued.isEmpty { queued.removeFirst().resume() }
        else { busy = false }
    }
}
