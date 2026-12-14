// OWNER: lead (contract)
import Foundation

/// What a property's numbers mean, for fields, the graph editor's axis and expressions.
public enum PropertyUnit: String, Codable, Sendable {
    case none, pixels, percent, degrees, seconds, decibels, frames
}

/// What one property is: its stable id, its name, the kind of value it holds and how it is edited.
/// The timeline outline, the effect controls, the graph editor, presets and expressions are all built
/// from these, so no panel needs to know about a particular effect, shape or layer kind.
public struct PropertySpec: Hashable, Sendable, Identifiable {
    /// Stable once shipped: project files and expressions store it. Lower camel case ("anchorPoint").
    public var id: String
    public var name: String
    public var kind: ValueKind
    public var defaultValue: PropertyValue
    public var unit: PropertyUnit
    /// The legal range of each number, enforced when a value is set. Nil = unbounded.
    public var range: ClosedRange<Double>?
    /// The range a slider or a scrub covers (values outside it may still be typed, within `range`).
    public var sliderRange: ClosedRange<Double>?
    /// True for positions that travel along a motion path (see `AnimatedProperty.isSpatial`).
    public var isSpatial: Bool
    /// False for properties that can't be keyframed (most choices and toggles).
    public var isAnimatable: Bool
    /// The option names for `.choice` properties, in index order.
    public var choices: [String]
    /// A heading consecutive properties are grouped under in the effect controls ("Shadow").
    public var group: String?

    public init(id: String, name: String, kind: ValueKind, defaultValue: PropertyValue, unit: PropertyUnit = .none,
                range: ClosedRange<Double>? = nil, sliderRange: ClosedRange<Double>? = nil, isSpatial: Bool = false,
                isAnimatable: Bool = true, choices: [String] = [], group: String? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.defaultValue = defaultValue
        self.unit = unit
        self.range = range
        self.sliderRange = sliderRange
        self.isSpatial = isSpatial
        self.isAnimatable = isAnimatable
        self.choices = choices
        self.group = group
    }

    /// A new property holding this spec's default.
    public func makeProperty() -> AnimatedProperty { AnimatedProperty(defaultValue, isSpatial: isSpatial) }

    // MARK: Shorthand

    public static func number(_ id: String, _ name: String, default value: Double, min: Double? = nil, max: Double? = nil,
                              slider: ClosedRange<Double>? = nil, unit: PropertyUnit = .none, group: String? = nil) -> PropertySpec {
        let range: ClosedRange<Double>? = (min != nil || max != nil) ? (min ?? -.greatestFiniteMagnitude)...(max ?? .greatestFiniteMagnitude) : nil
        return PropertySpec(id: id, name: name, kind: .number, defaultValue: .number(value), unit: unit, range: range,
                            sliderRange: slider ?? ((min != nil && max != nil) ? min!...max! : nil), group: group)
    }

    public static func vec2(_ id: String, _ name: String, default value: Vec2, unit: PropertyUnit = .none,
                            spatial: Bool = false, group: String? = nil) -> PropertySpec {
        PropertySpec(id: id, name: name, kind: .vec2, defaultValue: .vec2(value), unit: unit, isSpatial: spatial, group: group)
    }

    public static func vec3(_ id: String, _ name: String, default value: Vec3, unit: PropertyUnit = .none,
                            spatial: Bool = false, group: String? = nil) -> PropertySpec {
        PropertySpec(id: id, name: name, kind: .vec3, defaultValue: .vec3(value), unit: unit, isSpatial: spatial, group: group)
    }

    public static func color(_ id: String, _ name: String, default value: RGBAColor, group: String? = nil) -> PropertySpec {
        PropertySpec(id: id, name: name, kind: .color, defaultValue: .color(value), group: group)
    }

    public static func toggle(_ id: String, _ name: String, default value: Bool, group: String? = nil) -> PropertySpec {
        PropertySpec(id: id, name: name, kind: .bool, defaultValue: .bool(value), isAnimatable: false, group: group)
    }

    public static func choice(_ id: String, _ name: String, _ choices: [String], default index: Int = 0, group: String? = nil) -> PropertySpec {
        PropertySpec(id: id, name: name, kind: .choice, defaultValue: .choice(index), isAnimatable: false, choices: choices, group: group)
    }

    public static func path(_ id: String, _ name: String, default value: BezierPath = .empty) -> PropertySpec {
        PropertySpec(id: id, name: name, kind: .path, defaultValue: .path(value))
    }

    public static func gradient(_ id: String, _ name: String, default value: Gradient = .blackToWhite, group: String? = nil) -> PropertySpec {
        PropertySpec(id: id, name: name, kind: .gradient, defaultValue: .gradient(value), group: group)
    }

