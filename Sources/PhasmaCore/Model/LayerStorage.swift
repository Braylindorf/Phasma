import Foundation

/// The backing value of a layer. Document copies share the box until one copy is edited.
/// The box is private to the model and Layer checks uniqueness before every mutable access.
final class LayerStorage: @unchecked Sendable {
    var value: LayerData
    var invalidPropertyPaths: [PropertyPath]

    init(_ value: LayerData, invalidPropertyPaths: [PropertyPath] = []) {
        self.value = value
        self.invalidPropertyPaths = invalidPropertyPaths
    }
}

struct LayerData: Hashable, Sendable {
    var id: UUID
    var name: String
    var source: LayerSource
    var label: LabelColor
    var comment: String
    var startTime: MediaTime
    var inPoint: MediaTime
    var outPoint: MediaTime
    var stretch: Double
    var isTimeRemapEnabled: Bool
    var timeRemap: AnimatedProperty
    var parentID: UUID?
    var matte: TrackMatte?
    var blendMode: BlendMode
    var switches: LayerSwitches
    var transform: LayerTransform
    var masks: [Mask]
    var effects: [EffectInstance]
    var audioLevels: AnimatedProperty
    var markers: [Marker]
    var opaqueSource: OpaqueProjectValue?
    var opaqueBlendMode: String?
}
