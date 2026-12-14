// OWNER: lead (contract)
import Foundation

/// How a layer's picture combines with what is beneath it. The names and order are After Effects'.
/// Raw values are stable: projects store them.
public enum BlendMode: String, Codable, Sendable, CaseIterable {
    case normal
    case darken, multiply, colorBurn, linearBurn, darkerColor
    case add, lighten, screen, colorDodge, lighterColor
    case overlay, softLight, hardLight, linearLight, vividLight, pinLight, hardMix
    case difference, exclusion, subtract, divide
    case hue, saturation, color, luminosity
    case stencilAlpha, stencilLuma, silhouetteAlpha, silhouetteLuma

    public var displayName: String {
        switch self {
        case .normal: "Normal"
        case .darken: "Darken"
        case .multiply: "Multiply"
        case .colorBurn: "Color Burn"
        case .linearBurn: "Linear Burn"
        case .darkerColor: "Darker Color"
        case .add: "Add"
        case .lighten: "Lighten"
        case .screen: "Screen"
        case .colorDodge: "Color Dodge"
        case .lighterColor: "Lighter Color"
        case .overlay: "Overlay"
        case .softLight: "Soft Light"
        case .hardLight: "Hard Light"
        case .linearLight: "Linear Light"
        case .vividLight: "Vivid Light"
        case .pinLight: "Pin Light"
        case .hardMix: "Hard Mix"
        case .difference: "Difference"
        case .exclusion: "Exclusion"
        case .subtract: "Subtract"
        case .divide: "Divide"
        case .hue: "Hue"
        case .saturation: "Saturation"
        case .color: "Color"
        case .luminosity: "Luminosity"
        case .stencilAlpha: "Stencil Alpha"
        case .stencilLuma: "Stencil Luma"
        case .silhouetteAlpha: "Silhouette Alpha"
        case .silhouetteLuma: "Silhouette Luma"
        }
    }
}

/// How a mask combines with the masks above it in the layer's list.
public enum MaskMode: String, Codable, Sendable, CaseIterable {
    case none, add, subtract, intersect, lighten, darken, difference
}

/// A mask: a path in the layer's pixel space that limits where the layer shows.
///
/// With `c` this mask's coverage (after expansion, feather and inversion, times its opacity) and `a`
/// the coverage accumulated from the masks before it: add `a + c − a·c`, subtract `a·(1 − c)`,
/// intersect `a·c`, lighten `max(a, c)`, darken `min(a, c)`, difference `a + c − 2·a·c`. The first
/// enabled mask starts from 0 for add, lighten and difference, from 1 for subtract, intersect and
/// darken. No enabled masks = full coverage. Masks apply before effects.
public struct Mask: Hashable, Codable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var mode: MaskMode
    public var isInverted: Bool
    public var isLocked: Bool
    public var label: LabelColor
    /// Kind `.path`, one contour, in layer pixels.
    public var path: AnimatedProperty
    /// Kind `.vec2`: feather in pixels, horizontal and vertical (the standard deviation of the blur
    /// applied to the coverage, times 2 — a feather of 10 softens about 10 px either side of the edge).
    public var feather: AnimatedProperty
    /// Percent.
    public var opacity: AnimatedProperty
    /// Pixels; positive grows the mask, negative shrinks it.
    public var expansion: AnimatedProperty

    public init(id: UUID = UUID(), name: String = "Mask 1", path: BezierPath, mode: MaskMode = .add, isInverted: Bool = false) {
        self.id = id
        self.name = name
        self.mode = mode
        self.isInverted = isInverted
        isLocked = false
        label = .yellow
        self.path = AnimatedProperty(.path(path))
        feather = .vec2(0, 0)
        opacity = .number(100)
        expansion = .number(0)
    }

    public static let specs: [PropertySpec] = [
        .path("path", "Mask Path"),
        .vec2("feather", "Mask Feather", default: .zero, unit: .pixels),
        .number("opacity", "Mask Opacity", default: 100, min: 0, max: 100, unit: .percent),
        .number("expansion", "Mask Expansion", default: 0, slider: -100...100, unit: .pixels),
    ]

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.value(.id, or: UUID()), name: try c.value(.name, or: "Mask"), path: .empty,
                  mode: c.lenient(.mode, or: .add), isInverted: try c.value(.isInverted, or: false))
        isLocked = try c.value(.isLocked, or: false)
        label = c.lenient(.label, or: .yellow)
        path = try c.value(.path, or: AnimatedProperty(.path(.empty)))
        feather = try c.value(.feather, or: .vec2(0, 0))
        opacity = try c.value(.opacity, or: .number(100))
        expansion = try c.value(.expansion, or: .number(0))
    }
}

