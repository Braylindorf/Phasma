import Foundation
import PhasmaCore

extension Evaluator {
    /// Samples the expression-applied value curve in composition time, including the two endpoints.
    /// A zero-length range produces one point.
    public func valueCurve(of address: PropertyAddress, over range: TimeRange, sampleCount: Int = 64)
        -> [(time: MediaTime, value: PropertyValue)] {
        let evaluation = Evaluation(self)
        guard let (layer, property) = evaluation.property(address) else { return [] }
        return sampleTimes(in: range, count: sampleCount).map { time in
            (time, evaluation.sample(property, path: address.path, layer: layer, in: address.compositionID, at: time))
        }
    }

    /// Samples the expression-applied speed magnitude, in property units per second, over the range.
    public func speedCurve(of address: PropertyAddress, over range: TimeRange, sampleCount: Int = 64)
        -> [(time: MediaTime, speed: Double)] {
        let evaluation = Evaluation(self)
        guard let (layer, property) = evaluation.property(address), property.kind.dimensions > 0 else { return [] }
        return sampleTimes(in: range, count: sampleCount).map { time in
            let velocity = (try? evaluation.derivative(property, address: address, layer: layer, at: time))
                ?? property.velocity(at: layer.layerTime(at: time))
            return (time, sqrt(velocity.reduce(0) { $0 + $1 * $1 }))
        }
    }

    /// The axis-aligned bounds of the transformed layer content in composition pixels.
    public func compositionBounds(of layerID: UUID, in compositionID: UUID, at time: MediaTime) -> Rect {
        projection(of: layerID, in: compositionID, at: time)?.enclosingBounds ?? .zero
    }

    /// The topmost visible picture whose transformed content bounds contain the composition point.
    /// Uses viewer visibility, including guide layers, and the unblurred selection geometry.
    public func hitTest(_ point: Vec2, in compositionID: UUID, at time: MediaTime) -> UUID? {
        layersUnderPoint(point, in: compositionID, at: time, picturesOnly: true).first
    }

    /// The expression-applied position path in composition space, with the parent sampled at each point.
    public func motionPath(of address: PropertyAddress, over range: TimeRange, sampleCount: Int = 64)
        -> [(time: MediaTime, point: Vec3)] {
        let evaluation = Evaluation(self)
        if address.path == .position,
           let comp = index.compositions[address.compositionID],
           let layer = index.layer(address.layerID, in: comp),
           layer.isPositionSeparated {
            return sampleTimes(in: range, count: sampleCount).compactMap { time in
                guard let position = evaluation.samplePosition(layer, in: address.compositionID, at: time).vec3 else { return nil }
                let parent = layer.parentID.map { evaluation.matrix($0, in: address.compositionID, at: time) } ?? .identity
                return (time, parent.apply(position))
            }
        }
        guard let (layer, property) = evaluation.property(address), property.base.vec3 != nil else { return [] }
        return sampleTimes(in: range, count: sampleCount).compactMap { time in
            guard let position = evaluation.sample(property, path: address.path, layer: layer, in: address.compositionID,
                                                   at: time).vec3 else { return nil }
            let parent = layer.parentID.map { evaluation.matrix($0, in: address.compositionID, at: time) } ?? .identity
            return (time, parent.apply(position))
        }
    }
}

private func sampleTimes(in range: TimeRange, count: Int) -> [MediaTime] {
    guard count > 0 else { return [] }
    guard count > 1, !range.isEmpty else { return [range.start] }
    return (0..<count).map { i in
        let offset = MediaTime.mulDiv(range.duration.ticks, Int64(i), Int64(count - 1), rounding: .toNearestOrAwayFromZero)
        return range.start + MediaTime(ticks: offset)
    }
}
