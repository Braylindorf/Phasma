import Foundation
import Metal
import PhasmaCore

struct LumetriEffect: LayerEffect {
    static let id = "color.lumetri"
    let general: FragmentEffect
    var descriptor: EffectDescriptor { general.descriptor }
    private let otherControls: [PropertySpec]

    init(general: FragmentEffect) {
        self.general = general
        let exposureControls = Set(["temperature", "tint", "exposure", "blend"])
        otherControls = general.descriptor.parameters.filter { !exposureControls.contains($0.id) }
    }

    func isIdentity(_ params: EffectValues) -> Bool { general.isIdentity(params) }

    func render(_ input: any MTLTexture, params: EffectValues, in context: EffectContext) throws -> any MTLTexture {
        if isIdentity(params) { return input }
        guard otherControls.allSatisfy({ (params[$0.id] ?? $0.defaultValue) == $0.defaultValue }) else {
            return try general.render(input, params: params, in: context)
        }

        // With exposure and white balance alone the Prism linear-light grade is a matrix.
        let grade = try PrismGrade.light(general, params)
        let uniforms = ExposureUniforms(red: SIMD3<Float>(grade.evaluate(.init(1, 0, 0))),
                                        green: SIMD3<Float>(grade.evaluate(.init(0, 1, 0))),
                                        blue: SIMD3<Float>(grade.evaluate(.init(0, 0, 1))),
                                        blend: Float(bounded("blend", params) * 0.01))
        return try context.run(Self.exposurePipeline(context.device), inputs: [input], uniforms: uniforms)
    }

    private struct ExposureUniforms {
        var red, green, blue: SIMD3<Float>
        var blend: Float
    }

    static func exposurePipeline(_ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.pipeline(fragment: "phasma_lumetri_exposure", source: exposureShader)
    }

    private static let exposureShader = """
    struct ExposureUniforms { float3 red, green, blue; float blend; };

    fragment float4 phasma_lumetri_exposure(PhasmaVertex in [[stage_in]], texture2d<float> src [[texture(0)]],
                                           constant ExposureUniforms &u [[buffer(0)]]) {
        float4 original = src.read(uint2(in.position.xy));
        if (original.a <= 0.0) return original * u.blend;
        float3 light = phasma_to_linear(original.rgb / original.a);
        float3 graded = phasma_from_linear(float3x3(u.red, u.green, u.blue) * light);
        return float4(mix(graded * original.a, original.rgb, u.blend), original.a);
    }
    """
}
