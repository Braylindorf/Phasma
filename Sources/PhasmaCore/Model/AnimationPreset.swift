import Foundation

/// An animation and appearance preset. Keyframe times are offsets from the preset's application time.
public struct AnimationPreset: Hashable, Codable, Sendable {
    public var name: String
    public var properties: [PropertyPath: AnimatedProperty]
    public var effects: [EffectInstance]
    public var masks: [Mask]
    public var shapeItems: [ShapeItem]

    public init(name: String, properties: [PropertyPath: AnimatedProperty] = [:], effects: [EffectInstance] = [],
                masks: [Mask] = [], shapeItems: [ShapeItem] = []) {
        self.name = name
        self.properties = properties
        self.effects = effects
        self.masks = masks
        self.shapeItems = shapeItems
    }

    /// Applies compatible properties and appends the preset's masks, effects and shape items.
    public func apply(to layerID: UUID, in composition: inout Composition, at time: MediaTime) {
        guard let index = composition.layerIndex(layerID) else { return }
        let time = composition.frameRate.round(time)
        let start = composition.layers[index].startTime
        let rate = composition.frameRate
        func timed(_ property: inout AnimatedProperty) {
            property.keyframes = AnimatedProperty.sortedUnique(property.keyframes.map { old in
                var key = old
                key.id = UUID()
                key.time = rate.round(time + key.time) - start
                return key
            })
        }
        for (path, value) in properties {
            guard composition.layers[index].property(at: path)?.kind == value.kind else { continue }
            var copy = value
            timed(&copy)
            composition.layers[index].setProperty(copy, at: path)
        }
        for var effect in effects {
            effect.id = UUID()
            effect.params.editValues(timed)
            composition.addEffect(effect, to: layerID)
        }
        for var mask in masks {
            mask.id = UUID()
            mask.mapProperties(timed)
            composition.addMask(mask, to: layerID)
        }
        for var item in shapeItems {
            item.refreshIDs()
            item.mapProperties(timed)
            composition.insertShapeItem(item, into: [], at: nil, layer: layerID)
        }
        let ids = Set(composition.layers.map(\.id))
        composition.layers[index].remapLayerInputs { ids.contains($0) ? $0 : nil }
    }
}
