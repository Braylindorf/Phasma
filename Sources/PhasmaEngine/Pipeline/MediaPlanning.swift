import Foundation
import PhasmaCore
import PhasmaEval

struct MediaPlanning: Sendable {
    let keys: [URL: ContentKey]
    let useProxies: Bool
    let changed: Set<UUID>
    let proxyFallbacks: Set<UUID>

    func evaluator(for project: Project) -> Evaluator {
        var current = project
        for index in current.assets.indices where proxyFallbacks.contains(current.assets[index].id) {
            current.assets[index].proxyURL = nil
        }
        return Evaluator(project: current, mediaVersions: keys, usesProxies: useProxies)
    }

    func matches(_ other: MediaPlanning) -> Bool {
        keys == other.keys && useProxies == other.useProxies && proxyFallbacks == other.proxyFallbacks
    }

    func diagnostics(in plan: FramePlan, project: Project) -> [PlanDiagnostic] {
        guard !changed.isEmpty || !proxyFallbacks.isEmpty else { return [] }
        let requested = Set(plan.mediaRequests.map(\.assetID))
        return project.assets.compactMap { asset in
            guard requested.contains(asset.id) else { return nil }
            if proxyFallbacks.contains(asset.id) {
                return PlanDiagnostic(.missingMedia, "The proxy for “\(asset.name)” is unavailable or out of date. Using the original.")
            }
            return changed.contains(asset.id) ? PlanDiagnostic(.missingMedia, "“\(asset.name)” changed on disk.") : nil
        }
    }
}

extension EngineServices {
    func mediaPlanning(for project: Project, originalsOnly: Bool = false, proxyPolicy: Bool? = nil) -> MediaPlanning {
        let useProxies = !originalsOnly && (proxyPolicy ?? media.useProxies)
        let snapshot = media.planningVersions(for: project.assets, useProxies: useProxies)
        return MediaPlanning(keys: snapshot.keys, useProxies: useProxies, changed: snapshot.changed, proxyFallbacks: snapshot.proxyFallbacks)
    }
}
