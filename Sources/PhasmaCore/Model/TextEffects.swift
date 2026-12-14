// OWNER: lead (contract). Text animations as effects: what one is, where they are registered and how
// one becomes plain animators. The animations themselves are values in `Sources/PhasmaCore/Recipes/`
// (the Library workstream's).
import Foundation

/// A text animation that is applied, adjusted and removed like any effect.
///
/// It has an `EffectDescriptor` of kind `.text` (so it is listed in Effects & Presets under
/// "Text Animations", lives in the layer's effect list, shows its parameters in Effect Controls and
/// the timeline, can be keyframed, switched off, copied and saved in a preset), and a pure function
/// from its parameters, sampled at one moment, to the text animators the engine draws.
///
/// **Rules for `animators`** (the Library workstream writes them):
/// - Pure and fast: the same values give equal animators (ids aside); no clock, no randomness beyond
///   what a seed parameter gives. It is called for every sampled time.
/// - It returns ordinary `TextAnimator`s whose properties are constants (`AnimatedProperty` with no
///   keyframes and no expression): everything that moves comes from sequence and wiggly selectors
///   (their clocks follow the layer's in and out points) or from the effect's own parameters being
///   keyframed by the person. A parameter that should be a time (Duration, Delay) is a `.number` in
///   seconds and becomes a `TextSequenceTiming` with `MediaTime(seconds:)`.
/// - Distances in ems (`positionEm`, `anchorPointEm`); angles in degrees; percent as 0…100.
/// - Ids are stable once shipped ("text.entrance.baselineRise"): projects store them with the
///   parameter values. Changing what a shipped id draws changes people's projects: give a changed
///   animation a new id and keep the old one drawing as it did.
public struct TextEffectDefinition: Sendable {
    public var descriptor: EffectDescriptor
    /// The animators for these parameter values (by `PropertySpec.id`, complete).
    public var animators: @Sendable ([String: PropertyValue]) -> [TextAnimator]

    public init(descriptor: EffectDescriptor, animators: @escaping @Sendable ([String: PropertyValue]) -> [TextAnimator]) {
        precondition(descriptor.kind == .text, "A text effect's descriptor has kind .text")
        self.descriptor = descriptor
        self.animators = animators
    }
}

/// Every text effect the running app knows. The built-in ones are `TextEffectLibrary.all`
/// (`Sources/PhasmaCore/Recipes/`); `registerDescriptors()` also puts their descriptors in
/// `EffectCatalog`, so the browser, Effect Controls and the timeline find them like any effect.
public enum TextEffects {
    /// The browser category every text effect is listed under.
    public static let category = "Text Animations"

    private static let byID: [String: TextEffectDefinition] =
        Dictionary(TextEffectLibrary.all.map { ($0.descriptor.id, $0) }, uniquingKeysWith: { first, _ in first })

    public static var all: [TextEffectDefinition] { TextEffectLibrary.all }

    public static func definition(for typeID: String) -> TextEffectDefinition? { byID[typeID] }

    /// Called once at start-up by `EngineServices`; safe to call again, and from tests.
    public static func registerDescriptors() { EffectCatalog.register(TextEffectLibrary.all.map(\.descriptor)) }

    /// The animators an effect instance contributes with every parameter at its stored base value
    /// (keyframes and expressions ignored): what "Convert to Animators" writes.
    public static func baseAnimators(for effect: EffectInstance) -> [TextAnimator]? {
        guard let definition = definition(for: effect.typeID) else { return nil }
        var values: [String: PropertyValue] = [:]
        for spec in definition.descriptor.parameters { values[spec.id] = effect.params[spec.id]?.base ?? spec.defaultValue }
        return definition.animators(values)
    }
}

extension Composition {
    /// "Convert to Animators": replaces a text effect on a text layer with the plain animators it
    /// draws, appended after the layer's own, so every animator property can be edited by hand.
    ///
    /// Refused, with the reason, when the layer or the effect is missing, the layer isn't text, the
    /// effect isn't a text effect this version knows, or any of its parameters is keyframed or has
    /// an expression (the animators would no longer follow them: remove those first).
    public mutating func convertTextEffectToAnimators(effect effectID: UUID, layer layerID: UUID) throws {
        guard let index = layerIndex(layerID), let effect = layers[index].effects.first(where: { $0.id == effectID }) else {
            throw PhasmaError("The animation to convert is no longer on the layer.")
        }
        guard case .text(var data) = layers[index].source else { throw PhasmaError("Only a text layer's animation can be converted to animators.") }
        guard let animators = TextEffects.baseAnimators(for: effect) else {
            throw PhasmaError("“\(effect.name)” isn't a text animation this version of Phasma knows.")
        }
        if let animated = effect.params.first(where: { !$0.value.keyframes.isEmpty || $0.value.expression?.isEnabled == true }) {
            let name = EffectCatalog.descriptor(for: effect.typeID)?.parameter(animated.key)?.name ?? animated.key
            throw PhasmaError("“\(name)” is animated. Remove its keyframes or expression before converting “\(effect.name)” to animators.")
        }
        for var animator in animators {
            animator.id = UUID()
            animator.isEnabled = effect.isEnabled
            for i in animator.selectors.indices { animator.selectors[i].id = UUID() }
            data.animators.append(animator)
        }
        layers[index].source = .text(data)
        layers[index].effects.removeAll { $0.id == effectID }
    }
}
