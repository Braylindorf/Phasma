// OWNER: lead (contract). The types and what `value(at:)` means are fixed. The Core workstream owns the
// numerical internals (KeyframeMath.swift) and may make them faster and more exact.
import Foundation

/// How a value leaves or arrives at a keyframe.
public enum KeyInterpolation: String, Codable, Sendable, CaseIterable {
    /// A straight line toward the neighbouring keyframe.
    case linear
    /// A curve shaped by the keyframe's `TemporalEase` on that side.
    case bezier
    /// As an outgoing interpolation: the value stays put until the next keyframe, then jumps.
    case hold
}

/// One side of a keyframe's easing, as After Effects stores it.
///
/// Between two keyframes the value follows a cubic Bézier drawn in (time, value). With Δt the time
/// between the keys in seconds, the curve's four control points are
/// `(t0, v0)`, `(t0 + out.influence·Δt, v0 + out.speed·out.influence·Δt)`,
/// `(t1 − in.influence·Δt, v1 − in.speed·in.influence·Δt)`, `(t1, v1)`,
/// where `out` is the earlier key's outgoing ease and `in` the later key's incoming ease. Because the
/// handles are a fraction of the interval, they keep their shape when a key is moved in time.
public struct TemporalEase: Hashable, Codable, Sendable {
    /// How far the handle reaches toward the neighbouring key, as a fraction of the interval: 0…1.
    /// After Effects shows this as a percentage; Easy Ease is 1/3.
    public var influence: Double
    /// The value's rate of change at the key, in the property's units per second. For a spatial
    /// property (a position on a motion path) it is pixels per second along the path. For kinds that
    /// ease along a single 0…1 progress (colours, paths, gradients) it is progress per second.
    public var speed: Double

    public init(influence: Double = 1.0 / 6.0, speed: Double = 0) {
        self.influence = influence
        self.speed = speed
    }

    /// What Easy Ease sets: the value is momentarily at rest, with a third of the interval as handle.
    public static let easy = TemporalEase(influence: 1.0 / 3.0, speed: 0)
}

/// One keyframe of a property.
public struct Keyframe: Identifiable, Hashable, Codable, Sendable {
    /// Stable across moves and edits, so a selection survives a drag.
    public var id: UUID
    /// In **layer time**: composition time minus the layer's `startTime`. Keyframes move with their layer.
    public var time: MediaTime
    public var value: PropertyValue
    public var interpolationIn: KeyInterpolation
    public var interpolationOut: KeyInterpolation
    /// One entry per dimension that eases separately (`ValueKind.dimensions`), or a single entry that
    /// applies to all of them. Spatial properties and single-progress kinds always have one. Used when
    /// the matching interpolation is `.bezier`.
    public var easeIn: [TemporalEase]
    public var easeOut: [TemporalEase]
    /// Motion-path tangents for spatial properties, relative to `value`, in pixels: the path arrives
    /// along `spatialIn` and leaves along `spatialOut`. Nil = a straight path on that side.
    public var spatialIn: Vec3?
    public var spatialOut: Vec3?
    /// A roving keyframe's time is not its own: it sits wherever keeps the speed even between its
    /// non-roving neighbours. (Stored for later; Round 1 treats it as an ordinary key.)
    public var isRoving: Bool
    /// True while the key's handles are the ones Auto Bézier chose (the timeline draws it as a
    /// circle). Setting an ease or an interpolation by hand clears it; the handles stay as they are.
    public var isAutoBezier: Bool = false

    enum CodingKeys: String, CodingKey {
        case id, time, value, interpolationIn, interpolationOut, easeIn, easeOut, spatialIn, spatialOut, isRoving, isAutoBezier
    }

    public init(id: UUID = UUID(), time: MediaTime, value: PropertyValue, interpolationIn: KeyInterpolation = .linear,
                interpolationOut: KeyInterpolation = .linear, easeIn: [TemporalEase] = [TemporalEase()],
                easeOut: [TemporalEase] = [TemporalEase()], spatialIn: Vec3? = nil, spatialOut: Vec3? = nil, isRoving: Bool = false) {
        self.id = id
        self.time = time
        self.value = value
        self.interpolationIn = interpolationIn
        self.interpolationOut = interpolationOut
        self.easeIn = easeIn
        self.easeOut = easeOut
        self.spatialIn = spatialIn
        self.spatialOut = spatialOut
        self.isRoving = isRoving
    }
}

/// An expression attached to a property. The keyframed value is the expression's `value`.
public struct ExpressionSource: Hashable, Codable, Sendable {
    public var text: String
    /// Off = the property uses its keyframed value (the expression is kept, as when it has an error).
    public var isEnabled: Bool

