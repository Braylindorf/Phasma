// OWNER: lead (contract)
import Foundation

public enum EffectKind: String, Codable, Sendable {
    /// Changes a layer's picture (drawn by PhasmaRender).
    case picture
    /// Changes a layer's sound (processed by PhasmaAudio).
    case audio
    /// Draws and sounds nothing: a value for expressions to read (`ExpressionControls`). It never
    /// enters a frame plan or an audio plan; only the properties that read it change any pixels.
    case control
    /// Animates a text layer's characters (`TextEffects`): the evaluator turns its parameters into
    /// text animators before the text is drawn, so it acts on the source, before masks and every
    /// picture effect, wherever it sits in the layer's effect list (text effects keep their own
    /// order among themselves, after the layer's stored animators). It never reaches the renderer.
    /// On a layer that isn't text it does nothing.
    case text
}

/// Lets a picture effect receive the layer's own path geometry (an effect that draws along the
/// text's outlines, a shape's paths, the layer's masks, or a line): the evaluator puts the chosen
/// paths, as one `.path` value in layer pixels, in the planned effect's parameters under
/// `pathParameterID`. The effect never sees the document.
public struct EffectContourInput: Hashable, Sendable {
    /// A `.choice` parameter of the effect: 0 = the layer's own contours (a text layer's glyph
    /// outlines where the animators have put them; a shape layer's paths after its path operations
    /// and group transforms, before paint and stroke; nothing for other layers), 1 = the layer's
    /// masks' paths (every mask, also those with mode None), 2 = the straight line from the
    /// `lineStartParameterID` point to the `lineEndParameterID` point.
    public var sourceParameterID: String
    /// Where the evaluator puts the paths. Not one of the descriptor's `parameters` (nobody edits
    /// it): a reserved key. Absent when the source has no paths.
    public var pathParameterID: String
    public var lineStartParameterID: String
    public var lineEndParameterID: String

    public init(sourceParameterID: String, pathParameterID: String = "contours", lineStartParameterID: String, lineEndParameterID: String) {
        self.sourceParameterID = sourceParameterID
        self.pathParameterID = pathParameterID
        self.lineStartParameterID = lineStartParameterID
        self.lineEndParameterID = lineEndParameterID
    }
}

/// What an effect is: its stable id, its name, where it lives in the Effects & Presets browser, and
/// its parameters. `PhasmaRender.LayerEffects` and `PhasmaAudio.AudioEffects` publish the ones they
/// implement and register them in `EffectCatalog`.
public struct EffectDescriptor: Hashable, Sendable, Identifiable {
    /// Stable once shipped: projects store it. Dotted, lower camel case: "blur.gaussian", "color.levels",
    /// "generate.fractalNoise", "audio.parametricEQ".
    public var id: String
    public var name: String
    /// The folder in the browser, as After Effects names them: "Blur & Sharpen", "Color Correction",
    /// "Distort", "Generate", "Keying", "Matte", "Noise & Grain", "Perspective", "Stylize", "Time",
    /// "Transition", "Channel", "Simulation", "Text", "Utility", "Audio".
    public var category: String
    public var kind: EffectKind
    public var parameters: [PropertySpec]
    /// True when the result changes with time even though no parameter does (animated noise, grain,
    /// a timecode burn-in): the layer's content key then includes its layer time.
    public var usesTime: Bool
    /// Narrows `usesTime`: the result changes with time only when, in at least one of these groups,
    /// every named number parameter is non-zero at this moment (an amount and a speed: a distortion of
    /// 0, or one that doesn't move, leaves a still picture). Empty = `usesTime` alone decides. With
    /// gates and none open, the layer's content key leaves its time out, so a still look is drawn once.
    public var timeGates: [[String]] = []
    /// A folder inside `category` in the browser ("Text Animations" ▸ "Entrances"). Nil = none.
    public var group: String?
    /// One sentence saying what the effect does, for the browser. Empty = none.
    public var summary: String
    /// Non-nil when the effect wants the layer's path geometry: see `EffectContourInput`.
    public var contourInput: EffectContourInput?

