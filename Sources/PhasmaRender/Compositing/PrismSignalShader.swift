import PrismColorCore
import PrismColorMetal

/// Share Prism's exact signal definitions across layers, effects
/// and delivery. All inputs to shader construction are fixed engine constants.
enum PrismSignalShader {
    static let ycc = try! YCbCr(matrix: .bt709)

    static let source: String = {
        let program = try! MetalProgram(TransformPlan(inputs: 3, stages: [ycc.encodeStage()]))
        func transfer(_ encode: Bool) -> String {
            let curve = PrismColorCore.TransferFunction.bt709
            return ["c.x", "c.y", "c.z"].map { curve.metalExpression(input: $0, encoding: encode) }.joined(separator: ",")
        }
        return """
            static inline float3 phasma_ycc(float3 c) {
                float4 v = float4(c, 1);
                \(program.statements)
                return v.xyz;
            }
            static inline float phasma_luma(float3 c) { return phasma_ycc(c).x; }
            static inline float3 phasma_to_linear(float3 c) { float3 direction = sign(c); c = abs(c); return direction * float3(\(transfer(false))); }
            static inline float3 phasma_from_linear(float3 c) { float3 direction = sign(c); c = abs(c); return direction * float3(\(transfer(true))); }

            """
    }()
}
