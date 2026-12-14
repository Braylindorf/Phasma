import Foundation
import Metal
import PhasmaCore
import Synchronization

/// Subpixel coverage of a small outline, independent of its ink and its integral position.
/// Cells are immutable while in use. A compositor admits one transaction at a time, so a page
/// pinned by an earlier transaction can be reset as soon as a new transaction is admitted.
final class CoverageAtlas: Sendable {
    static let side = 1024
    static let cell = 128
    static let capacity = (side / cell) * (side / cell)

    // Cells have a single GPU writer and are immutable once published.
    struct Entry: @unchecked Sendable {
        let texture: any MTLTexture
        let cell: SIMD2<Int32>
        var scratch = false
    }

    private struct Page {
        let texture: any MTLTexture
        var next = 0
        var lastUse: UInt64 = 0
        var pinnedBy: UInt64 = 0
        var keys: [ContentKey] = []
    }

    private struct State {
        var pages: [Page] = []
        var lookup: [ContentKey: (Int, SIMD2<Int32>)] = [:]
        var upload: (any MTLBuffer)?
        var uploaded = 0
        var clock: UInt64 = 0
        var frame: UInt64 = 0
        var missesInProbe = false
        var allocations = 0
        var bytes: Int64 { pages.reduce(Int64(upload?.length ?? 0)) { $0 + Int64($1.texture.allocatedSize) } }
    }

    private let state = Mutex(State())
    private let pageLimit = max(1, min(8, Int(ProcessInfo.processInfo.physicalMemory >> 31)))

    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical],
                                                                   queue: .global(qos: .utility))

    init() {
        pressure.setEventHandler { [weak self] in self?.purge() }
        pressure.resume()
    }

    var usage: Int64 { state.withLock { $0.bytes } }
    var allocations: Int { state.withLock { $0.allocations } }

    func beginFrame() -> (id: UInt64, preferScratch: Bool) {
        state.withLock {
            $0.frame &+= 1
            $0.uploaded = 0
            // Periodically measure reuse again as the scene changes. The probe and scratch paths
            // both rasterize the same quantized vertices.
            return ($0.frame, $0.missesInProbe && !$0.frame.isMultiple(of: 32))
        }
    }

    func purge() {
        state.withLock {
            $0.pages.removeAll()
            $0.lookup.removeAll()
            $0.upload = nil
            $0.uploaded = 0
            $0.frame &+= 1
            $0.missesInProbe = false
        }
    }

    func lookup(_ key: ContentKey, frame: UInt64) -> Entry? {
        state.withLock { state in
            guard let (index, cell) = state.lookup[key] else { return nil }
            state.clock &+= 1
            state.pages[index].lastUse = state.clock
            state.pages[index].pinnedBy = frame
            return Entry(texture: state.pages[index].texture, cell: cell)
        }
    }

    /// A full atlas with every page pinned sends the excess to this transaction's scratch pages.
    func reserve(device: any MTLDevice, frame: UInt64) throws -> Entry? {
        try state.withLock { state in
            let index: Int
            if let page = state.pages.lastIndex(where: { $0.next < Self.capacity }) {
                index = page
            } else if state.pages.count < pageLimit {
                let spec = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: Self.side,
                                                                     height: Self.side, mipmapped: false)
                spec.storageMode = .private
                spec.usage = [.shaderRead, .renderTarget]
                guard let texture = device.makeTexture(descriptor: spec) else {
                    throw PhasmaError("Couldn't allocate the path coverage atlas.")
                }
                texture.label = "Outline coverage"
                state.allocations += 1
                index = state.pages.count
                state.pages.append(Page(texture: texture))
            } else {
                var candidate: Int?
                for i in state.pages.indices where state.pages[i].pinnedBy != frame {
                    if let current = candidate, state.pages[current].lastUse <= state.pages[i].lastUse { continue }
                    candidate = i
                }
                guard let oldest = candidate else { return nil }
                index = oldest
                for key in state.pages[index].keys {
                    state.lookup.removeValue(forKey: key)
                }
                state.pages[index].keys.removeAll(keepingCapacity: true)
                state.pages[index].next = 0
            }
            let cell = state.pages[index].next
            state.pages[index].next += 1
            state.clock &+= 1
            state.pages[index].lastUse = state.clock
            state.pages[index].pinnedBy = frame
            return Entry(texture: state.pages[index].texture, cell: Self.origin(cell))
        }
    }

    static func origin(_ cell: Int, width: Int = side) -> SIMD2<Int32> {
        let columns = width / Self.cell
        return SIMD2(Int32((cell % columns) * Self.cell), Int32((cell / columns) * Self.cell))
    }

    /// Keep each write live to the end of the command buffer. The next admitted frame can
    /// overwrite the same storage because the compositor has waited for this frame by then.
    func reserveUpload(bytes: Int, frame: UInt64, device: any MTLDevice) -> (any MTLBuffer, Int)? {
        let limit = 8 << 20
        guard bytes >= 32 << 10, bytes <= limit else { return nil }
        return state.withLock { state in
            guard state.frame == frame else { return nil }
            // AtlasSpan is aligned to 16 bytes. Keep offsets valid for all vertex buffer loads.
            let offset = (state.uploaded + 31) & ~31
            let end = offset + bytes
            if let upload = state.upload, end <= upload.length {
                state.uploaded = end
                return (upload, offset)
            }
            guard end <= limit else { return nil }
            let capacity = 1 << (Int.bitWidth - (end - 1).leadingZeroBitCount)
            guard let upload = device.makeBuffer(length: capacity, options: .storageModeShared) else { return nil }
            upload.label = "Path trapezoid uploads"
            state.upload = upload
            state.uploaded = bytes
            return (upload, 0)
        }
    }

    func publish(_ entries: [ContentKey: Entry], frame: UInt64, probedHits: Int, probedMisses: Int) {
        state.withLock { state in
            // A memory-pressure purge can remove a page while its commands are in flight.
            for (key, entry) in entries {
                if let index = state.pages.firstIndex(where: { $0.texture === entry.texture }) {
                    state.pages[index].keys.append(key)
                    state.lookup[key] = (index, entry.cell)
                }
            }
            if state.frame == frame, probedHits + probedMisses >= Self.capacity {
                state.missesInProbe = probedHits == 0 && state.pages.count == pageLimit
            }
        }
    }
}