/// Which channel of the matte layer's picture a track matte reads.
public enum MatteChannel: String, Codable, Sendable, CaseIterable {
    case alpha, luma
}

/// A track matte: another layer of the same composition whose picture limits where this layer shows.
///
/// The matte is the provider's **isolated picture**: its own source after its masks, effects, transform
/// and opacity (and its own matte), before it is blended with anything else. Alpha matte: m = that
/// picture's alpha. Luma matte: m = clamp(0.2126 R + 0.7152 G + 0.0722 B) of its premultiplied colour.
/// Inverted: 1 − m. Outside the provider's in/out range m = 0 (before inversion). One layer may be the
/// matte of several others, at any position in the stack; whether it also draws itself is its own
/// `isVisible` switch (assigning a matte turns the provider's eye off, as After Effects does).
public struct TrackMatte: Hashable, Codable, Sendable {
    public var layerID: UUID
    public var channel: MatteChannel
    public var isInverted: Bool

    public init(layerID: UUID, channel: MatteChannel = .alpha, isInverted: Bool = false) {
        self.layerID = layerID
        self.channel = channel
        self.isInverted = isInverted
    }
}

/// The per-layer switches of the timeline's columns.
public struct LayerSwitches: Hashable, Codable, Sendable {
    /// The eye: the layer draws itself in the stack. A hidden layer can still be a parent or a matte.
    public var isVisible = true
    /// The speaker: the layer's sound is heard.
    public var isAudible = true
    /// When any layer of a composition is solo, only solo layers draw and sound.
    public var isSolo = false
    public var isLocked = false
    /// Hidden from the timeline outline while the composition's "hide shy layers" is on. Still renders.
    public var isShy = false
    /// Shown in its own composition's viewer only: left out of nested and final renders.
    public var isGuide = false
    public var hasMotionBlur = false
    public var is3D = false
    /// An adjustment layer draws nothing itself: its effects apply to the composite of everything
    /// beneath it, where its own alpha (its source, masks, opacity and matte) says.
    public var isAdjustment = false
    /// Shape and text layers always rasterise at the output's resolution. For a precomp this switch
    /// (collapse transformations) composites its layers straight into the parent; Round 1 ignores it.
    public var collapsesTransformations = false
    /// Off = the layer's effects are skipped (the fx switch).
    public var effectsEnabled = true
    /// The layer shows only where the composite beneath it is opaque.
    public var preservesTransparency = false
    /// Frame blending (movie footage only): when the layer's timing lands between two frames of the
    /// file — it is slowed, conformed or remapped — the two frames are mixed in proportion instead of
    /// the nearer one being shown. See `PlannedContent.mediaBlend`.
    public var blendsFrames = false

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isVisible = try c.value(.isVisible, or: true)
        isAudible = try c.value(.isAudible, or: true)
        isSolo = try c.value(.isSolo, or: false)
        isLocked = try c.value(.isLocked, or: false)
        isShy = try c.value(.isShy, or: false)
        isGuide = try c.value(.isGuide, or: false)
        hasMotionBlur = try c.value(.hasMotionBlur, or: false)
        is3D = try c.value(.is3D, or: false)
        isAdjustment = try c.value(.isAdjustment, or: false)
        collapsesTransformations = try c.value(.collapsesTransformations, or: false)
        effectsEnabled = try c.value(.effectsEnabled, or: true)
        preservesTransparency = try c.value(.preservesTransparency, or: false)
        blendsFrames = try c.value(.blendsFrames, or: false)
    }
}

