import CoreImage
import Foundation
import PhasmaAudio
import PhasmaCore
import PhasmaEval

extension EngineServices {
    /// A thumbnail of a composition at composition time, including its nested pictures.
    /// A timeline caller supplies the parent layer's mapped source time for a precomposition.
    public func thumbnail(for compositionID: UUID, in project: Project, at time: MediaTime, maxPixelHeight: Int) async -> CGImage? {
        try? await analysis.run { () -> CGImage? in
            guard let comp = project.composition(compositionID), !comp.size.isEmpty, maxPixelHeight >= 2 else { return nil }
            let height = min(comp.size.height, maxPixelHeight / 2 * 2)
            let scale = Double(height) / Double(comp.size.height)
            let policy = self.media.useProxies
            for _ in 0..<2 {
                let planning = self.mediaPlanning(for: project, proxyPolicy: policy)
                let evaluator = planning.evaluator(for: project)
                let request = RenderRequest(time: snapped(time, in: comp), scale: scale, allowsMotionBlur: false)
                guard let plan = evaluator.plan(compositionID, request),
                      let frames = try? await self.gather(plan, project: evaluator.project, access: .exact,
                                                          useProxies: policy) else { return nil }
                guard self.mediaPlanning(for: project, proxyPolicy: policy).matches(planning) else { continue }
                guard let video = try? await self.renderGate.run(urgency: .utility, {
                    try await self.compositor.render(plan, sources: frames.sources)
                }) else { return nil }
                let image = CIImage(cvPixelBuffer: video.pixelBuffer)
                return CIContext(options: [.cacheIntermediates: false]).createCGImage(image, from: image.extent)
            }
            return nil
        }
    }

    /// Exact min/max columns of a composition's mix. Handles nested sound through the evaluator's
    /// flattened AudioPlan. A timeline caller supplies the mapped source range for a precomposition.
    public func waveform(for compositionID: UUID, in project: Project, range: TimeRange, columns: Int) async throws -> [[WaveformColumn]] {
        try await analysis.run {
            let evaluator = Evaluator(project: project)
            guard columns > 0, !range.isEmpty, project.composition(compositionID) != nil else { return [[WaveformColumn]]() }
            let plan = evaluator.audioPlan(for: compositionID)
            let mixer = AudioMixer(sampleRate: plan.sampleRate)
            let program = try await self.makeAudioProgram(plan, project: project, progressive: false)
            mixer.setProgram(program)
            return try MixColumns(mixer: mixer).read(range, count: columns)
        }
    }
}

struct MixColumns {
    let mixer: AudioMixer

    func read(_ range: TimeRange, count: Int) throws -> [[WaveformColumn]] {
        let rate = mixer.sampleRate
        let start = range.start.sampleIndex(at: rate)
        let end = range.end.sampleIndex(at: rate)
        let block = 4096
        let left = UnsafeMutablePointer<Float>.allocate(capacity: block)
        let right = UnsafeMutablePointer<Float>.allocate(capacity: block)
        left.initialize(repeating: 0, count: block)
        right.initialize(repeating: 0, count: block)
        defer { left.deallocate(); right.deallocate() }

        var peaks = [[WaveformColumn](repeating: WaveformColumn(min: 0, max: 0), count: count),
                     [WaveformColumn](repeating: WaveformColumn(min: 0, max: 0), count: count)]
        try [left, right].withUnsafeBufferPointer { channels in
            for column in 0..<count {
                var sample = start + MediaTime.mulDiv(end - start, Int64(column), Int64(count), rounding: .down)
                let upper = start + MediaTime.mulDiv(end - start, Int64(column + 1), Int64(count), rounding: .down)
                guard sample < upper else { continue }
                var low = SIMD2<Float>(repeating: .infinity), high = SIMD2<Float>(repeating: -.infinity)
                while sample < upper {
                    try Task.checkCancellation()
                    let frames = Int(min(Int64(block), upper - sample))
                    mixer.render(from: sample, frameCount: frames, into: channels)
                    for c in channels.indices {
                        for i in 0..<frames {
                            let value = channels[c][i]
                            low[c] = min(low[c], value)
                            high[c] = max(high[c], value)
                        }
                    }
                    sample += Int64(frames)
                }
                for c in channels.indices { peaks[c][column] = WaveformColumn(min: low[c], max: high[c]) }
            }
        }
        return peaks
    }
}
