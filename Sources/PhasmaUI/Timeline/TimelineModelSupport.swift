// OWNER: Timeline. Small helpers the timeline uses on top of Core's editing operations. (This began as
// the timeline's Round 1 stand-ins for Core; the operations and types Core now provides — keyframe
// locators, clipboards, moving, scaling, easing, copying and pasting keyframes, layer in/out points,
// parenting, mattes — were replaced by Core's at the merge.)
import Foundation
import PhasmaCore

extension Composition {
    /// Keyframe locators grouped by layer, then property: the keys' ids.
    static func grouped(_ keys: [KeyframeLocator]) -> [UUID: [PropertyPath: Set<UUID>]] {
        var result: [UUID: [PropertyPath: Set<UUID>]] = [:]
        for key in keys { result[key.layerID, default: [:]][key.path, default: []].insert(key.keyframeID) }
        return result
    }
}

extension AnimatedProperty {
    /// How many `TemporalEase` entries a key of this property carries: one per dimension for numbers
    /// that ease separately, one for spatial properties and single-progress kinds.
    var easeEntryCount: Int {
        guard !isSpatial, base.components != nil, kind != .color else { return 1 }
        return kind.dimensions
    }
}

extension AnimatedProperty {
    /// Applies `transform` to the constant value and every key's value.
    mutating func mapValues(_ transform: (PropertyValue) -> PropertyValue) {
        base = transform(base)
        for i in keyframes.indices { keyframes[i].value = transform(keyframes[i].value) }
    }
}