/// A layer's Transform group.
///
/// For a 2D layer `anchorPoint`, `position` and `scale` hold `.vec2` and the 3D-only properties are
/// ignored; `Layer.setThreeD` converts them to `.vec3` and back. The matrix that carries the layer's
/// own pixel space (origin at the picture's top-left) into its parent's space is
/// `T(position) · R · S(scale / 100) · T(−anchorPoint)` (applied to column vectors, so the anchor moves
/// to the origin first). For a 2D layer `R = Rz(rotation)`. For a 3D layer
/// `R = Rx(orientation.x) · Ry(orientation.y) · Rz(orientation.z) · Rx(xRotation) · Ry(yRotation) · Rz(rotation)`,
/// as After Effects has it. With no parent, the "parent's space" is the composition.
/// `LayerTransform.matrix` (PropertyAccess.swift) is the one implementation of this.
public struct LayerTransform: Hashable, Codable, Sendable {
    /// Pixels in the layer's own space. Spatial.
    public var anchorPoint: AnimatedProperty
    /// Pixels in the parent's space (the composition's when there is no parent). Spatial.
    public var position: AnimatedProperty
    /// Percent. Negative values mirror.
    public var scale: AnimatedProperty
    /// Degrees clockwise (z rotation).
    public var rotation: AnimatedProperty
    /// Percent.
    public var opacity: AnimatedProperty
    /// 3D layers only: degrees about x, y, z.
    public var orientation: AnimatedProperty
    public var xRotation: AnimatedProperty
    public var yRotation: AnimatedProperty
    /// Separate Dimensions (After Effects' name). Nil: Position is the one spatial property `position`.
    /// Non-nil: Position's X, Y and (3D layers and cameras) Z are independent number properties at
    /// `transform/xPosition`, `transform/yPosition`, `transform/zPosition`, and `transform/position`
    /// is not a property of the layer (`property(at:)` returns nil for it). While separated, `position`
    /// keeps only its value kind (`.vec2` or `.vec3`, following the layer's dimensionality), no keyframes
    /// and no expression. Read the keyframed position either way with `positionValue(at:)`; change it
    /// with `setPositionValue(_:at:)` or `translatePosition(by:)`. Convert with `Layer.separatePosition()`
    /// and `Layer.joinPosition()` (SeparateDimensions.swift).
    public var separatedPosition: SeparatedPosition?

    /// A transform that centres a `size` picture in a `compositionSize` composition, as a new layer gets.
    public init(anchor: Vec2 = .zero, position: Vec2 = .zero) {
        anchorPoint = .vec2(anchor.x, anchor.y, spatial: true)
        self.position = .vec2(position.x, position.y, spatial: true)
        scale = .vec2(100, 100)
        rotation = .number(0)
        opacity = .number(100)
        orientation = .vec3(0, 0, 0)
        xRotation = .number(0)
        yRotation = .number(0)
    }

    public static func specs(is3D: Bool) -> [PropertySpec] {
        var list: [PropertySpec] = is3D
            ? [.vec3("anchorPoint", "Anchor Point", default: .zero, unit: .pixels, spatial: true),
               .vec3("position", "Position", default: .zero, unit: .pixels, spatial: true),
               .vec3("scale", "Scale", default: Vec3(100, 100, 100), unit: .percent),
               .vec3("orientation", "Orientation", default: .zero, unit: .degrees),
               .number("xRotation", "X Rotation", default: 0, unit: .degrees),
               .number("yRotation", "Y Rotation", default: 0, unit: .degrees)]
            : [.vec2("anchorPoint", "Anchor Point", default: .zero, unit: .pixels, spatial: true),
               .vec2("position", "Position", default: .zero, unit: .pixels, spatial: true),
               .vec2("scale", "Scale", default: Vec2(100, 100), unit: .percent)]
        list.append(.number("rotation", is3D ? "Z Rotation" : "Rotation", default: 0, unit: .degrees))
        list.append(.number("opacity", "Opacity", default: 100, min: 0, max: 100, unit: .percent))
        return list
    }

    /// The transform's rows with Position separated or not: separated, Position's row is replaced by
    /// X Position, Y Position and (3D) Z Position, in that place.
    public static func specs(is3D: Bool, separated: Bool) -> [PropertySpec] {
        let list = specs(is3D: is3D)
        guard separated, let index = list.firstIndex(where: { $0.id == "position" }) else { return list }
        var result = list
        result.replaceSubrange(index...index, with: positionDimensionSpecs(is3D: is3D))
        return result
    }