    public init(_ text: String, isEnabled: Bool = true) {
        self.text = text
        self.isEnabled = isEnabled
    }
}

/// A property: constant (`base`, no keyframes), animated by keyframes, and optionally driven by an expression.
///
/// This one type is every property in Phasma. Read values with `value(at:)` for the keyframed value;
/// what a frame actually shows (expressions applied) comes from PhasmaEval.
public struct AnimatedProperty: Hashable, Codable, Sendable {
    /// The value when there are no keyframes.
    public var base: PropertyValue
    /// Sorted by time; no two at the same time.
    public var keyframes: [Keyframe] {
        didSet {
            rebuildSamples()
        }
    }
    public var expression: ExpressionSource?
    /// True for positions that travel along a motion path: keyframes interpolate along a Bézier path
    /// in space at a speed set by the temporal easing, instead of each dimension on its own.
    public var isSpatial: Bool {
        didSet { if isSpatial != oldValue { rebuildSamples() } }
    }

    // Derived from value storage and shared across copies. Straight segments need no table.
    var samples: NumericAnimation?
    var motionPaths: [SpatialSegment?]? { samples?.paths }
    var keysAreValid = true
    enum CodingKeys: String, CodingKey { case base, keyframes, expression, isSpatial }

    private mutating func rebuildSamples() {
        keysAreValid = Self.checkKeys(keyframes)
        samples = keysAreValid ? NumericAnimation(keys: keyframes, spatial: isSpatial, reusing: samples) : nil
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.base == rhs.base && lhs.isSpatial == rhs.isSpatial && lhs.expression == rhs.expression
            && lhs.keyframes == rhs.keyframes
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(base)
        hasher.combine(isSpatial)
        hasher.combine(expression)
        hasher.combine(keyframes)
    }

    public init(_ base: PropertyValue, keyframes: [Keyframe] = [], expression: ExpressionSource? = nil, isSpatial: Bool = false) {
        self.base = base
        self.keyframes = Self.sortedUnique(keyframes)
        self.expression = expression
        self.isSpatial = isSpatial
        rebuildSamples()
    }

    static func sortedUnique(_ keys: [Keyframe]) -> [Keyframe] {
        var result: [Keyframe] = []
        result.reserveCapacity(keys.count)
        for key in keys.sorted(by: { $0.time < $1.time }) {
            if result.last?.time == key.time { result[result.count - 1] = key }
            else { result.append(key) }
        }
        return result
    }

    public static func number(_ value: Double) -> AnimatedProperty { AnimatedProperty(.number(value)) }
    public static func vec2(_ x: Double, _ y: Double, spatial: Bool = false) -> AnimatedProperty {
        AnimatedProperty(.vec2(Vec2(x, y)), isSpatial: spatial)
    }
    public static func vec3(_ x: Double, _ y: Double, _ z: Double, spatial: Bool = false) -> AnimatedProperty {
        AnimatedProperty(.vec3(Vec3(x, y, z)), isSpatial: spatial)
    }
    public static func color(_ value: RGBAColor) -> AnimatedProperty { AnimatedProperty(.color(value)) }

    public var kind: ValueKind { base.kind }
    public var isAnimated: Bool { !keyframes.isEmpty }
    public var hasExpression: Bool { expression?.isEnabled == true }

    /// The keyframed value at `time` (layer time), ignoring any expression.
    ///
    /// No keyframes: `base`. Before the first keyframe: its value; at or after the last: its value.
    /// Between two keyframes the earlier one's outgoing and the later one's incoming interpolation
    /// decide the curve (see `TemporalEase`); an outgoing `.hold` keeps the earlier value until the
    /// later key's time. Kinds that can't blend hold. Spatial properties travel along their motion
    /// path by arc length. Eases may overshoot: the result is not clamped.
    public func value(at time: MediaTime) -> PropertyValue {
        KeyframeMath.value(of: self, at: time)
    }

    /// The rate of change of the keyframed value at `time`, per second, one number per dimension
    /// (for a spatial property the velocity vector's components). Zero for constant properties and
    /// for kinds that aren't numbers. At a keyframe this is the outgoing side.
    public func velocity(at time: MediaTime) -> [Double] {
        KeyframeMath.velocity(of: self, at: time)
    }

    // MARK: Editing (keeps the keyframes sorted and unique in time)

    public func keyframe(at time: MediaTime) -> Keyframe? {
        guard let index = index(atOrAfter: time), keyframes[index].time == time else { return nil }
        return keyframes[index]
    }

    public func keyframe(id: UUID) -> Keyframe? { keyframes.first { $0.id == id } }

