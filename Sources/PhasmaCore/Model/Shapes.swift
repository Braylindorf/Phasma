// OWNER: lead (contract). PhasmaVector turns these into paths and paints; the types and the property
// ids are fixed here.
import Foundation

/// The kinds of item a shape layer's Contents can hold, as in After Effects.
public enum ShapeItemType: String, Codable, Sendable, CaseIterable {
    case group
    // Paths
    case rectangle, ellipse, polystar, path
    // Paints
    case fill, stroke, gradientFill, gradientStroke
    // Path operations
    case trimPaths, repeater, roundCorners, offsetPaths, puckerBloat, zigZag, twist, wigglePaths, mergePaths

    public var displayName: String {
        switch self {
        case .group: "Group"
        case .rectangle: "Rectangle Path"
        case .ellipse: "Ellipse Path"
        case .polystar: "Polystar Path"
        case .path: "Path"
        case .fill: "Fill"
        case .stroke: "Stroke"
        case .gradientFill: "Gradient Fill"
        case .gradientStroke: "Gradient Stroke"
        case .trimPaths: "Trim Paths"
        case .repeater: "Repeater"
        case .roundCorners: "Round Corners"
        case .offsetPaths: "Offset Paths"
        case .puckerBloat: "Pucker & Bloat"
        case .zigZag: "Zig Zag"
        case .twist: "Twist"
        case .wigglePaths: "Wiggle Paths"
        case .mergePaths: "Merge Paths"
        }
    }

    public var isPath: Bool { [.rectangle, .ellipse, .polystar, .path].contains(self) }
    public var isPaint: Bool { [.fill, .stroke, .gradientFill, .gradientStroke].contains(self) }

    private static let blendChoices = BlendMode.allCases.map(\.displayName)
    private static let capChoices = ["Butt Cap", "Round Cap", "Projecting Cap"]
    private static let joinChoices = ["Miter Join", "Round Join", "Bevel Join"]

