import Foundation
import PhasmaCore
import PhasmaEval

extension EngineServices {
    func bakeTrack(_ result: TrackResult, request: TrackRequest, layerID: UUID,
                   compositionID: UUID, project: Project) throws -> [Keyframe] {
        guard let composition = project.composition(compositionID),
              let layer = composition.layers.first(where: { $0.id == layerID }),
              case .footage(let assetID) = layer.source, let asset = project.asset(assetID), asset.hasVideo else {
            throw PhasmaError("Select a footage layer to apply the motion track.")
        }
        guard !layer.switches.is3D else { throw PhasmaError("Motion tracking can only be applied to a 2D layer.") }
        guard asset.url.standardizedFileURL == request.asset.url.standardizedFileURL else {
            throw PhasmaError("This motion track is for a different source file.")
        }
        guard let first = result.samples.first, let last = result.samples.last else { return [] }
        let evaluator = Evaluator(project: project)
        let rate = composition.frameRate
        let start = max(.zero, layer.inPoint)
        let end = min(layer.outPoint, composition.duration)
        guard start < end else { return [] }

        func center(at time: MediaTime) -> Vec2? {
            guard time >= first.time, time <= last.time else { return nil }
            // A frame request can fall inside the display interval of a variable-rate sample.
            var low = 0, high = result.samples.count
            while low < high {
                let mid = (low + high) / 2
                if result.samples[mid].time <= time { low = mid + 1 } else { high = mid }
            }
            return low > 0 ? result.samples[low - 1].center : nil
        }

        var keys: [Keyframe] = []
        var index = rate.frameIndex(at: start)
        if rate.time(ofFrame: index) < start { index += 1 }
        while rate.time(ofFrame: index) < end {
            let time = rate.time(ofFrame: index)
            index += 1
            let render = RenderRequest(time: time, allowsMotionBlur: false)
            guard let planned = evaluator.plan(compositionID, render)?.layers.first(where: { $0.layerID == layerID }),
                  planned.drawsInStack, let sample = planned.samples.first, sample.isActive else { continue }
            let point: Vec2?
            switch sample.content {
            case .media(let media, _): point = center(at: media.time)
            case .mediaBlend(let first, let second, let weight, _):
                if let a = center(at: first.time), let b = center(at: second.time) {
                    point = a + (b - a) * weight
                } else { point = nil }
            default: point = nil
            }
            guard let point else { continue }
            keys.append(Keyframe(time: time, value: .vec2(sample.transform.apply(point))))
        }
        return keys
    }
}
