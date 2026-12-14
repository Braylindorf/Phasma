import Foundation
import PhasmaCore


/// Bounded derivative caches. NSCache synchronizes lookups and purges under memory pressure.
final class AnalysisCache<Value: Sendable>: @unchecked Sendable {
    private final class Entry: NSObject {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private let values: NSCache<NSString, Entry>

    init(bytes: Int) {
        let values = NSCache<NSString, Entry>()
        values.totalCostLimit = bytes
        values.countLimit = 128
        self.values = values
    }

    func value(for key: String) -> Value? { values.object(forKey: key as NSString)?.value }

    func store(_ value: Value, for key: String, cost: Int) {
        guard cost <= values.totalCostLimit else { return }
        values.setObject(Entry(value), forKey: key as NSString, cost: cost)
    }
}

final class AnalysisWork: @unchecked Sendable {
    let tracks = AnalysisCache<TrackResult>(bytes: 8 << 20)
    let waveforms = AnalysisCache<[[WaveformColumn]]>(bytes: 8 << 20)

    private let lock = NSLock()
    private var count = 0

    var isIdle: Bool { lock.withLock { count == 0 } }

    func run<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        lock.withLock { count += 1 }
        defer { lock.withLock { count -= 1 } }
        let task = Task.detached(priority: .utility, operation: work)
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}