    /// The properties an item of this type has, in outline order. Positions and sizes are pixels in
    /// the containing group's space; a group's transform maps its contents into its parent group.
    public var specs: [PropertySpec] {
        switch self {
        case .group:
            return [
                .vec2("anchorPoint", "Anchor Point", default: .zero, unit: .pixels, spatial: true, group: "Transform"),
                .vec2("position", "Position", default: .zero, unit: .pixels, spatial: true, group: "Transform"),
                .vec2("scale", "Scale", default: Vec2(100, 100), unit: .percent, group: "Transform"),
                .number("skew", "Skew", default: 0, min: -85, max: 85, group: "Transform"),
                .number("skewAxis", "Skew Axis", default: 0, unit: .degrees, group: "Transform"),
                .number("rotation", "Rotation", default: 0, unit: .degrees, group: "Transform"),
                .number("opacity", "Opacity", default: 100, min: 0, max: 100, unit: .percent, group: "Transform"),
            ]
        case .rectangle:
            return [
                .vec2("size", "Size", default: Vec2(100, 100), unit: .pixels),
                .vec2("position", "Position", default: .zero, unit: .pixels, spatial: true),
                .number("roundness", "Roundness", default: 0, min: 0, slider: 0...500, unit: .pixels),
            ]
        case .ellipse:
            return [
                .vec2("size", "Size", default: Vec2(100, 100), unit: .pixels),
                .vec2("position", "Position", default: .zero, unit: .pixels, spatial: true),
            ]
        case .polystar:
            return [
                .choice("type", "Type", ["Star", "Polygon"]),
                .number("points", "Points", default: 5, min: 3, max: 100),
                .vec2("position", "Position", default: .zero, unit: .pixels, spatial: true),
                .number("rotation", "Rotation", default: 0, unit: .degrees),
                .number("innerRadius", "Inner Radius", default: 50, min: 0, slider: 0...1000, unit: .pixels),
                .number("outerRadius", "Outer Radius", default: 100, min: 0, slider: 0...1000, unit: .pixels),
                .number("innerRoundness", "Inner Roundness", default: 0, slider: -500...500, unit: .percent),
                .number("outerRoundness", "Outer Roundness", default: 0, slider: -500...500, unit: .percent),
            ]
        case .path:
            return [.path("path", "Path")]
        case .fill:
            return [
                .choice("blendMode", "Blend Mode", Self.blendChoices),
                .choice("fillRule", "Fill Rule", ["Non-Zero Winding", "Even-Odd"]),
                .color("color", "Color", default: RGBAColor(red: 1, green: 0, blue: 0)),
                .number("opacity", "Opacity", default: 100, min: 0, max: 100, unit: .percent),
            ]
        case .stroke:
            return [
                .choice("blendMode", "Blend Mode", Self.blendChoices),
                .color("color", "Color", default: .white),
                .number("opacity", "Opacity", default: 100, min: 0, max: 100, unit: .percent),
                .number("width", "Stroke Width", default: 2, min: 0, slider: 0...100, unit: .pixels),
                .choice("lineCap", "Line Cap", Self.capChoices),
                .choice("lineJoin", "Line Join", Self.joinChoices),
                .number("miterLimit", "Miter Limit", default: 4, min: 1, max: 100),
                .number("dash", "Dash", default: 0, min: 0, slider: 0...200, unit: .pixels, group: "Dashes"),
                .number("gap", "Gap", default: 0, min: 0, slider: 0...200, unit: .pixels, group: "Dashes"),
                .number("dashOffset", "Offset", default: 0, slider: -200...200, unit: .pixels, group: "Dashes"),
            ]
        case .gradientFill:
            return [
                .choice("blendMode", "Blend Mode", Self.blendChoices),
                .choice("fillRule", "Fill Rule", ["Non-Zero Winding", "Even-Odd"]),
                .choice("type", "Type", ["Linear", "Radial"]),
                .vec2("startPoint", "Start Point", default: .zero, unit: .pixels, spatial: true),
                .vec2("endPoint", "End Point", default: Vec2(100, 0), unit: .pixels, spatial: true),
                .gradient("colors", "Colors"),
                .number("opacity", "Opacity", default: 100, min: 0, max: 100, unit: .percent),
            ]
        case .gradientStroke:
            return [
                .choice("blendMode", "Blend Mode", Self.blendChoices),
                .choice("type", "Type", ["Linear", "Radial"]),
                .vec2("startPoint", "Start Point", default: .zero, unit: .pixels, spatial: true),
                .vec2("endPoint", "End Point", default: Vec2(100, 0), unit: .pixels, spatial: true),
                .gradient("colors", "Colors"),
                .number("opacity", "Opacity", default: 100, min: 0, max: 100, unit: .percent),
                .number("width", "Stroke Width", default: 2, min: 0, slider: 0...100, unit: .pixels),
                .choice("lineCap", "Line Cap", Self.capChoices),
                .choice("lineJoin", "Line Join", Self.joinChoices),
                .number("miterLimit", "Miter Limit", default: 4, min: 1, max: 100),
            ]
        case .trimPaths:
            return [
                .number("start", "Start", default: 0, min: 0, max: 100, unit: .percent),
                .number("end", "End", default: 100, min: 0, max: 100, unit: .percent),
                .number("offset", "Offset", default: 0, unit: .degrees),
                .choice("mode", "Trim Multiple Shapes", ["Simultaneously", "Individually"]),
            ]
        case .repeater:
            return [
                .number("copies", "Copies", default: 3, min: 0, max: 1000),
                .number("offset", "Offset", default: 0, slider: -10...10),
                .choice("composite", "Composite", ["Below", "Above"]),
                .vec2("anchorPoint", "Anchor Point", default: .zero, unit: .pixels, spatial: true, group: "Transform"),
                .vec2("position", "Position", default: Vec2(100, 0), unit: .pixels, spatial: true, group: "Transform"),
                .vec2("scale", "Scale", default: Vec2(100, 100), unit: .percent, group: "Transform"),
                .number("rotation", "Rotation", default: 0, unit: .degrees, group: "Transform"),
                .number("startOpacity", "Start Opacity", default: 100, min: 0, max: 100, unit: .percent, group: "Transform"),
                .number("endOpacity", "End Opacity", default: 100, min: 0, max: 100, unit: .percent, group: "Transform"),
            ]
        case .roundCorners:
            return [.number("radius", "Radius", default: 10, min: 0, slider: 0...500, unit: .pixels)]
        case .offsetPaths:
            return [
                .number("amount", "Amount", default: 10, slider: -100...100, unit: .pixels),
                .choice("lineJoin", "Line Join", Self.joinChoices),
                .number("miterLimit", "Miter Limit", default: 4, min: 1, max: 100),
            ]
        case .puckerBloat:
            return [.number("amount", "Amount", default: 0, slider: -100...100, unit: .percent)]
        case .zigZag:
            return [
                .number("size", "Size", default: 10, slider: 0...100, unit: .pixels),
                .number("ridges", "Ridges per segment", default: 5, min: 0, max: 100),
                .choice("points", "Points", ["Corner", "Smooth"]),
            ]
        case .twist:
            return [
                .number("angle", "Angle", default: 0, unit: .degrees),
                .vec2("center", "Center", default: .zero, unit: .pixels, spatial: true),
            ]
        case .wigglePaths:
            return [
                .number("size", "Size", default: 10, min: 0, slider: 0...100, unit: .pixels),
                .number("detail", "Detail", default: 10, min: 0, max: 100),
                .choice("points", "Points", ["Corner", "Smooth"]),
                .number("wigglesPerSecond", "Wiggles/Second", default: 2, min: 0, max: 100),
                .number("correlation", "Correlation", default: 50, min: 0, max: 100, unit: .percent),
                .number("temporalPhase", "Temporal Phase", default: 0, unit: .degrees),
                .number("spatialPhase", "Spatial Phase", default: 0, unit: .degrees),
                .number("randomSeed", "Random Seed", default: 0, min: 0, max: 10_000),
            ]
        case .mergePaths:
            return [.choice("mode", "Mode", ["Merge", "Add", "Subtract", "Intersect", "Exclude Intersections"], default: 1)]
        }
    }

