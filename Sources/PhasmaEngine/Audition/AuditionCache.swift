import CoreVideo
import Foundation
import IOSurface
import PhasmaCore
import PhasmaEval

/// Discriminates cached audition projects by recipe, effect descriptor, or plain rest text.
enum AuditionProjectKind: Hashable, Sendable {
    case recipe(TextRecipe)
    case effect(EffectDescriptor)
    case rest
}

/// Cache key for prepared audition projects so consecutive frames share one evaluator.
struct AuditionProjectKey: Hashable, Sendable {
    let kind: AuditionProjectKind
    let document: TextDocument
    let size: PixelSize
}

/// Cache key for a selected effect poster frame.
struct AuditionPosterKey: Hashable, Sendable {
    let descriptor: EffectDescriptor
    let document: TextDocument
    let size: PixelSize
}

struct AuditionPosterChoice: Hashable, Sendable {
    let time: MediaTime
    let key: ContentKey
}

struct PreparedAuditionProject: Sendable {
    let project: Project
    let compositionID: UUID
    let evaluator: Evaluator
    let duration: MediaTime
}

/// LRU cache of audition preview frames keyed exclusively by the frame plan's `ContentKey`,
/// deduplicating shared IOSurface backing stores just like `FrameCache`.
struct AuditionCache {
    /// 32 MiB: holds one full 60-frame 30 fps preview at 384×216 BGRA8 (~20.6 MiB page-aligned)
    /// plus ~11.4 MiB for cached posters (~70 posters at 256×144 or ~34 at 384×216).
    static let defaultByteBudget = 32 << 20

    private struct Entry {
        let frame: VideoFrame
        let surface: UInt64
        var use: UInt64
    }

    private struct Surface {
        let bytes: Int
        var references: Int
    }

    private struct ProjectEntry {
        let prepared: PreparedAuditionProject
        var use: UInt64
    }

    private struct PosterEntry {
        let choice: AuditionPosterChoice
        var use: UInt64
    }

    private var entries: [ContentKey: Entry] = [:]
    private var surfaces: [UInt64: Surface] = [:]
    private var projects: [AuditionProjectKey: ProjectEntry] = [:]
    private var posters: [AuditionPosterKey: PosterEntry] = [:]
    private var stamp: UInt64 = 0
    private var projectStamp: UInt64 = 0
    private var posterStamp: UInt64 = 0
    private(set) var bytes: Int = 0
    private(set) var budget: Int = defaultByteBudget
    private(set) var evictions: Int = 0

    mutating func hit(_ key: ContentKey) -> VideoFrame? {
        guard var entry = entries[key] else { return nil }
        stamp &+= 1
        entry.use = stamp
        entries[key] = entry
        return entry.frame
    }

    mutating func insert(_ frame: VideoFrame, key: ContentKey) -> [VideoFrame] {
        if hit(key) != nil { return [] }
        let surface = CVPixelBufferGetIOSurface(frame.pixelBuffer)?.takeUnretainedValue()
        let identity = surface.map { UInt64(IOSurfaceGetID($0)) }
            ?? (UInt64(UInt(bitPattern: Unmanaged.passUnretained(frame.pixelBuffer).toOpaque())) | (1 << 63))
        let cost = surface.map(IOSurfaceGetAllocSize) ?? CVPixelBufferGetDataSize(frame.pixelBuffer)
        guard budget > 0, cost <= budget else { return [] }
        if surfaces[identity] == nil {
            surfaces[identity] = Surface(bytes: cost, references: 0)
            bytes += cost
        }
        surfaces[identity]?.references += 1
        stamp &+= 1
        entries[key] = Entry(frame: frame, surface: identity, use: stamp)
        return evict(pinning: key)
    }

    mutating func setBudget(_ newBudget: Int) -> [VideoFrame] {
        budget = max(0, newBudget)
        return evict(pinning: nil)
    }

    mutating func purge() -> [VideoFrame] {
        let released = entries.values.map(\.frame)
        entries.removeAll()
        surfaces.removeAll()
        projects.removeAll()
        posters.removeAll()
        bytes = 0
        return released
    }

    mutating func project(for key: AuditionProjectKey) -> PreparedAuditionProject? {
        guard var entry = projects[key] else { return nil }
        projectStamp &+= 1
        entry.use = projectStamp
        projects[key] = entry
        return entry.prepared
    }

    mutating func storeProject(_ prepared: PreparedAuditionProject, for key: AuditionProjectKey) {
        projectStamp &+= 1
        projects[key] = ProjectEntry(prepared: prepared, use: projectStamp)
        let capacity = 32
        if projects.count > capacity {
            let victims = projects.sorted { $0.value.use < $1.value.use }.prefix(projects.count - capacity)
            for (victimKey, _) in victims { projects[victimKey] = nil }
        }
    }

    mutating func posterChoice(for key: AuditionPosterKey) -> AuditionPosterChoice? {
        guard var entry = posters[key] else { return nil }
        posterStamp &+= 1
        entry.use = posterStamp
        posters[key] = entry
        return entry.choice
    }

    mutating func storePosterChoice(_ choice: AuditionPosterChoice, for key: AuditionPosterKey) {
        posterStamp &+= 1
        posters[key] = PosterEntry(choice: choice, use: posterStamp)
        let capacity = 256
        if posters.count > capacity {
            let victims = posters.sorted { $0.value.use < $1.value.use }.prefix(posters.count - capacity)
            for (victimKey, _) in victims { posters[victimKey] = nil }
        }
    }

    private mutating func evict(pinning pinned: ContentKey?) -> [VideoFrame] {
        guard bytes > budget else { return [] }
        let victims = entries.sorted { a, b in
            if let pinned, (a.key == pinned) != (b.key == pinned) { return a.key != pinned }
            return a.value.use < b.value.use
        }
        var released: [VideoFrame] = []
        for (key, entry) in victims where bytes > budget {
            entries[key] = nil
            evictions += 1
            released.append(entry.frame)
            surfaces[entry.surface]?.references -= 1
            if let surface = surfaces[entry.surface], surface.references == 0 {
                bytes -= surface.bytes
                surfaces[entry.surface] = nil
            }
        }
        return released
    }
}