/// Resolves and uploads coverage in this frame. Other transactions see a cell only after the GPU
/// has finished populating it; repeats in this frame can use it immediately.
final class FrameCoverage {
    let atlas: CoverageAtlas
    struct Tile: Sendable {
        let entry: CoverageAtlas.Entry
        let size: PixelSize
        let spans: [PathTrapezoids.Span]
    }

    struct Request: Sendable {
        let path: BezierPath
        let rule: FillRule
        let grid: RasterGrid

        fileprivate func scratchTile(at entry: CoverageAtlas.Entry, timings: RasterTimings? = nil) -> Tile {
            Tile(entry: entry, size: grid.size, spans: scratchSpans(timings: timings))
        }

        fileprivate func scratchSpans(timings: RasterTimings? = nil) -> [PathTrapezoids.Span] {
            PathTrapezoids.make(path, rule: rule, grid: grid, quantizeForCoverage: true, timings: timings)
        }

        fileprivate func prepare() -> Prepared {
            // Use exactly the geometry represented by the key, even on a miss. Snap to 1/65536
            // of a raster pixel, below half-float coverage precision.
            let scale = grid.scale
            var hash = ContentHasher()
            hash.combine(rule == .evenOdd)
            hash.combine(grid.size.width)
            hash.combine(grid.size.height)
            hash.combine(scale)
            hash.combine(path.contours.count)
            let normalized = BezierPath(contours: path.contours.map { contour in
                hash.combine(contour.isClosed)
                hash.combine(contour.vertices.count)
                let vertices = contour.vertices.map { vertex in
                    let mapped = PathTrapezoids.coverageVertex(vertex, in: grid)
                    let p = mapped.point, incoming = mapped.inTangent, outgoing = mapped.outTangent
                    hash.combine(p.x)
                    hash.combine(p.y)
                    hash.combine(incoming.x)
                    hash.combine(incoming.y)
                    hash.combine(outgoing.x)
                    hash.combine(outgoing.y)
                    return mapped
                }
                return PathContour(vertices: vertices, isClosed: contour.isClosed)
            })
            return Prepared(key: hash.finalize(), size: grid.size, path: normalized, rule: rule)
        }
    }

    fileprivate struct Prepared: Sendable {
        let key: ContentKey
        let size: PixelSize
        let path: BezierPath
        let rule: FillRule
    }

    private struct Pending: Sendable {
        let entry: CoverageAtlas.Entry
        let prepared: Prepared

        func tessellate(timings: RasterTimings? = nil) -> Tile {
            let grid = RasterGrid(size: prepared.size, scale: 1)
            let spans = PathTrapezoids.make(prepared.path, rule: prepared.rule, grid: grid, timings: timings)
            return Tile(entry: entry, size: prepared.size, spans: spans)
        }
    }

    struct Batch {
        var entries: [CoverageAtlas.Entry] = []
        var scratch: [any MTLTexture] = []
        private var pageStart = 0
        private var pageEnd = 0

        func recycle(in context: EffectContext) {
            for texture in scratch { context.reuseTextureAfterEncoding(texture) }
        }

        fileprivate mutating func reserveScratch(_ slot: Int, remaining: Int = 0,
                                                 in context: EffectContext) throws -> CoverageAtlas.Entry {
            if slot == pageEnd {
                // Merge up to four atlas writes on long runs. A short tail uses a small page.
                let side = remaining > CoverageAtlas.capacity * 2 ? CoverageAtlas.side * 2 : CoverageAtlas.side
                let page = try context.makeTexture(width: side, height: side, format: .r16Float)
                scratch.append(page)
                pageStart = slot
                let columns = side / CoverageAtlas.cell
                pageEnd = slot + columns * columns
            }
            let page = scratch[scratch.count - 1]
            return CoverageAtlas.Entry(texture: page, cell: CoverageAtlas.origin(slot - pageStart, width: page.width), scratch: true)
        }
    }