    public func spec(_ id: String) -> PropertySpec? { specs.first { $0.id == id } }
}

/// One item of a shape layer's Contents.
///
/// Drawing follows After Effects' rules (the same ones Lottie documents). Within a group, items are
/// listed top first and the bottom item is drawn first (furthest back). A paint (fill, stroke) paints
/// every path that is above it in the same group, including paths inside sub-groups above it. A path
/// operation (trim, round corners, merge, …) changes every path above it in the same group; a repeater
/// repeats everything above it. A group's transform and opacity apply to everything inside it.
public struct ShapeItem: Hashable, Codable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var type: ShapeItemType
    public var isEnabled: Bool
    /// By `PropertySpec.id` from `type.specs`. A property missing here is at its default.
    public var properties: [String: AnimatedProperty]
    /// A group's contents, top first. Empty for every other type.
    public var items: [ShapeItem]

    /// The original type id when the item came from a newer version of Phasma.
    public private(set) var unrecognizedTypeID: String?
    private var opaqueFields: [String: OpaqueProjectValue] = [:]
    private var opaqueProperties: [String: OpaqueProjectValue] = [:]
    private var opaqueItems: OpaqueProjectValue?
    private var opaqueEnabled: Bool?
    enum CodingKeys: String, CodingKey { case id, name, type, isEnabled, properties, items }

    public init(id: UUID = UUID(), type: ShapeItemType, name: String? = nil, isEnabled: Bool = true,
                properties: [String: AnimatedProperty]? = nil, items: [ShapeItem] = []) {
        self.id = id
        self.type = type
        self.name = name ?? type.displayName
        self.isEnabled = isEnabled
        if let properties {
            self.properties = properties
        } else {
            var defaults: [String: AnimatedProperty] = [:]
            for spec in type.specs { defaults[spec.id] = spec.makeProperty() }
            self.properties = defaults
        }
        self.items = items
    }

    /// The property `id`, or a new one at the spec's default when the item doesn't store it.
    public func property(_ id: String) -> AnimatedProperty? {
        properties[id] ?? type.spec(id)?.makeProperty()
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, or: UUID())
        let typeID = try c.value(.type, or: ShapeItemType.path.rawValue)
        let known = ShapeItemType(rawValue: typeID)
        type = known ?? .path
        name = try c.value(.name, or: known?.displayName ?? typeID)
        opaqueFields = try decoder.extraFields(excluding: CodingKeys.self)
        if known == nil {
            unrecognizedTypeID = typeID
            opaqueEnabled = c.lenientOptional(.isEnabled)
            opaqueItems = c.lenientOptional(.items)
            isEnabled = false
            properties = [:]
            items = []
        } else {
            isEnabled = try c.value(.isEnabled, or: true)
            properties = c.lenientDictionary(.properties)
            items = try c.lenientArray(.items)
        }
        let raw: [String: OpaqueProjectValue] = c.lenient(.properties, or: [:])
        opaqueProperties = raw.filter { properties[$0.key] == nil }
    }

    public func encode(to encoder: any Encoder) throws {
        try encoder.encodeExtraFields(opaqueFields)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(unrecognizedTypeID ?? type.rawValue, forKey: .type)
        if unrecognizedTypeID != nil {
            try c.encodeIfPresent(opaqueEnabled, forKey: .isEnabled)
            try c.encodeIfPresent(opaqueItems, forKey: .items)
        } else {
            try c.encode(isEnabled, forKey: .isEnabled)
            try c.encode(items, forKey: .items)
        }
        var params = c.nestedContainer(keyedBy: AnyCodingKey.self, forKey: .properties)
        for (key, value) in opaqueProperties where properties[key] == nil {
            try params.encode(value, forKey: AnyCodingKey(stringValue: key))
        }
        for (key, value) in properties { try params.encode(value, forKey: AnyCodingKey(stringValue: key)) }
    }
}

/// What a shape layer holds besides the properties every layer has.
public struct ShapeLayerData: Hashable, Codable, Sendable {
    /// Top first.
    public var contents: [ShapeItem]

    public init(contents: [ShapeItem] = []) { self.contents = contents }

    /// A group holding one path item and a fill, the way the shape tools make a new shape.
    public static func simple(_ path: ShapeItem, fill: RGBAColor?, stroke: RGBAColor? = nil, strokeWidth: Double = 2,
                              name: String = "Shape 1") -> ShapeLayerData {
        var items = [path]
        if let stroke {
            var item = ShapeItem(type: .stroke)
            item.properties["color"] = .color(stroke)
            item.properties["width"] = .number(strokeWidth)
            items.append(item)
        }
        if let fill {
            var item = ShapeItem(type: .fill)
            item.properties["color"] = .color(fill)
            items.append(item)
        }
        return ShapeLayerData(contents: [ShapeItem(type: .group, name: name, items: items)])
    }
}
