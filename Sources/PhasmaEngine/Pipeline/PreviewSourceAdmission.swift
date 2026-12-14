import PhasmaCore
import PhasmaMedia
import PhasmaRender

extension EngineServices {
    /// A single unfiltered, forward-playing movie can release a conversion once no adjacent frame
    /// needs it. Keep short cadence repeats available for adjacent frames. Extended holds, unknown
    /// timing, proxies and compositing work keep the general layer-cache policy.
    func previewSourceRetention(in plan: FramePlan, composition: Composition, project: Project,
                                sources: SourceFrames, usesProxies: Bool) -> PreviewSourceRetention? {
        guard plan.request.intent == .preview, plan.layers.count == 1, let draw = plan.layers.first,
              draw.drawsInStack, !draw.isAdjustment, draw.matte == nil, draw.samples.count == 1,
              let sample = draw.samples.first, sample.masks.isEmpty, sample.effects.isEmpty,
              case .media(let request, _) = sample.content,
              let layer = composition.layers.first(where: { $0.id == draw.layerID }),
              layer.stretch == 100, !layer.isTimeRemapEnabled, !layer.switches.blendsFrames,
              let asset = project.asset(request.assetID), asset.kind == .video,
              !usesProxies || asset.proxyURL == nil,
              asset.interpretation.frameRate == nil, asset.interpretation.loopCount == 1,
              let native = asset.info.video?.frameRate,
              let picture = sources[request],
              let interval = media.originalSampleRange(of: picture, for: asset, at: request.time) else { return nil }

        let rate = composition.frameRate
        let index = rate.frameIndex(at: plan.time)
        let step = rate.frameDuration
        let sourceEnd = max(.zero, asset.info.duration - MediaTime(ticks: 1))
        var repeats = false
        for time in [rate.time(ofFrame: index - 1), rate.time(ofFrame: index + 1)]
            where time >= .zero && time < composition.duration && layer.isActive(at: time) {
            let local = layer.layerTime(at: time)
            let sourceTime = native.floor(min(max(.zero, local), sourceEnd))
            guard interval.contains(sourceTime) else { continue }
            // The layer extends before or after the file, or the file holds this picture for
            // more than an ordinary cadence repeat. Preserve general reuse for those holds.
            guard local >= .zero, local <= sourceEnd, interval.duration <= step + step else { return nil }
            repeats = true
        }
        return repeats ? .nearby(request) : .transient(request)
    }
}