    /// X Position, Y Position and (3D) Z Position.
    public static func positionDimensionSpecs(is3D: Bool) -> [PropertySpec] {
        var specs: [PropertySpec] = [.number("xPosition", "X Position", default: 0, unit: .pixels),
                                     .number("yPosition", "Y Position", default: 0, unit: .pixels)]
        if is3D { specs.append(.number("zPosition", "Z Position", default: 0, unit: .pixels)) }
        return specs
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        anchorPoint = c.lenient(.anchorPoint, or: anchorPoint)
        position = c.lenient(.position, or: position)
        scale = c.lenient(.scale, or: scale)
        rotation = c.lenient(.rotation, or: rotation)
        opacity = c.lenient(.opacity, or: opacity)
        orientation = c.lenient(.orientation, or: orientation)
        xRotation = c.lenient(.xRotation, or: xRotation)
        yRotation = c.lenient(.yRotation, or: yRotation)
        separatedPosition = c.lenientOptional(.separatedPosition)
        if separatedPosition != nil {
            position.keyframes = []
            position.expression = nil
        }
    }
}

/// Position's dimensions as independent number properties (pixels, not spatial), when a layer's
/// Position is separated. `z` is always stored and is used only by 3D layers and cameras, so switching
/// a separated layer between 2D and 3D keeps it.
public struct SeparatedPosition: Hashable, Codable, Sendable {
    public var x: AnimatedProperty
    public var y: AnimatedProperty
    public var z: AnimatedProperty

    public init(x: AnimatedProperty, y: AnimatedProperty, z: AnimatedProperty = .number(0)) {
        self.x = x
        self.y = y
        self.z = z
    }

    /// The property of dimension 0 (x), 1 (y) or 2 (z).
    public subscript(dimension: Int) -> AnimatedProperty {
        get { dimension == 0 ? x : (dimension == 1 ? y : z) }
        set {
            switch dimension {
            case 0: x = newValue
            case 1: y = newValue
            default: z = newValue
            }
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = c.lenient(.x, or: .number(0))
        y = c.lenient(.y, or: .number(0))
        z = c.lenient(.z, or: .number(0))
        for d in 0..<3 where self[d].kind != .number { self[d] = .number(self[d].base.components?.first ?? 0) }
    }
}

/// A flat colour of a given size.
public struct SolidSource: Hashable, Codable, Sendable {
    public var color: RGBAColor
    public var size: PixelSize

    public init(color: RGBAColor, size: PixelSize) {
        self.color = color
        self.size = size
    }
}

/// A camera layer's options. Property ids: `zoom` (pixels: the distance at which a layer appears at
/// 100%; the horizontal angle of view is `2·atan(compWidth / (2·zoom))`), `pointOfInterest` (vec3 px,
/// two-node cameras), `depthOfField` (toggle), `focusDistance` (px), `aperture` (px), `blurLevel` (%).
/// The camera sits at its layer position looking at the point of interest (two-node) or along +z
/// turned by its rotation (one-node). Round 1 stores cameras and draws in 2D; Round 2 renders them.
public struct CameraData: Hashable, Codable, Sendable {
    public var isTwoNode: Bool
    public var properties: [String: AnimatedProperty]

    public init(zoom: Double = 2666.667, isTwoNode: Bool = true) {
        self.isTwoNode = isTwoNode
        var values: [String: AnimatedProperty] = [:]
        for spec in Self.specs { values[spec.id] = spec.makeProperty() }
        values["zoom"] = .number(zoom)
        properties = values
    }

    public static let specs: [PropertySpec] = [
        .vec3("pointOfInterest", "Point of Interest", default: .zero, unit: .pixels, spatial: true),
        .number("zoom", "Zoom", default: 2666.667, min: 1, slider: 100...10_000, unit: .pixels),
        .toggle("depthOfField", "Depth of Field", default: false),
        .number("focusDistance", "Focus Distance", default: 2666.667, min: 1, slider: 100...10_000, unit: .pixels),
        .number("aperture", "Aperture", default: 25, min: 0, slider: 0...500, unit: .pixels),
        .number("blurLevel", "Blur Level", default: 100, min: 0, slider: 0...500, unit: .percent),
    ]
}

/// What a layer shows.
public enum LayerSource: Hashable, Codable, Sendable {
    /// A file in the project (movie, still, image sequence or sound).
    case footage(assetID: UUID)
    case solid(SolidSource)
    case text(TextLayerData)
    case shape(ShapeLayerData)
    /// Nothing: a null object, used as a parent. Its space is 100 × 100 pixels.
    case null
    case camera(CameraData)
    /// Another composition, drawn first and then treated as this layer's picture.
    case precomp(compositionID: UUID)

