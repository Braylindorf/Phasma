import Foundation
import PhasmaAudio
import PhasmaCore
import PhasmaEval
import PhasmaMedia

extension EngineServices {
    func waveformForLayer(_ layerID: UUID, compositionID: UUID, project: Project, range: TimeRange,
                          columns: Int) async -> [[WaveformColumn]] {
        (try? await analysis.run {
            try Task.checkCancellation()
            guard columns > 0, !range.isEmpty,
                  let compositionIndex = project.compositions.firstIndex(where: { $0.id == compositionID }),
                  let layer = project.compositions[compositionIndex].layers.first(where: { $0.id == layerID }),
                  layer.hasAudioProperties, layer.switches.isAudible else { return [] }
            let siblings = project.compositions[compositionIndex].layers
            guard layer.switches.isSolo || !siblings.contains(where: { $0.switches.isSolo }) else { return [] }
            var isolated = project
            // Keep sibling layers and their property values available to expressions. Only the
            // root mix is isolated. Any precomposition still mixes its own audible layers.
            for index in siblings.indices where siblings[index].id != layerID {
                isolated.compositions[compositionIndex].layers[index].switches.isAudible = false
            }
            let plan = Evaluator(project: isolated).audioPlan(for: compositionID)
            guard !plan.spans.isEmpty else { return [] }
            let key = try self.waveformKey(plan, project: project, range: range, columns: columns)
            if let cached = self.analysis.waveforms.value(for: key) { return cached }
            let peaks: [[WaveformColumn]]
            if case .footage(let id) = layer.source, let asset = project.asset(id),
               layer.stretch == 100, !layer.isTimeRemapEnabled, plan.spans.count == 1,
               let span = plan.spans.first, span.rate == 1, span.levels.count <= 1,
               let direct = try await self.directPeaks(asset, span: span, plan: plan, range: range, columns: columns) {
                peaks = direct
            } else {
                let program = try await self.makeAudioProgram(plan, project: project, progressive: false)
                let mixer = AudioMixer(sampleRate: plan.sampleRate)
                mixer.setProgram(program)
                peaks = try MixColumns(mixer: mixer).read(range, count: columns)
            }
            try Task.checkCancellation()
            self.analysis.waveforms.store(peaks, for: key, cost: peaks.count * columns * MemoryLayout<WaveformColumn>.stride)
            return peaks
        }) ?? []
    }

    private func directPeaks(_ asset: MediaAsset, span: AudioSpan, plan: AudioPlan, range: TimeRange,
                             columns: Int) async throws -> [[WaveformColumn]]? {
        let rate = Int64(plan.sampleRate.rounded())
        let ticks = MediaTime.ticksPerSecond
        let shift = span.sourceStart - span.range.start
        let shiftSamples = shift.sampleIndex(at: plan.sampleRate)
        // Fractional shifts need the mixer's interpolation kernel.
        guard MediaTime(sample: shiftSamples, sampleRate: plan.sampleRate) == shift else { return nil }
        let lower = MediaTime.mulDiv(span.range.start.ticks, rate, ticks, rounding: .up)
        let upper = min(plan.duration.sampleIndex(at: plan.sampleRate),
                        MediaTime.mulDiv(span.range.end.ticks, rate, ticks, rounding: .up))
        let source = try await media.waveform(for: asset, range: range, columns: columns, sampleRate: plan.sampleRate,
                                              offset: shiftSamples, audibleSamples: lower..<max(lower, upper))
        let level = span.levels.first
        return (0..<2).map { channel in
            guard !source.isEmpty else { return [] }
            let db = (channel == 0 ? level?.left : level?.right) ?? 0
            let gain = db.isFinite && db > -120 ? Float(pow(10, db / 20)) : 0
            return source[min(channel, source.count - 1)].map { WaveformColumn(min: $0.min * gain, max: $0.max * gain) }
        }
    }

    private func waveformKey(_ plan: AudioPlan, project: Project, range: TimeRange, columns: Int) throws -> String {
        var versions: [UUID: ContentKey] = [:]
        for id in plan.assetIDs {
            try Task.checkCancellation()
            if let asset = project.asset(id) { versions[id] = try media.originalFingerprint(for: asset) }
        }
        var hash = ContentHasher()
        hash.combine(plan.sampleRate)
        hash.combine(plan.duration)
        hash.combine(range.start)
        hash.combine(range.end)
        hash.combine(columns)
        hash.combine(plan.spans.count)
        for span in plan.spans {
            try Task.checkCancellation()
            hash.combine(versions[span.assetID] ?? .empty)
            hash.combine(span.range.start)
            hash.combine(span.range.end)
            hash.combine(span.sourceStart)
            hash.combine(span.rate)
            hash.combine(span.levels.count)
            for level in span.levels {
                hash.combine(level.time)
                hash.combine(level.left)
                hash.combine(level.right)
            }
        }
        return hash.finalize().description
    }
}