    /// Sets the value at `time`: changes `base` when the property isn't animated, otherwise changes
    /// the keyframe at `time` or adds one there (taking its interpolation from its neighbours).
    public mutating func setValue(_ value: PropertyValue, at time: MediaTime) {
        guard isAnimated else { base = value; return }
        if let index = index(atOrAfter: time), keyframes[index].time == time {
            keyframes[index].value = value
        } else {
            insertKeyframe(Keyframe(time: time, value: value, interpolationIn: neighbourInterpolation(at: time),
                                    interpolationOut: neighbourInterpolation(at: time)))
        }
    }

    /// Adds `keyframe`, replacing one already at the same time.
    public mutating func insertKeyframe(_ keyframe: Keyframe) {
        if let index = index(atOrAfter: keyframe.time) {
            if keyframes[index].time == keyframe.time { keyframes[index] = keyframe }
            else { keyframes.insert(keyframe, at: index) }
        } else {
            keyframes.append(keyframe)
        }
    }

    /// Removes a keyframe. Removing the last one leaves the property constant at that keyframe's value.
    public mutating func removeKeyframe(id: UUID) {
        guard let index = keyframes.firstIndex(where: { $0.id == id }) else { return }
        if keyframes.count == 1 { base = keyframes[0].value }
        keyframes.remove(at: index)
    }

    /// Turns animation on (a first keyframe at `time` holding the current value) or off (the value
    /// at `time` becomes the constant value and every keyframe goes). The stopwatch.
    public mutating func setAnimated(_ animated: Bool, at time: MediaTime) {
        if animated {
            guard !isAnimated else { return }
            keyframes = [Keyframe(time: time, value: base)]
        } else {
            base = value(at: time)
            keyframes = []
        }
    }

    /// The index of the first keyframe at or after `time`, or nil when every keyframe is earlier.
    public func index(atOrAfter time: MediaTime) -> Int? {
        var low = 0, high = keyframes.count
        while low < high {
            let mid = (low + high) / 2
            if keyframes[mid].time < time { low = mid + 1 } else { high = mid }
        }
        return low < keyframes.count ? low : nil
    }

    private func neighbourInterpolation(at time: MediaTime) -> KeyInterpolation {
        guard let next = index(atOrAfter: time) else { return keyframes.last?.interpolationOut == .hold ? .hold : .linear }
        if next > 0, keyframes[next - 1].interpolationOut == .hold { return .hold }
        return keyframes[next].interpolationIn == .bezier ? .bezier : .linear
    }
}

extension Keyframe {
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, or: UUID())
        time = try c.value(.time, or: .zero)
        value = try c.decode(PropertyValue.self, forKey: .value)
        interpolationIn = c.lenient(.interpolationIn, or: .linear)
        interpolationOut = c.lenient(.interpolationOut, or: .linear)
        easeIn = c.lenient(.easeIn, or: [TemporalEase()])
        easeOut = c.lenient(.easeOut, or: [TemporalEase()])
        spatialIn = c.lenientOptional(.spatialIn)
        spatialOut = c.lenientOptional(.spatialOut)
        isRoving = c.lenient(.isRoving, or: false)
        isAutoBezier = c.lenient(.isAutoBezier, or: false)
        if easeIn.isEmpty { easeIn = [TemporalEase()] }
        if easeOut.isEmpty { easeOut = [TemporalEase()] }
    }
}

extension AnimatedProperty {
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        base = try c.decode(PropertyValue.self, forKey: .base)
        keyframes = Self.sortedUnique(try c.lenientArray(.keyframes))
        expression = c.lenientOptional(.expression)
        isSpatial = c.lenient(.isSpatial, or: false)
        rebuildSamples()
    }
}

extension Keyframe {
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(time, forKey: .time)
        try c.encode(value, forKey: .value)
        if interpolationIn != .linear { try c.encode(interpolationIn, forKey: .interpolationIn) }
        if interpolationOut != .linear { try c.encode(interpolationOut, forKey: .interpolationOut) }
        if easeIn != [TemporalEase()] { try c.encode(easeIn, forKey: .easeIn) }
        if easeOut != [TemporalEase()] { try c.encode(easeOut, forKey: .easeOut) }
        try c.encodeIfPresent(spatialIn, forKey: .spatialIn)
        try c.encodeIfPresent(spatialOut, forKey: .spatialOut)
        if isRoving { try c.encode(true, forKey: .isRoving) }
        if isAutoBezier { try c.encode(true, forKey: .isAutoBezier) }
    }
}

extension AnimatedProperty {
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(base, forKey: .base)
        if !keyframes.isEmpty { try c.encode(keyframes, forKey: .keyframes) }
        try c.encodeIfPresent(expression, forKey: .expression)
        if isSpatial { try c.encode(true, forKey: .isSpatial) }
    }
}
