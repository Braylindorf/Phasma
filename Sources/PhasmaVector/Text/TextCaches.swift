import Dispatch
import Foundation
import os
import PhasmaCore

/// Costs and recency are protected by one short lock. Shape and outline work happens outside it.
final class TextCache<Value: Sendable>: Sendable {
    private struct Entry {
        var value: Value
        var bytes: Int
        var used: UInt64
    }

    private struct State {
        var entries: [ContentKey: Entry] = [:]
        var bytes = 0
        var clock: UInt64 = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let budget: Int
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))

    init(maximum: Int) {
        budget = Int(min(UInt64(maximum), ProcessInfo.processInfo.physicalMemory / 1024))
        pressure.setEventHandler { [weak self] in self?.discard() }
        pressure.resume()
    }

    func value(for key: ContentKey) -> Value? {
        state.withLock { storage in
            guard let value = storage.entries[key]?.value else { return nil }
            storage.clock &+= 1
            storage.entries[key]?.used = storage.clock
            return value
        }
    }

    func store(_ value: Value, for key: ContentKey, bytes: Int) {
        guard bytes <= budget else { return }
        // Release evicted data after unlocking. A small batch amortizes the LRU walk.
        let evicted: [Entry] = state.withLock { storage in
            guard storage.entries[key] == nil else { return [] }
            var removed: [Entry] = []
            if storage.bytes + bytes > budget {
                let target = max(budget * 7 / 8 - bytes, 0)
                for (oldKey, _) in storage.entries.sorted(by: { $0.value.used < $1.value.used }) {
                    if storage.bytes <= target { break }
                    if let entry = storage.entries.removeValue(forKey: oldKey) {
                        storage.bytes -= entry.bytes
                        removed.append(entry)
                    }
                }
            }
            storage.clock &+= 1
            storage.entries[key] = Entry(value: value, bytes: bytes, used: storage.clock)
            storage.bytes += bytes
            return removed
        }
        withExtendedLifetime(evicted) {}
    }

    private func discard() {
        let old = state.withLock { storage in
            let removed = storage.entries
            storage.entries = [:]
            storage.bytes = 0
            return removed
        }
        withExtendedLifetime(old) {}
    }
}

struct CachedTextLayout: Sendable {
    let layout: TextLayout
    let units: SelectorUnits
    let intervals: [Range<Int>]
    let anchors: [Vec2]
    let lineFlushes: [Double]
    let outlineKeys: [ContentKey]
}

extension TextLayout {
    private static let cache = TextCache<CachedTextLayout>(maximum: 12 * 1024 * 1024)

    static func cached(_ document: TextDocument) -> CachedTextLayout {
        let key = ContentKey(of: document)
        if let cached = cache.value(for: key) { return cached }
        var lineFlushes: [Double]? = []
        let layout = TextShaper(document).layout(lineFlushes: &lineFlushes)
        let units = SelectorUnits(layout)
        var firstOrigins: [Int: Vec2] = [:]
        firstOrigins.reserveCapacity(layout.glyphs.count)
        let anchors = layout.glyphs.map { glyph in
            if let anchor = firstOrigins[glyph.range.lowerBound] { return anchor }
            firstOrigins[glyph.range.lowerBound] = glyph.origin
            return glyph.origin
        }
        let data = CachedTextLayout(layout: layout, units: units, intervals: layout.glyphs.map { units.interval(for: $0.range) },
                                    anchors: anchors, lineFlushes: lineFlushes ?? [],
                                    outlineKeys: layout.glyphs.map { ContentKey(of: $0.outline) })
        let vertices = layout.glyphs.reduce(0) { $0 + $1.outline.vertexCount }
        cache.store(data, for: key, bytes: 512 + vertices * MemoryLayout<PathVertex>.stride
                    + data.outlineKeys.count * MemoryLayout<ContentKey>.stride
                    + layout.glyphs.count * 512 + layout.clusters.count * 64 + layout.units.count * 80
                    + layout.lines.count * 128 + layout.length * 2)
        return data
    }
}
