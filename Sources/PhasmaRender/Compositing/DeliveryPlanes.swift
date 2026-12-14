import PrismColorCore
import PrismColorMetal
import CoreVideo
import Metal
import PhasmaCore

/// Adapted from Kinema's encoder-plane pass. Both planes alias the encoder's IOSurface.
enum DeliveryPlanes {
    private static let pipeline = Result<any MTLComputePipelineState, any Error> {
        let device = try RenderDevice.shared().device
        let library = try device.makeLibrary(source: ShaderPrelude.source + source, options: VideoUniforms.compileOptions())
        guard let function = library.makeFunction(name: "phasma_planes") else {
            throw PhasmaError("Couldn't find the GPU encoder input shader.")
        }
        return try device.makeComputePipelineState(function: function)
    }

    static func warmUp() throws { _ = try pipeline.get() }

    static func encode(_ picture: any MTLTexture, into buffer: CVPixelBuffer, tenBit: Bool,
                       delivery: DeliveryUniforms, in context: EffectContext) throws {
        let y = try context.device.surfaceTexture(for: buffer, plane: 0, format: tenBit ? .r16Unorm : .r8Unorm, usage: .shaderWrite)
        let cbcr = try context.device.surfaceTexture(for: buffer, plane: 1, format: tenBit ? .rg16Unorm : .rg8Unorm, usage: .shaderWrite)
        let shader = try pipeline.get()
        guard let encoder = context.commandBuffer.makeComputeCommandEncoder() else {
            throw PhasmaError("Couldn't start the GPU encoder input pass.")
        }
        encoder.setComputePipelineState(shader)
        encoder.setTexture(picture, index: 0)
        encoder.setTexture(y, index: 1)
        encoder.setTexture(cbcr, index: 2)
        let range = tenBit ? ten : eight
        withMetalUniforms(range) { encoder.setBytes($0, length: $1, index: 0) }
        withMetalUniforms(delivery) { encoder.setBytes($0, length: $1, index: 1) }
        encoder.dispatchThreads(MTLSize(width: cbcr.width, height: cbcr.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: shader.threadExecutionWidth, height: 4, depth: 1))
        encoder.endEncoding()
    }

    struct RangeUniforms {
        let pedestal: SIMD3<Float>
        let excursion: SIMD3<Float>
        let unit: Float

        init(bits: Int) throws {
            let range = try VideoRangeTransform(range: .narrow, packing: bits == 8 ? .native(bits: 8) : .msbPacked(bits: 10))
            let zero = try range.quantize(.zero)
            let extent = try range.quantize(.init(1, 0.5, 0.5)) &- zero
            pedestal = SIMD3<Float>(zero)
            excursion = SIMD3<Float>(extent) * SIMD3(1, 2, 2)
            unit = Float(range.encode(.zero).x) / pedestal.x
        }
    }
    private static let eight = try! RangeUniforms(bits: 8)
    private static let ten = try! RangeUniforms(bits: 10)

    // ITU-R BT.709 video range and a centered 2×2 sample for each 4:2:0 chroma cell.
    // Apple stores the 10-bit codes in bits 15…6.
    private static let source = """
    struct DeliveryRange { float3 pedestal, excursion; float unit; };
    struct Delivery { float4 background, region; uint dither, linear; };
    kernel void phasma_planes(texture2d<float, access::read> picture [[texture(0)]],
                              texture2d<float, access::write> luma [[texture(1)]],
                              texture2d<float, access::write> chroma [[texture(2)]],
                              constant DeliveryRange &range [[buffer(0)]], constant Delivery &u [[buffer(1)]],
                              uint2 cell [[thread_position_in_grid]]) {
        float2 sum = 0.0;
        for (uint i = 0; i < 4; ++i) {
            uint2 p = cell * 2 + uint2(i & 1, i >> 1);
            float2 center = float2(p) + 0.5;
            bool inside = all(center >= u.region.xy) && all(center < u.region.zw);
            float4 c = inside ? picture.read(p) : float4(0.0);
            float3 rgb = c.rgb + u.background.rgb * (1.0 - c.a);
            if (u.linear) rgb = phasma_from_linear(rgb);
            rgb = saturate(rgb);
            float3 ycc = phasma_ycc(rgb);
            sum += ycc.yz;
            luma.write(float4(round(range.pedestal.x + range.excursion.x * ycc.x) * range.unit), p);
        }
        float2 uv = clamp(sum * 0.25, -0.5, 0.5);
        chroma.write(float4(round(range.pedestal.yz + range.excursion.yz * uv) * range.unit, 0, 0), cell);
    }
    """
}
