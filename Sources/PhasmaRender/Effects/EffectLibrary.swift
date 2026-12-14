// OWNER: Effects workstream. The list of every picture effect; `LayerEffects` (the lead's contract)
// reads it.
import Foundation
import Metal
import PhasmaCore

enum EffectLibrary {
    static let all: [any LayerEffect] = {
        var result: [any LayerEffect] = [InvertEffect(), FillEffect()]
        for effect in FragmentSources.groups.flatMap({ $0 }) {
            if effect.descriptor.id == LumetriEffect.id {
                result.append(LumetriEffect(general: effect))
            } else {
                result.append(effect)
            }
        }
        result.append(contentsOf: SeparableBlurEffect.all)
        result.append(contentsOf: MorphologyEffect.all)
        result.append(contentsOf: HaloEffect.all)
        result.append(EnergyHaloEffect())
        result.append(EnergyEffect())
        result.append(contentsOf: BurnInEffect.all)
        result.append(contentsOf: [CurvesEffect(), ApplyLUTEffect(), UnsharpMaskEffect(), DistortEffects.displacement, TransitionEffects.gradient, MatteEffects.setMatte, ChannelEffects.setChannels, CameraLensBlurEffect()] as [any LayerEffect])
        result.append(contentsOf: AdditionalEffects.maps)
        result.append(contentsOf: AutoToneEffect.all)
        result.append(ParticleEffect())
        result.append(ColoramaEffect())
        result.append(contentsOf: GridWarpEffect.all)
        return result.sorted { ($0.descriptor.category, $0.descriptor.name) < ($1.descriptor.category, $1.descriptor.name) }
    }()
}

/// Share one Metal library per category, with a separate optimized pipeline for each effect.
enum FragmentSources {
    static let groups = [
        ColorEffects.all, BlurEffects.fragments, GenerateEffects.all, StyleEffects.all, DistortEffects.all,
        MatteEffects.fragments, ChannelEffects.fragments, NoiseEffects.all, TransitionEffects.all, AdditionalEffects.all,
    ]

    static let mapped = [DistortEffects.displacement.effect, TransitionEffects.gradient.effect, MatteEffects.setMatte.effect, ChannelEffects.setChannels.effect]
        + AdditionalEffects.maps.map(\.effect)

    static let byID: [String: String] = {
        var result: [String: String] = [:]
        for effects in groups + [mapped] {
            let group = effects.filter { PrismGrade.Operation(rawValue: $0.descriptor.id) == nil }
            let source = FragmentEffect.common + "\n" + group.map(\.function).joined(separator: "\n")
            for effect in group { result[effect.descriptor.id] = source }
        }
        return result
    }()
}

/// Channel ▸ Invert: flips the colour, leaving alpha alone.
struct InvertEffect: LayerEffect {
    let descriptor = EffectDescriptor(id: "channel.invert", name: "Invert", category: "Channel", parameters: [
        .number("blend", "Blend With Original", default: 0, min: 0, max: 100, unit: .percent),
    ])

    func isIdentity(_ params: [String: PropertyValue]) -> Bool { number("blend", in: params) >= 100 }

    func render(_ input: any MTLTexture, params: [String: PropertyValue], in context: EffectContext) throws -> any MTLTexture {
        if isIdentity(params) { return input }
        let pipeline = try Self.pipeline(context.device)
        return try context.run(pipeline, inputs: [input], uniforms: Float(1 - number("blend", in: params) / 100))
    }

    static func pipeline(_ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.pipeline(fragment: "phasma_invert", source: shader)
    }

    private static let shader = """
    fragment float4 phasma_invert(PhasmaVertex in [[stage_in]], texture2d<float> source [[texture(0)]],
                                  sampler s [[sampler(0)]], constant float &amount [[buffer(0)]]) {
        float4 c = phasma_unpremultiply(source.sample(s, in.uv));
        c.rgb = mix(c.rgb, 1.0 - c.rgb, amount);
        return phasma_premultiply(c);
    }
    """
}

/// Generate ▸ Fill: replaces the layer's colour with one colour, keeping its alpha.
struct FillEffect: LayerEffect {
    let descriptor = EffectDescriptor(id: "generate.fill", name: "Fill", category: "Generate", parameters: [
        .color("color", "Color", default: RGBAColor(red: 1, green: 0, blue: 0)),
        .number("opacity", "Opacity", default: 100, min: 0, max: 100, unit: .percent),
    ])

    func isIdentity(_ params: [String: PropertyValue]) -> Bool { number("opacity", in: params) <= 0 }

    func render(_ input: any MTLTexture, params: [String: PropertyValue], in context: EffectContext) throws -> any MTLTexture {
        if isIdentity(params) { return input }
        let pipeline = try Self.pipeline(context.device)
        let color = color("color", in: params)
        let uniforms = SIMD4<Float>(Float(color.red), Float(color.green), Float(color.blue), Float(number("opacity", in: params) / 100))
        return try context.run(pipeline, inputs: [input], uniforms: uniforms)
    }

    static func pipeline(_ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.pipeline(fragment: "phasma_fill", source: shader)
    }

    private static let shader = """
    fragment float4 phasma_fill(PhasmaVertex in [[stage_in]], texture2d<float> source [[texture(0)]],
                                sampler s [[sampler(0)]], constant float4 &fill [[buffer(0)]]) {
        float4 c = phasma_unpremultiply(source.sample(s, in.uv));
        c.rgb = mix(c.rgb, fill.rgb, fill.a);
        return phasma_premultiply(c);
    }
    """
}


extension LayerEffects {
    /// Compiles and caches all picture-effect pipelines on a background thread chosen by the caller.
    /// Returns the distinct number of pipelines touched, including the blur reconstruction pass.
    @discardableResult
    public static func warmUp(on device: RenderDevice) throws -> Int {
        var count = 0
        for effect in FragmentSources.groups.flatMap({ $0 }) + FragmentSources.mapped {
            if let source = try PrismGrade.program(for: effect, values: [:])?.source ?? FragmentSources.byID[effect.descriptor.id] {
                _ = try device.pipeline(fragment: effect.fragment, source: source)
                count += 1
            }
        }
        _ = try LumetriEffect.exposurePipeline(device)
        for fragment in BlurKernel.fragments { _ = try BlurKernel.pipeline(fragment, device) }
        for fragment in HaloEffect.fragments { _ = try HaloEffect.pipeline(fragment, device) }
        for fragment in MorphologyEffect.fragments { _ = try MorphologyEffect.pipeline(fragment, device) }
        _ = try InvertEffect.pipeline(device)
        _ = try FillEffect.pipeline(device)
        _ = try CurvesEffect.pipeline(device)
        _ = try ApplyLUTEffect.pipeline(device)
        _ = try BurnInEffect.pipeline(device)
        _ = try CameraLensBlurEffect.pipeline(device)
        try AutoToneEffect.warmUp(device)
        _ = try ColoramaEffect.pipeline(device)
        _ = try GridWarpEffect.pipeline(device)
        _ = try ParticleEffect.pipeline(device)
        _ = try device.pipeline(fragment: "phasma_copy_fragment", source: "")
        count += try EnergyHaloEffect.warmUp(device)
        count += try EnergyGlow.warmUp(device)
        return count + BlurKernel.fragments.count + HaloEffect.fragments.count + MorphologyEffect.fragments.count + 14
    }
}