    public var assetID: UUID? { if case .footage(let id) = self { id } else { nil } }
    public var compositionID: UUID? { if case .precomp(let id) = self { id } else { nil } }
    public var text: TextLayerData? { if case .text(let data) = self { data } else { nil } }
    public var shape: ShapeLayerData? { if case .shape(let data) = self { data } else { nil } }
    public var camera: CameraData? { if case .camera(let data) = self { data } else { nil } }

    /// True for sources that produce a picture of their own.
    public var hasPicture: Bool {
        switch self {
        case .null, .camera: false
        default: true
        }
    }

    public var kindName: String {
        switch self {
        case .footage: "Footage"
        case .solid: "Solid"
        case .text: "Text"
        case .shape: "Shape"
        case .null: "Null Object"
        case .camera: "Camera"
        case .precomp: "Composition"
        }
    }
}

/// A named point (or span) in time on a layer or a composition.
public struct Marker: Hashable, Codable, Sendable, Identifiable {
    public var id: UUID
    /// Layer markers: layer time. Composition markers: composition time.
    public var time: MediaTime
    public var duration: MediaTime
    public var comment: String
    public var label: LabelColor

    public init(id: UUID = UUID(), time: MediaTime, duration: MediaTime = .zero, comment: String = "", label: LabelColor = .teal) {
        self.id = id
        self.time = time
        self.duration = duration
        self.comment = comment
        self.label = label
    }
}

/// One layer of a composition.
///
/// **Three clocks.** Composition time `t`. The layer draws while `inPoint ≤ t < outPoint`. Layer time
/// `a = t − startTime` is the clock of everything animated on the layer: its keyframes, masks, effects
/// and markers. Source time (which frame of a movie or of a nested composition shows) is
/// `a × 100 / stretch` — or, with time remapping on, `timeRemap`'s value at `a`, in seconds. A negative
/// stretch plays the source backward from its last frame. Moving a layer in time shifts `startTime`,
/// `inPoint` and `outPoint` together; trimming changes only `inPoint` or `outPoint`.
public struct Layer: Identifiable, Hashable, Codable, Sendable {
    private var storage: LayerStorage

    private mutating func makeUniqueStorage() {
        if !isKnownUniquelyReferenced(&storage) {
            storage = LayerStorage(storage.value, invalidPropertyPaths: storage.invalidPropertyPaths)
        }
    }

    var invalidPropertyPaths: [PropertyPath] { storage.invalidPropertyPaths }

    mutating func editPropertyStorage(_ edit: (inout LayerData) -> Void) {
        makeUniqueStorage()
        edit(&storage.value)
        rebuildPropertyIntegrity()
    }

    private mutating func rebuildPropertyIntegrity() {
        var invalid: [PropertyPath] = []
        var firstKeyed: AnimatedProperty?
        var keys = Set<UUID>()
        visitStoredProperties { path, property in
            var isValid = property.hasValidKeyStorage
            if property.isAnimated {
                if let firstKeyed {
                    if keys.isEmpty {
                        keys.reserveCapacity(firstKeyed.keyframes.count + property.keyframes.count)
                        for key in firstKeyed.keyframes { keys.insert(key.id) }
                    }
                    for key in property.keyframes where !keys.insert(key.id).inserted { isValid = false }
                } else { firstKeyed = property }
            }
            if !isValid { invalid.append(path) }
        }
        storage.invalidPropertyPaths = invalid
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.storage === rhs.storage || lhs.storage.value == rhs.storage.value
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(storage.value)
    }

    public var id: UUID {
        _read { yield storage.value.id }
        _modify { makeUniqueStorage(); yield &storage.value.id }
    }
    public var name: String {
        _read { yield storage.value.name }
        _modify { makeUniqueStorage(); yield &storage.value.name }
    }
    public var source: LayerSource {
        _read { yield storage.value.source }
        set {
            makeUniqueStorage()
            storage.value.source = newValue
            storage.value.opaqueSource = nil
            rebuildPropertyIntegrity()
        }
    }
    private var opaqueSource: OpaqueProjectValue? {
        _read { yield storage.value.opaqueSource }
        _modify { makeUniqueStorage(); yield &storage.value.opaqueSource }
    }
    enum CodingKeys: String, CodingKey {
        case id, name, source, label, comment, startTime, inPoint, outPoint, stretch
        case isTimeRemapEnabled, timeRemap, parentID, matte, blendMode, switches
        case transform, masks, effects, audioLevels, markers
    }
    public var label: LabelColor {
        _read { yield storage.value.label }
        _modify { makeUniqueStorage(); yield &storage.value.label }
    }
    public var comment: String {
        _read { yield storage.value.comment }
        _modify { makeUniqueStorage(); yield &storage.value.comment }
    }

