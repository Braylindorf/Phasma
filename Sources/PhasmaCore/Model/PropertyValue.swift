// OWNER: lead (contract)
import Foundation

/// One point of a tone curve: input 0…1 to output 0…1.
public struct CurvePoint: Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// One colour stop of a gradient.
public struct GradientStop: Hashable, Codable, Sendable {
    /// 0…1 along the gradient.
    public var offset: Double
    public var color: RGBAColor
    /// Where between this stop and the next the blend is half way, 0…1 (0.5 = even).
    public var midpoint: Double

    public init(offset: Double, color: RGBAColor, midpoint: Double = 0.5) {
        self.offset = offset
        self.color = color
        self.midpoint = midpoint
    }
}

/// A colour ramp, with each stop's opacity in its colour's alpha. Stops are sorted by offset.
public struct Gradient: Hashable, Codable, Sendable {
    public var stops: [GradientStop]

    public init(stops: [GradientStop]) { self.stops = stops.sorted { $0.offset < $1.offset } }

    public static let blackToWhite = Gradient(stops: [GradientStop(offset: 0, color: .black), GradientStop(offset: 1, color: .white)])

    /// Two gradients blend stop by stop when they have the same number of stops.
    public func interpolated(to other: Gradient, _ t: Double) -> Gradient {
        guard stops.count == other.stops.count else { return self }
        return Gradient(stops: zip(stops, other.stops).map { a, b in
            GradientStop(offset: a.offset + (b.offset - a.offset) * t, color: a.color.mixed(with: b.color, t),
                         midpoint: a.midpoint + (b.midpoint - a.midpoint) * t)
        })
    }
}

extension RGBAColor {
    /// The colour `t` (0…1) of the way to `other`, channel by channel on the stored values.
    public func mixed(with other: RGBAColor, _ t: Double) -> RGBAColor {
        RGBAColor(red: red + (other.red - red) * t, green: green + (other.green - green) * t,
                  blue: blue + (other.blue - blue) * t, alpha: alpha + (other.alpha - alpha) * t)
    }
}

/// What kind of value a property holds.
public enum ValueKind: String, Codable, Sendable, CaseIterable {
    case number, vec2, vec3, color, bool, choice, string, path, text, gradient, curve, layer

    /// How many numbers the value has, for per-dimension easing and graph curves. Kinds that are not
    /// lists of numbers report 1 (they ease along a single 0…1 progress).
    public var dimensions: Int {
        switch self {
        case .vec2: 2
        case .vec3: 3
        case .color: 4
        default: 1
        }
    }

    /// False for kinds that jump from one keyframe's value to the next instead of blending.
    public var interpolates: Bool {
        switch self {
        case .number, .vec2, .vec3, .color, .path, .gradient, .curve: true
        case .bool, .choice, .string, .text, .layer: false
        }
    }
}

/// The value of one property at one moment. Every property in Phasma — a transform, a mask path, an
/// effect parameter, a shape's fill colour, a layer's source text — holds one of these.
///
/// Units are After Effects' own, so expressions and habits carry over: positions and sizes in pixels
/// (origin top-left, y down), scale and opacity in percent (100 = unchanged / opaque), rotation in
/// degrees clockwise, times in seconds, audio levels in decibels.
public enum PropertyValue: Hashable, Codable, Sendable {
    case number(Double)
    case vec2(Vec2)
    case vec3(Vec3)
    case color(RGBAColor)
    case bool(Bool)
    /// The index of the chosen option in the property's `PropertySpec.choices`.
    case choice(Int)
    case string(String)
    case path(BezierPath)
    case text(TextDocument)
    case gradient(Gradient)
    case curve([CurvePoint])
    /// Another layer of the same composition (an effect's layer input), or none.
    case layer(UUID?)

    public var kind: ValueKind {
        switch self {
        case .number: .number
        case .vec2: .vec2
        case .vec3: .vec3
        case .color: .color
        case .bool: .bool
        case .choice: .choice
        case .string: .string
        case .path: .path
        case .text: .text
        case .gradient: .gradient
        case .curve: .curve
        case .layer: .layer
        }
    }

    public var number: Double? { if case .number(let v) = self { v } else { nil } }
    public var vec2: Vec2? {
        switch self {
        case .vec2(let v): v
        case .vec3(let v): Vec2(v.x, v.y)
        default: nil
        }
    }
    public var vec3: Vec3? {
        switch self {
        case .vec3(let v): v
        case .vec2(let v): Vec3(v.x, v.y, 0)
        default: nil
        }
    }
    public var color: RGBAColor? { if case .color(let v) = self { v } else { nil } }
    public var bool: Bool? { if case .bool(let v) = self { v } else { nil } }
    public var choice: Int? { if case .choice(let v) = self { v } else { nil } }
    public var string: String? { if case .string(let v) = self { v } else { nil } }
    public var path: BezierPath? { if case .path(let v) = self { v } else { nil } }
    public var text: TextDocument? { if case .text(let v) = self { v } else { nil } }
    public var gradient: Gradient? { if case .gradient(let v) = self { v } else { nil } }
    public var curve: [CurvePoint]? { if case .curve(let v) = self { v } else { nil } }
    public var layerID: UUID? { if case .layer(let v) = self { v } else { nil } }

    /// The value as a list of numbers (see `ValueKind.dimensions`), or nil for kinds that aren't.
    public var components: [Double]? {
        switch self {
        case .number(let v): [v]
        case .vec2(let v): [v.x, v.y]
        case .vec3(let v): [v.x, v.y, v.z]
        case .color(let c): [c.red, c.green, c.blue, c.alpha]
        default: nil
        }
    }

    /// A value of `kind` from a list of numbers. Missing numbers are zero.
    public static func fromComponents(_ c: [Double], kind: ValueKind) -> PropertyValue? {
        func at(_ i: Int) -> Double { i < c.count ? c[i] : 0 }
        switch kind {
        case .number: return .number(at(0))
        case .vec2: return .vec2(Vec2(at(0), at(1)))
        case .vec3: return .vec3(Vec3(at(0), at(1), at(2)))
        case .color: return .color(RGBAColor(red: at(0), green: at(1), blue: at(2), alpha: c.count > 3 ? c[3] : 1))
        default: return nil
        }
    }

    /// The value `t` of the way from `a` to `b` (`t` may leave 0…1: eases can overshoot). Kinds that
    /// can't blend, and pairs of different kinds, stay at `a`.
    public static func interpolate(_ a: PropertyValue, _ b: PropertyValue, _ t: Double) -> PropertyValue {
        switch (a, b) {
        case (.number(let x), .number(let y)): return .number(x + (y - x) * t)
        case (.vec2(let x), .vec2(let y)): return .vec2(x + (y - x) * t)
        case (.vec3(let x), .vec3(let y)): return .vec3(x + (y - x) * t)
        case (.color(let x), .color(let y)): return .color(x.mixed(with: y, t))
        case (.path(let x), .path(let y)): return .path(x.interpolated(to: y, t))
        case (.gradient(let x), .gradient(let y)): return .gradient(x.interpolated(to: y, t))
        case (.curve(let x), .curve(let y)) where x.count == y.count:
            return .curve(zip(x, y).map { CurvePoint(x: $0.x + ($1.x - $0.x) * t, y: $0.y + ($1.y - $0.y) * t) })
        default: return a
        }
    }
}
