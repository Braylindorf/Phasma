// OWNER: lead (contract)
import Foundation
import Metal
import PhasmaCore

/// One picture effect: what it is (`descriptor`) and how the GPU draws it.
///
/// Effects run on a layer's own picture, after its masks and before its transform. `input` is that
/// picture as a working-format texture (premultiplied, see AGENTS.md "Picture conventions") covering
/// `context.layerRect` of the layer's pixel space at `context.renderScale` texels per layer pixel.
/// For an adjustment layer the input is the composite beneath it and the layer space is the
/// composition's.
///
/// **Units.** Parameters arrive in the model's units: lengths and positions in layer pixels at
/// scale 1 (multiply lengths by `context.renderScale`; map positions with `context.uv(for:)`), percent
/// as 0…100, angles in clockwise degrees, colours straight (not premultiplied) in the working space.
///
/// **Size.** An effect returns a texture the same size as `input`, covering the same `layerRect`.
/// The compositor has already padded the input with transparent pixels by the sum of every effect's
/// `expansion`, so a blur or a shadow has room to draw outside the original picture.
///
/// Effects are stateless values: everything arrives in `params` and `context`. Never draw into `input`.
public protocol LayerEffect: Sendable {
    var descriptor: EffectDescriptor { get }

    /// Receives linear-light Rec. 709 pixels. Colour parameters retain their display encoding.
    var prefersLinearInput: Bool { get }

    /// True when these parameter values leave the picture unchanged, so the compositor skips the
    /// effect (and its padding). The default says no.
    func isIdentity(_ params: [String: PropertyValue]) -> Bool

    /// How far beyond its input the effect can draw, in layer pixels at scale 1: a blur's reach, a
    /// shadow's distance plus softness, a glow's radius. The default is 0.
    func expansion(_ params: [String: PropertyValue]) -> Double

    /// Draws the effect and returns the result: a texture from `context`, premultiplied, in the
    /// working format, the same size as `input`.
    func render(_ input: any MTLTexture, params: [String: PropertyValue], in context: EffectContext) throws -> any MTLTexture
}

extension LayerEffect {
    public var prefersLinearInput: Bool { false }
    public func isIdentity(_ params: [String: PropertyValue]) -> Bool { false }
    public func expansion(_ params: [String: PropertyValue]) -> Double { 0 }

    /// A number parameter's value, or the descriptor's default when it is missing.
    public func number(_ id: String, in params: [String: PropertyValue]) -> Double {
        params[id]?.number ?? descriptor.parameter(id)?.defaultValue.number ?? 0
    }

    public func vec2(_ id: String, in params: [String: PropertyValue]) -> Vec2 {
        params[id]?.vec2 ?? descriptor.parameter(id)?.defaultValue.vec2 ?? .zero
    }

    public func color(_ id: String, in params: [String: PropertyValue]) -> RGBAColor {
        params[id]?.color ?? descriptor.parameter(id)?.defaultValue.color ?? .white
    }

    public func bool(_ id: String, in params: [String: PropertyValue]) -> Bool {
        params[id]?.bool ?? descriptor.parameter(id)?.defaultValue.bool ?? false
    }

    public func choice(_ id: String, in params: [String: PropertyValue]) -> Int {
        params[id]?.choice ?? descriptor.parameter(id)?.defaultValue.choice ?? 0
    }
}

extension EffectContext {
    /// Where a point given in layer pixels sits in the effect's input texture, as uv (0…1).
    public func uv(for point: Vec2) -> SIMD2<Float> {
        guard layerRect.width > 0, layerRect.height > 0 else { return SIMD2(0, 0) }
        return SIMD2(Float((point.x - layerRect.x) / layerRect.width), Float((point.y - layerRect.y) / layerRect.height))
    }

    /// A length in layer pixels as texels of the effect's textures.
    public func texels(_ length: Double) -> Float { Float(length * renderScale) }
}

/// Every picture effect Phasma has. The Effects & Presets browser lists `descriptors`; the compositor
/// looks implementations up by id. `EffectLibrary` (the Effects workstream's) supplies the list.
public enum LayerEffects {
    public static let all: [any LayerEffect] = EffectLibrary.all

    public static let descriptors: [EffectDescriptor] = all.map(\.descriptor)

    private static let byID: [String: any LayerEffect] = Dictionary(all.map { ($0.descriptor.id, $0) }, uniquingKeysWith: { first, _ in first })

    public static func effect(for typeID: String) -> (any LayerEffect)? { byID[typeID] }

    /// Puts every picture effect's descriptor in `EffectCatalog`, so Core, Eval and the interface can
    /// find them. Called once at start-up by `EngineServices`; safe to call again.
    public static func registerDescriptors() { EffectCatalog.register(descriptors) }
}