    /// Another layer of the composition as an input (a displacement map, a matte).
    public static func layer(_ id: String, _ name: String, group: String? = nil) -> PropertySpec {
        PropertySpec(id: id, name: name, kind: .layer, defaultValue: .layer(nil), isAnimatable: false, group: group)
    }
}

/// Where a property lives inside its layer: a list of stable components, never an array index or a
/// display name. Written with slashes: `transform/position`, `effects/<effect uuid>/radius`,
/// `masks/<mask uuid>/path`, `contents/<item uuid>/<item uuid>/color`,
/// `text/animators/<animator uuid>/position`, `text/animators/<animator uuid>/selectors/<uuid>/start`.
///
/// The first component names the group: `transform`, `masks`, `effects`, `contents` (shape layers),
/// `text`, `camera`, `audio`, or `timeRemap` on its own.
public struct PropertyPath: Hashable, Codable, Sendable, CustomStringConvertible {
    public var components: [String]

    public init(_ components: [String]) { self.components = components }

    /// From the slash-separated form.
    public init(_ string: String) { components = string.split(separator: "/").map(String.init) }

    public var description: String { components.joined(separator: "/") }

    public func appending(_ component: String) -> PropertyPath { PropertyPath(components + [component]) }
    public func appending(_ id: UUID) -> PropertyPath { PropertyPath(components + [id.uuidString]) }

    public var first: String? { components.first }
    public var last: String? { components.last }
    public var parent: PropertyPath { PropertyPath(Array(components.dropLast())) }
    public func hasPrefix(_ other: PropertyPath) -> Bool { components.starts(with: other.components) }

    public init(from decoder: any Decoder) throws {
        self.init(try decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }

    // The properties every layer has.
    public static let anchorPoint = PropertyPath("transform/anchorPoint")
    public static let position = PropertyPath("transform/position")
    /// Position's dimensions while it is separated (`LayerTransform.separatedPosition`).
    public static let xPosition = PropertyPath("transform/xPosition")
    public static let yPosition = PropertyPath("transform/yPosition")
    public static let zPosition = PropertyPath("transform/zPosition")
    /// `transform/xPosition`, `transform/yPosition`, `transform/zPosition` by dimension.
    public static func positionDimension(_ dimension: Int) -> PropertyPath {
        dimension == 0 ? .xPosition : (dimension == 1 ? .yPosition : .zPosition)
    }
    public static let scale = PropertyPath("transform/scale")
    public static let rotation = PropertyPath("transform/rotation")
    public static let opacity = PropertyPath("transform/opacity")
    public static let orientation = PropertyPath("transform/orientation")
    public static let xRotation = PropertyPath("transform/xRotation")
    public static let yRotation = PropertyPath("transform/yRotation")
    public static let timeRemap = PropertyPath("timeRemap")
    public static let audioLevels = PropertyPath("audio/levels")
    public static let sourceText = PropertyPath("text/sourceText")
}

/// One property of one layer of one composition, anywhere in the project.
public struct PropertyAddress: Hashable, Codable, Sendable {
    public var compositionID: UUID
    public var layerID: UUID
    public var path: PropertyPath

    public init(compositionID: UUID, layerID: UUID, path: PropertyPath) {
        self.compositionID = compositionID
        self.layerID = layerID
        self.path = path
    }
}

/// One row of a layer's property outline: a group (Transform, an effect, a shape group) or a property.
/// `Layer.propertyTree` builds these; the timeline, the effect controls and expressions walk them.
public struct PropertyNode: Hashable, Sendable, Identifiable {
    public enum Content: Hashable, Sendable {
        case group
        case property(PropertySpec)
    }

    public var path: PropertyPath
    /// What the outline shows: a spec's name, an effect's or a mask's own name, "Transform".
    public var name: String
    public var content: Content
    public var children: [PropertyNode]
    /// False for a disabled effect, mask or shape item (its rows are shown dimmed).
    public var isEnabled: Bool

    public var id: PropertyPath { path }

    public init(path: PropertyPath, name: String, content: Content = .group, children: [PropertyNode] = [], isEnabled: Bool = true) {
        self.path = path
        self.name = name
        self.content = content
        self.children = children
        self.isEnabled = isEnabled
    }

    public var spec: PropertySpec? { if case .property(let spec) = content { spec } else { nil } }
    public var isGroup: Bool { spec == nil }

    /// Every property row beneath (and including) this node, in outline order.
    public var properties: [PropertyNode] {
        isGroup ? children.flatMap(\.properties) : [self]
    }
}