    /// The composition time at which layer time is zero.
    public var startTime: MediaTime {
        _read { yield storage.value.startTime }
        _modify { makeUniqueStorage(); yield &storage.value.startTime }
    }
    /// Composition time, frame-aligned. `inPoint < outPoint`.
    public var inPoint: MediaTime {
        _read { yield storage.value.inPoint }
        _modify { makeUniqueStorage(); yield &storage.value.inPoint }
    }
    public var outPoint: MediaTime {
        _read { yield storage.value.outPoint }
        _modify { makeUniqueStorage(); yield &storage.value.outPoint }
    }
    /// Percent: 100 = the source's own speed, 200 = half speed, −100 = backward. Never zero.
    public var stretch: Double {
        _read { yield storage.value.stretch }
        _modify { makeUniqueStorage(); yield &storage.value.stretch }
    }
    public var isTimeRemapEnabled: Bool {
        _read { yield storage.value.isTimeRemapEnabled }
        _modify { makeUniqueStorage(); yield &storage.value.isTimeRemapEnabled }
    }
    /// Kind `.number`, seconds of source time. Used when `isTimeRemapEnabled`.
    public var timeRemap: AnimatedProperty {
        _read { yield storage.value.timeRemap }
        _modify {
            makeUniqueStorage()
            defer { rebuildPropertyIntegrity() }
            yield &storage.value.timeRemap
        }
    }

    /// Another layer of the same composition whose transform this layer's is relative to.
    public var parentID: UUID? {
        _read { yield storage.value.parentID }
        _modify { makeUniqueStorage(); yield &storage.value.parentID }
    }
    public var matte: TrackMatte? {
        _read { yield storage.value.matte }
        _modify { makeUniqueStorage(); yield &storage.value.matte }
    }
    public var blendMode: BlendMode {
        _read { yield storage.value.blendMode }
        set {
            makeUniqueStorage()
            storage.value.blendMode = newValue
            storage.value.opaqueBlendMode = nil
        }
    }
    public var switches: LayerSwitches {
        _read { yield storage.value.switches }
        _modify { makeUniqueStorage(); yield &storage.value.switches }
    }

    public var transform: LayerTransform {
        _read { yield storage.value.transform }
        _modify {
            makeUniqueStorage()
            defer { rebuildPropertyIntegrity() }
            yield &storage.value.transform
        }
    }
    /// In the order they combine: the first is applied first.
    public var masks: [Mask] {
        _read { yield storage.value.masks }
        _modify {
            makeUniqueStorage()
            defer { rebuildPropertyIntegrity() }
            yield &storage.value.masks
        }
    }
    /// In the order they apply: the first is applied first.
    public var effects: [EffectInstance] {
        _read { yield storage.value.effects }
        _modify {
            makeUniqueStorage()
            defer { rebuildPropertyIntegrity() }
            yield &storage.value.effects
        }
    }
    /// Kind `.vec2`: left and right level in decibels (0 = unchanged).
    public var audioLevels: AnimatedProperty {
        _read { yield storage.value.audioLevels }
        _modify {
            makeUniqueStorage()
            defer { rebuildPropertyIntegrity() }
            yield &storage.value.audioLevels
        }
    }
    public var markers: [Marker] {
        _read { yield storage.value.markers }
        _modify { makeUniqueStorage(); yield &storage.value.markers }
    }

    public init(id: UUID = UUID(), name: String, source: LayerSource, startTime: MediaTime = .zero, inPoint: MediaTime = .zero,
                outPoint: MediaTime, transform: LayerTransform = LayerTransform()) {
        storage = LayerStorage(LayerData(id: id, name: name, source: source, label: Layer.defaultLabel(for: source),
                                         comment: "", startTime: startTime, inPoint: inPoint, outPoint: outPoint,
                                         stretch: 100, isTimeRemapEnabled: false, timeRemap: .number(0), parentID: nil,
                                         matte: nil, blendMode: .normal, switches: LayerSwitches(), transform: transform,
                                         masks: [], effects: [], audioLevels: .vec2(0, 0), markers: [],
                                         opaqueSource: nil, opaqueBlendMode: nil))
        rebuildPropertyIntegrity()
    }

