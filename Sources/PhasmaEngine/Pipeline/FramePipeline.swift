import Foundation
import PhasmaCore
import PhasmaMedia

struct GatheredFrames: Sendable {
    var sources = SourceFrames()
    var missing: [PlanDiagnostic] = []
}

extension EngineServices {
    /// Keep decoder fan-out bounded, even for plans with many shutter samples and nested layers.
    func gather(_ plan: FramePlan, project: Project, access: FrameAccess, originals: Bool = false,
                preroll: Bool = false, useProxies: Bool? = nil) async throws -> GatheredFrames {
        let proxies = !originals && (useProxies ?? media.useProxies)
        let requests = plan.mediaRequests.sorted {
            $0.assetID == $1.assetID ? $0.time < $1.time : $0.assetID.uuidString < $1.assetID.uuidString
        }
        var gathered = GatheredFrames()
        var pending: [(MediaFrameRequest, MediaAsset)] = []
        var primed = Set<UUID>()
        for request in requests {
            guard let asset = project.asset(request.assetID) else {
                gathered.missing.append(PlanDiagnostic(.missingMedia, "A source file is missing from the project."))
                continue
            }
            if let frame = media.plannedCacheHit(for: asset, at: request.time, useProxies: proxies) {
                gathered.sources[request] = frame
            } else {
                if preroll, primed.insert(asset.id).inserted {
                    media.plannedPreroll(asset, at: request.time, useProxies: proxies)
                }
                pending.append((request, asset))
            }
        }
        try await withThrowingTaskGroup(of: (MediaFrameRequest, VideoFrame?, PlanDiagnostic?).self) { group in
            var jobs = pending.makeIterator()
            func submit() {
                guard let (request, asset) = jobs.next() else { return }
                group.addTask {
                    do {
                        try Task.checkCancellation()
                        let picture = try await self.media.plannedFrame(for: asset, at: request.time,
                                                                        access: access, useProxies: proxies)
                        return (request, picture, nil)
                    } catch {
                        try Task.checkCancellation()
                        return (request, nil, PlanDiagnostic(.missingMedia, "“\(asset.name)” could not be read."))
                    }
                }
            }
            for _ in 0..<min(4, pending.count) { submit() }
            for try await (request, frame, problem) in group {
                gathered.sources[request] = frame
                if let problem { gathered.missing.append(problem) }
                submit()
            }
        }
        return gathered
    }
}