    struct PreparedScratch: Sendable {
        fileprivate let spans: [[PathTrapezoids.Span]]

        init(_ requests: [Request]) {
            spans = requests.map { $0.scratchSpans() }
        }
    }

    private let transaction: (id: UInt64, preferScratch: Bool)
    private var staged: [ContentKey: CoverageAtlas.Entry] = [:]
    private var probedHits = 0
    private var probedMisses = 0
    private var atlasFullThisFrame = false
    private(set) var hits = 0
    private(set) var misses = 0

    init(atlas: CoverageAtlas) {
        self.atlas = atlas
        transaction = atlas.beginFrame()
    }

    func publish() {
        atlas.publish(staged, frame: transaction.id, probedHits: probedHits, probedMisses: probedMisses)
    }

    static func canFitRun(_ count: Int) -> Bool {
        count <= CoverageAtlas.capacity * 8
    }

    func usesScratch(for count: Int) -> Bool {
        prefersScratch && count >= CoverageAtlas.capacity
    }

    var prefersScratch: Bool { transaction.preferScratch }

    func resolve(_ requests: [Request], using rasterizer: PathRasterizer, prepared: PreparedScratch? = nil) throws -> Batch {
        let context = rasterizer.context
        var batch = Batch()
        batch.entries.reserveCapacity(requests.count)
        let tiles: [Tile]
        if usesScratch(for: requests.count) {
            misses += requests.count
            for i in requests.indices {
                let entry = try batch.reserveScratch(i, remaining: requests.count - i, in: context)
                batch.entries.append(entry)
            }
            let entries = batch.entries
            if let prepared {
                tiles = requests.indices.map { Tile(entry: entries[$0], size: requests[$0].grid.size, spans: prepared.spans[$0]) }
            } else if let timings = rasterizer.timings {
                tiles = requests.indices.map { requests[$0].scratchTile(at: entries[$0], timings: timings) }
            } else {
                tiles = Self.map(Array(requests.indices), minimumChunk: 12, balanceWork: true) {
                    requests[$0].scratchTile(at: entries[$0])
                }
            }
        } else {
            let hitsBefore = hits, missesBefore = misses
            let hashStart = rasterizer.timings == nil ? 0 : RasterTimings.now()
            let prepared = Self.map(requests) { $0.prepare() }
            rasterizer.timings?.add(\.hashAndNormalize, since: hashStart)
            var pending: [Pending] = []
            var overflow: [ContentKey: CoverageAtlas.Entry] = [:]
            for path in prepared {
                if let entry = staged[path.key] ?? overflow[path.key] ?? atlas.lookup(path.key, frame: transaction.id) {
                    hits += 1
                    batch.entries.append(entry)
                    continue
                }
                misses += 1
                let entry: CoverageAtlas.Entry
                if !atlasFullThisFrame, let reserved = try atlas.reserve(device: context.device.device, frame: transaction.id) {
                    entry = reserved
                    staged[path.key] = entry
                } else {
                    atlasFullThisFrame = true
                    entry = try batch.reserveScratch(overflow.count, remaining: requests.count - overflow.count, in: context)
                    overflow[path.key] = entry
                }
                pending.append(Pending(entry: entry, prepared: path))
                batch.entries.append(entry)
            }
            // Small unrelated runs should not mask a long animated run's lack of reuse.
            if requests.count >= CoverageAtlas.capacity {
                probedHits += hits - hitsBefore
                probedMisses += misses - missesBefore
            }
            if let timings = rasterizer.timings {
                tiles = pending.map { $0.tessellate(timings: timings) }
            } else {
                tiles = Self.map(pending, minimumChunk: 12, balanceWork: true) { $0.tessellate() }
            }
        }
        if !tiles.isEmpty {
            try rasterizer.writeAtlasTiles(tiles) { bytes in
                atlas.reserveUpload(bytes: bytes, frame: transaction.id, device: context.device.device)
            }
        }
        return batch
    }

    // Geometry jobs share no state. Keep their input order for cell reservation and GPU writes.
    static func map<Job: Sendable, Result: Sendable>(_ jobs: [Job], minimumChunk: Int = 24, balanceWork: Bool = false,
                                                     transform: @Sendable (Job) -> Result) -> [Result] {
        let workers = min(6, jobs.count / minimumChunk)
        guard workers > 1 else { return jobs.map(transform) }
        // Complexity varies widely across glyphs. For tessellation, let each worker take
        // another small chunk as soon as it finishes, keeping presentation order at the join.
        let chunkCount = balanceWork ? workers * 3 : workers
        let chunks = Mutex(Array(repeating: [Result](), count: chunkCount))
        let next = Atomic<Int>(workers)
        DispatchQueue.concurrentPerform(iterations: workers) { worker in
            var chunk = worker
            while chunk < chunkCount {
                let range = chunk * jobs.count / chunkCount ..< (chunk + 1) * jobs.count / chunkCount
                let result = jobs[range].map(transform)
                chunks.withLock { $0[chunk] = result }
                chunk = next.wrappingAdd(1, ordering: .relaxed).oldValue
            }
        }
        return chunks.withLock { $0.flatMap { $0 } }
    }

}