    public static func defaultLabel(for source: LayerSource) -> LabelColor {
        switch source {
        case .footage: .cerulean
        case .solid: .rose
        case .text: .mango
        case .shape: .blue
        case .null: .tan
        case .camera: .lavender
        case .precomp: .violet
        }
    }

    public var range: TimeRange { TimeRange(start: inPoint, end: outPoint) }

    /// True while the layer is in range at composition time `time`.
    public func isActive(at time: MediaTime) -> Bool { time >= inPoint && time < outPoint }

    /// Layer time for a composition time.
    public func layerTime(at time: MediaTime) -> MediaTime { time - startTime }

    /// Source time for a composition time, from stretch alone (time remapping is applied by PhasmaEval,
    /// which can also evaluate an expression on it). `sourceDuration` is needed to play backward.
    public func sourceTime(at time: MediaTime, sourceDuration: MediaTime = .zero) -> MediaTime {
        let a = layerTime(at: time)
        guard stretch != 0, stretch.isFinite else { return a }
        let scaled = a.scaled(by: 100 / abs(stretch))
        return stretch < 0 ? sourceDuration - scaled : scaled
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let knownSource: LayerSource? = c.lenientOptional(.source)
        let source = knownSource ?? .null
        self.init(id: try c.value(.id, or: UUID()), name: try c.value(.name, or: source.kindName), source: source,
                  startTime: try c.value(.startTime, or: .zero), inPoint: try c.value(.inPoint, or: .zero),
                  outPoint: try c.value(.outPoint, or: MediaTime(seconds: 1)), transform: try c.value(.transform, or: LayerTransform()))
        if knownSource == nil { opaqueSource = c.lenientOptional(.source) }
        label = c.lenient(.label, or: Layer.defaultLabel(for: source))
        comment = try c.value(.comment, or: "")
        stretch = try c.value(.stretch, or: 100)
        if stretch == 0 || !stretch.isFinite { stretch = 100 }
        isTimeRemapEnabled = try c.value(.isTimeRemapEnabled, or: false)
        storage.value.timeRemap = c.lenient(.timeRemap, or: .number(0))
        parentID = try c.decodeIfPresent(UUID.self, forKey: .parentID)
        matte = c.lenientOptional(.matte)
        if let mode: String = c.lenientOptional(.blendMode) {
            if let known = BlendMode(rawValue: mode) { blendMode = known }
            else { storage.value.opaqueBlendMode = mode }
        }
        switches = try c.value(.switches, or: LayerSwitches())
        storage.value.masks = try c.lenientArray(.masks)
        storage.value.effects = try c.lenientArray(.effects)
        storage.value.audioLevels = c.lenient(.audioLevels, or: .vec2(0, 0))
        markers = try c.lenientArray(.markers)
        rebuildPropertyIntegrity()
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        if let opaqueSource { try c.encode(opaqueSource, forKey: .source) }
        else { try c.encode(source, forKey: .source) }
        try c.encode(label, forKey: .label)
        try c.encode(comment, forKey: .comment)
        try c.encode(startTime, forKey: .startTime)
        try c.encode(inPoint, forKey: .inPoint)
        try c.encode(outPoint, forKey: .outPoint)
        try c.encode(stretch, forKey: .stretch)
        try c.encode(isTimeRemapEnabled, forKey: .isTimeRemapEnabled)
        try c.encode(timeRemap, forKey: .timeRemap)
        try c.encodeIfPresent(parentID, forKey: .parentID)
        try c.encodeIfPresent(matte, forKey: .matte)
        try c.encode(storage.value.opaqueBlendMode ?? blendMode.rawValue, forKey: .blendMode)
        try c.encode(switches, forKey: .switches)
        try c.encode(transform, forKey: .transform)
        try c.encode(masks, forKey: .masks)
        try c.encode(effects, forKey: .effects)
        try c.encode(audioLevels, forKey: .audioLevels)
        try c.encode(markers, forKey: .markers)
    }

}