    public init(id: String, name: String, category: String, kind: EffectKind = .picture, parameters: [PropertySpec],
                usesTime: Bool = false, group: String? = nil, summary: String = "", contourInput: EffectContourInput? = nil) {
        self.id = id
        self.name = name
        self.category = category
        self.kind = kind
        self.parameters = parameters
        self.usesTime = usesTime
        self.group = group
        self.summary = summary
        self.contourInput = contourInput
    }

    /// A new instance of this effect with every parameter at its default.
    public func makeInstance() -> EffectInstance {
        var params: [String: AnimatedProperty] = [:]
        for spec in parameters { params[spec.id] = spec.makeProperty() }
        return EffectInstance(typeID: id, name: name, params: params)
    }

    /// Whether the result changes with time for these sampled parameter values (`usesTime`, `timeGates`).
    public func changesWithTime(_ params: [String: PropertyValue]) -> Bool {
        guard usesTime else { return false }
        guard !timeGates.isEmpty else { return true }
        return timeGates.contains { gate in gate.allSatisfy { (params[$0]?.number ?? 0) != 0 } }
    }

    public func parameter(_ id: String) -> PropertySpec? { parameters.first { $0.id == id } }
}

/// An effect applied to a layer: which effect, and its parameter values.
public struct EffectInstance: Hashable, Codable, Sendable, Identifiable {
    public var id: UUID
    public var typeID: String
    /// What the outline shows; people rename effects ("Glow 2"), and expressions find them by this name.
    public var name: String
    public var isEnabled: Bool
    /// By `PropertySpec.id`. A parameter missing here is at its default.
    public var params: [String: AnimatedProperty]

    private var opaqueFields: [String: OpaqueProjectValue] = [:]
    private var opaqueParams: [String: OpaqueProjectValue] = [:]
    enum CodingKeys: String, CodingKey { case id, typeID, name, isEnabled, params }

    public init(id: UUID = UUID(), typeID: String, name: String = "", isEnabled: Bool = true, params: [String: AnimatedProperty] = [:]) {
        self.id = id
        self.typeID = typeID
        self.name = name
        self.isEnabled = isEnabled
        self.params = params
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, or: UUID())
        typeID = try c.decode(String.self, forKey: .typeID)
        name = try c.value(.name, or: "")
        isEnabled = try c.value(.isEnabled, or: true)
        params = c.lenientDictionary(.params)
        opaqueFields = try decoder.extraFields(excluding: CodingKeys.self)
        let raw: [String: OpaqueProjectValue] = c.lenient(.params, or: [:])
        opaqueParams = raw.filter { params[$0.key] == nil }
    }

    public func encode(to encoder: any Encoder) throws {
        try encoder.encodeExtraFields(opaqueFields)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(typeID, forKey: .typeID)
        try c.encode(name, forKey: .name)
        try c.encode(isEnabled, forKey: .isEnabled)
        var values = c.nestedContainer(keyedBy: AnyCodingKey.self, forKey: .params)
        for (key, value) in opaqueParams where params[key] == nil {
            try values.encode(value, forKey: AnyCodingKey(stringValue: key))
        }
        for (key, value) in params { try values.encode(value, forKey: AnyCodingKey(stringValue: key)) }
    }
}

/// Every effect the running app knows, by id. Core, Eval and the interface look descriptors up here
/// without importing the modules that implement the effects.
///
/// The app's composition root (`EngineServices`) registers the picture and audio effects once at
/// start-up; tests that need descriptors register their own. Registering an id again replaces it.
/// An effect a project names that isn't registered (saved by a newer version) keeps its stored
/// parameters, draws nothing, and is reported by validation.
public enum EffectCatalog {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var byID: [String: EffectDescriptor] = [:]
    nonisolated(unsafe) private static var order: [String] = []

    public static func register(_ descriptors: [EffectDescriptor]) {
        lock.withLock {
            for descriptor in descriptors {
                if byID.updateValue(descriptor, forKey: descriptor.id) == nil { order.append(descriptor.id) }
            }
        }
    }

    public static func descriptor(for typeID: String) -> EffectDescriptor? { lock.withLock { byID[typeID] } }

    /// Every registered descriptor, in registration order.
    public static var all: [EffectDescriptor] { lock.withLock { order.compactMap { byID[$0] } } }
}
