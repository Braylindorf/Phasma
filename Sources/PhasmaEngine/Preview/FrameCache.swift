import CoreVideo
import Foundation
import IOSurface
import PhasmaCore

/// Value state held under the engine lock. The timeline index tracks coverage only.
/// Pixels can be retrieved exclusively by a freshly computed content key.
struct FrameCache {
    struct Position: Hashable {
        let index: Int
        let scale: Double
    }

    struct Coverage {
        var key: ContentKey
        var verified: Bool
    }

    private struct Entry {
        let frame: VideoFrame
        let surface: UInt64
        var use: UInt64
        var index: Int
    }

    private struct Surface {
        let bytes: Int64
        var references: Int
    }

    private var entries: [ContentKey: Entry] = [:]
    private var surfaces: [UInt64: Surface] = [:]
    var coverage: [Position: Coverage] = [:]
    private var stamp: UInt64 = 0
    private(set) var bytes: Int64 = 0
    var override: Int64?
    var budget: Int64 = 0
    var statistics = PlaybackStatisticsCollection()
    var diagnostics = PreviewPlaybackDiagnostics()

    func verifiedCount(in range: Range<Int>, scale: Double) -> Int {
        if range.count < coverage.count {
            return range.count(where: { coverage[Position(index: $0, scale: scale)]?.verified == true })
        }
        return coverage.count(where: { $0.key.scale == scale && range.contains($0.key.index) && $0.value.verified })
    }

    func contains(_ key: ContentKey) -> Bool { entries[key] != nil }

    mutating func hit(_ key: ContentKey, at index: Int) -> VideoFrame? {
        guard var entry = entries[key] else { return nil }
        stamp &+= 1
        entry.use = stamp
        entry.index = index
        entries[key] = entry
        return entry.frame
    }

    mutating func insert(_ frame: VideoFrame, key: ContentKey, index: Int, protect: Range<Int>, around center: Int, retaining: Set<ContentKey> = []) {
        if hit(key, at: index) != nil { return }
        let surface = CVPixelBufferGetIOSurface(frame.pixelBuffer)?.takeUnretainedValue()
        let identity = surface.map { UInt64(IOSurfaceGetID($0)) } ?? (UInt64(UInt(bitPattern: Unmanaged.passUnretained(frame.pixelBuffer).toOpaque())) | (1 << 63))
        let cost = Int64(surface.map(IOSurfaceGetAllocSize) ?? CVPixelBufferGetDataSize(frame.pixelBuffer))
        guard budget > 0, cost <= budget else { return }
        if !retaining.isEmpty, bytes + cost > budget {
            let protectedSurfaces = Set(retaining.compactMap { entries[$0]?.surface }).union([identity])
            let required = protectedSurfaces.reduce(Int64(0)) { $0 + (surfaces[$1]?.bytes ?? cost) }
            guard required <= budget else { return }
        }
        if surfaces[identity] == nil {
            surfaces[identity] = Surface(bytes: cost, references: 0)
            bytes += cost
        }
        surfaces[identity]?.references += 1
        stamp &+= 1
        entries[key] = Entry(frame: frame, surface: identity, use: stamp, index: index)
        if bytes > budget { evict(protect: protect, around: center, pin: retaining.union([key])) }
    }

    mutating func evict(protect: Range<Int>, around center: Int, pin: Set<ContentKey> = []) {
        guard bytes > budget else { return }
        let victims = entries.sorted { a, b in
            if pin.contains(a.key) != pin.contains(b.key) { return !pin.contains(a.key) }
            let aInside = protect.contains(a.value.index), bInside = protect.contains(b.value.index)
            if aInside != bInside { return !aInside }
            let aNear = abs(a.value.index - center) < 8, bNear = abs(b.value.index - center) < 8
            if aNear != bNear { return !aNear }
            return a.value.use < b.value.use
        }
        for (key, entry) in victims where bytes > budget {
            entries[key] = nil
            diagnostics.previewCacheEvictions += 1
            surfaces[entry.surface]?.references -= 1
            if let surface = surfaces[entry.surface], surface.references == 0 {
                bytes -= surface.bytes
                surfaces[entry.surface] = nil
            }
        }
        coverage = coverage.filter { entries[$0.value.key] != nil }
    }

    mutating func purge() {
        diagnostics.previewCachePurges += 1
        entries.removeAll()
        surfaces.removeAll()
        coverage.removeAll()
        bytes = 0
    }
}
