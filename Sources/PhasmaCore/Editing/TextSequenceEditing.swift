// OWNER: lead (contract).
import Foundation

extension Composition {
    /// "Convert Timing to Progress Keys": replaces a sequence selector's clock with keyframes on its
    /// `progress` property that describe the same motion, and switches its anchor to `manual`, so the
    /// timing can be shaped in the graph editor. Order, spread, response and polarity are unchanged.
    ///
    /// The keys are linear, in layer time, at the gesture's real start and end (for `repeat`, at every
    /// turning point from one period before the in point to one after the out point). The layer's
    /// trims at this moment are frozen in: a later trim no longer moves the motion. A layer with no
    /// room for the gesture (one frame) gets a constant progress at rest.
    ///
    /// Throws when the selector isn't found, isn't a sequence, or is already manual.
    public mutating func convertSequenceTimingToProgressKeys(selector selectorID: UUID, animator animatorID: UUID, layer layerID: UUID) throws {
        guard let index = layerIndex(layerID), case .text(var data) = layers[index].source,
              let a = data.animators.firstIndex(where: { $0.id == animatorID }),
              let s = data.animators[a].selectors.firstIndex(where: { $0.id == selectorID }) else {
            throw PhasmaError("The selector to convert is no longer on the layer.")
        }
        var selector = data.animators[a].selectors[s]
        guard selector.kindID == TextSelectorKind.sequence else { throw PhasmaError("Only a sequence selector has timing to convert.") }
        let timing = selector.timing ?? TextSequenceTiming()
        guard timing.anchorID != TextSequenceAnchor.manual, TextSequenceAnchor.all.contains(timing.anchorID) else {
            throw PhasmaError("“\(selector.name)” already takes its timing from Progress.")
        }
        let layer = layers[index]
        let first = layer.inPoint.ticks - layer.startTime.ticks
        let last = layer.outPoint.ticks - frameRate.frameDuration.ticks - layer.startTime.ticks
        let duration = max(timing.duration.ticks, 1), offset = timing.offset.ticks
        func key(_ ticks: Int64, _ percent: Double) -> Keyframe { Keyframe(time: MediaTime(ticks: ticks), value: .number(percent)) }
        var property = AnimatedProperty(.number(0))
        switch timing.anchorID {
        case TextSequenceAnchor.layerIn, TextSequenceAnchor.layerOut:
            let d = min(duration, max(0, last - first))
            if d == 0 {
                property = AnimatedProperty(.number(selector.polarityID == TextSequencePolarity.apply ? 0 : 100))
            } else {
                let start = timing.anchorID == TextSequenceAnchor.layerIn ? first + offset : last + offset - d
                property = AnimatedProperty(.number(0), keyframes: [key(start, 0), key(start + d, 100)])
            }
        case TextSequenceAnchor.layerTime:
            property = AnimatedProperty(.number(0), keyframes: [key(offset, 0), key(offset + duration, 100)])
        default: // repeat
            func turn(_ ticks: Int64, roundingUp: Bool) -> Int64 {
                let q = (ticks - offset) / duration, r = (ticks - offset) % duration
                return roundingUp ? (r > 0 ? q + 1 : q) : (r < 0 ? q - 1 : q)
            }
            let from = turn(first, roundingUp: false) - 1, to = turn(max(last, first), roundingUp: true) + 1
            property = AnimatedProperty(.number(0), keyframes: (from...to).map { k in
                key(offset + k * duration, k % 2 == 0 ? 0 : 100)
            })
        }
        selector.properties["progress"] = property
        selector.timing = TextSequenceTiming(anchorID: TextSequenceAnchor.manual, duration: timing.duration, offset: timing.offset)
        data.animators[a].selectors[s] = selector
        layers[index].source = .text(data)
    }
}
