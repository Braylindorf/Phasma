import Foundation
import PhasmaAudio
import PhasmaCore

extension EngineServices {
    func makeAudioProgram(_ plan: AudioPlan, project: Project, progressive: Bool, context: WorkContext = WorkContext(),
                          ready: @Sendable (AudioProgram) -> Void = { _ in }) async throws -> AudioProgram {
        var sources: [UUID: any AudioSampleSource] = [:]
        let assets = plan.assetIDs.compactMap(project.asset)
        try await withThrowingTaskGroup(of: (MediaAsset, (any AudioSampleSource)?).self) { group in
            var pending = assets.makeIterator()
            func submit() {
                guard let asset = pending.next() else { return }
                group.addTask {
                    try context.checkCancelled()
                    do {
                        let source = try await self.media.audio(for: asset, sampleRate: plan.sampleRate,
                                                                 progressive: progressive, context: context)
                        return (asset, source)
                    } catch {
                        try context.checkCancelled()
                        if !progressive { throw error }
                        return (asset, nil)
                    }
                }
            }
            for _ in 0..<min(3, assets.count) { submit() }
            for try await (asset, source) in group {
                sources[asset.id] = source
                if progressive, source != nil { ready(AudioProgram(plan: plan, sources: sources)) }
                submit()
            }
        }
        return AudioProgram(plan: plan, sources: sources)
    }
}
