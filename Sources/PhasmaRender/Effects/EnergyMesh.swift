import Foundation
import Metal
import PhasmaCore

/// Immutable vertex data. Metal retains in-flight buffers if memory pressure evicts them.
struct EnergyMesh {
    let buffer: any MTLBuffer
    let count: Int

    /// A byte-bounded LRU shared by the exact coverage spans and the deformable centerlines.
    /// The lock protects lookups, accounting and eviction. CPU construction and uploads run outside it.
    final class Cache: @unchecked Sendable {
        static let shared = Cache()

        private struct Entry {
            var mesh: EnergyMesh
            var access: UInt64
        }

        private let lock = NSLock()
        private var entries: [ContentKey: Entry] = [:]
        private var bytes = 0
        private var clock: UInt64 = 0
        private let budget = Int(min(ProcessInfo.processInfo.physicalMemory / 1024, 16 << 20))
        private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical],
                                                                        queue: .global(qos: .utility))

        private init() {
            pressure.setEventHandler { [weak self] in
                guard let self else { return }
                lock.withLock {
                    entries.removeAll()
                    bytes = 0
                }
            }
            pressure.resume()
        }

        func mesh<T>(for key: ContentKey, device: RenderDevice, build: () -> [T]) throws -> EnergyMesh? {
            if let mesh = lock.withLock({ () -> EnergyMesh? in
                guard var entry = entries[key] else { return nil }
                clock &+= 1
                entry.access = clock
                entries[key] = entry
                return entry.mesh
            }) { return mesh }

            let vertices = build()
            guard !vertices.isEmpty else { return nil }
            let buffer = try vertices.withUnsafeBytes { bytes in
                guard let base = bytes.baseAddress, bytes.count <= device.device.maxBufferLength,
                      let buffer = device.device.makeBuffer(bytes: base, length: bytes.count, options: .storageModeShared) else {
                    throw PhasmaError("Couldn't allocate the Energy core's vertex data.")
                }
                return buffer
            }
            let mesh = EnergyMesh(buffer: buffer, count: vertices.count)
            guard buffer.allocatedSize <= budget else { return mesh }
            return lock.withLock {
                if let installed = entries[key] { return installed.mesh }
                clock &+= 1
                entries[key] = Entry(mesh: mesh, access: clock)
                bytes += buffer.allocatedSize
                while bytes > budget, let victim = entries.min(by: { $0.value.access < $1.value.access }) {
                    bytes -= victim.value.mesh.buffer.allocatedSize
                    entries.removeValue(forKey: victim.key)
                }
                return mesh
            }
        }
    }
}
