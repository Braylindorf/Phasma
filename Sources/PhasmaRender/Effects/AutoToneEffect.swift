import Metal
import PhasmaCore

/// Percentile levels using an integer histogram. Transparent pixels do not influence the endpoints.
struct AutoToneEffect: LayerEffect {
    static let all = [Self(contrast: false), Self(contrast: true)]
    let descriptor: EffectDescriptor
    let contrast: Bool

    private init(contrast: Bool) {
        self.contrast = contrast
        descriptor = EffectDescriptor(id: contrast ? "color.autoContrast" : "color.autoLevels",
                                      name: contrast ? "Auto Contrast" : "Auto Levels", category: "Color Correction",
                                      parameters: [.pct("blackClip", "Black Clip", 0.1, 0...49),
                                                   .pct("whiteClip", "White Clip", 0.1, 0...49),
                                                   .pct("blend", "Blend With Original", 0)])
    }

    func isIdentity(_ params: EffectValues) -> Bool { bounded("blend", params) == 100 }

    private static let pipelines = Result {
        let device = try RenderDevice.shared().device
        let library = try device.makeLibrary(source: ShaderPrelude.source + shader, options: nil)
        guard let bin = library.makeFunction(name: "phasma_autotone_bin"),
              let reduce = library.makeFunction(name: "phasma_autotone_reduce") else {
            throw PhasmaError("Couldn't find the automatic tone shaders.")
        }
        return try (device.makeComputePipelineState(function: bin), device.makeComputePipelineState(function: reduce))
    }

    func render(_ input: any MTLTexture, params: EffectValues, in context: EffectContext) throws -> any MTLTexture {
        if isIdentity(params) { return input }
        let (bin, reduce) = try Self.pipelines.get()
        let length = 4 * 256 * MemoryLayout<UInt32>.stride
        guard let bins = context.device.device.makeBuffer(length: length, options: .storageModePrivate),
              let endpoints = context.device.device.makeBuffer(length: 4 * MemoryLayout<SIMD2<Float>>.stride,
                                                               options: .storageModePrivate),
              let blit = context.commandBuffer.makeBlitCommandEncoder() else {
            throw PhasmaError("Couldn't allocate automatic tone histogram storage.")
        }
        blit.fill(buffer: bins, range: 0..<length, value: 0)
        blit.endEncoding()

        let threads = MTLSize(width: 128, height: 1, depth: 1)
        guard let count = context.commandBuffer.makeComputeCommandEncoder() else {
            throw PhasmaError("Couldn't start the automatic tone histogram.")
        }
        count.setComputePipelineState(bin)
        count.setTexture(input, index: 0)
        count.setBuffer(bins, offset: 0, index: 0)
        count.dispatchThreadgroups(MTLSize(width: (input.width * input.height + 2047) / 2048, height: 1, depth: 1),
                                   threadsPerThreadgroup: threads)
        count.endEncoding()

        let clip = SIMD2(Float(bounded("blackClip", params) / 100), Float(bounded("whiteClip", params) / 100))
        guard let levels = context.commandBuffer.makeComputeCommandEncoder() else {
            throw PhasmaError("Couldn't start the automatic tone reduction.")
        }
        levels.setComputePipelineState(reduce)
        levels.setBuffer(bins, offset: 0, index: 0)
        levels.setBuffer(endpoints, offset: 0, index: 1)
        withMetalUniforms(clip) { levels.setBytes($0, length: $1, index: 2) }
        levels.dispatchThreads(MTLSize(width: 4, height: 1, depth: 1),
                               threadsPerThreadgroup: MTLSize(width: 4, height: 1, depth: 1))
        levels.endEncoding()

        let target = try context.makeTexture(width: input.width, height: input.height)
        let pipeline = try Self.pipeline(context.device)
        let encoder = try context.renderPass(into: target)
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(input, index: 0)
        encoder.setFragmentBuffer(endpoints, offset: 0, index: 0)
        encoder.uniforms(SIMD2(Float(1 - bounded("blend", params) / 100), contrast ? 1 : 0), index: 1)
        encoder.fullscreen()
        encoder.endEncoding()
        return target
    }

    static func warmUp(_ device: RenderDevice) throws {
        _ = try pipelines.get()
        _ = try pipeline(device)
    }

    private static func pipeline(_ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.pipeline(fragment: "phasma_autotone_apply", source: shader)
    }

    private static let shader = """
    // As in Kinema's scope and Chroma's histogram, accumulate locally before atomically reducing
    // into device storage. Integer bin counts and ordered percentile selection are deterministic.
    kernel void phasma_autotone_bin(texture2d<float, access::read> pic [[texture(0)]],
                                    device atomic_uint *bins [[buffer(0)]],
                                    uint lane [[thread_index_in_threadgroup]], uint tile [[threadgroup_position_in_grid]]) {
        threadgroup atomic_uint local[1024];
        for (uint i = lane; i < 1024; i += 128) atomic_store_explicit(&local[i], 0, memory_order_relaxed);
        threadgroup_barrier(mem_flags::mem_threadgroup);
        uint width = pic.get_width(), count = width * pic.get_height();
        uint limit = min((tile + 1) * 2048, count);
        for (uint i = tile * 2048 + lane; i < limit; i += 128) {
            float4 c = pic.read(uint2(i % width, i / width));
            if (c.a <= 0.0) continue;
            float3 rgb = c.rgb / c.a;
            uint4 code = uint4(round(saturate(float4(rgb, phasma_luma(rgb))) * 255.0));
            for (uint k = 0; k < 4; k++)
                atomic_fetch_add_explicit(&local[k * 256 + code[k]], 1, memory_order_relaxed);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        for (uint i = lane; i < 1024; i += 128) {
            uint n = atomic_load_explicit(&local[i], memory_order_relaxed);
            if (n) atomic_fetch_add_explicit(&bins[i], n, memory_order_relaxed);
        }
    }
    kernel void phasma_autotone_reduce(device const uint *bins [[buffer(0)]], device float2 *levels [[buffer(1)]],
                                       constant float2 &clip [[buffer(2)]], uint channel [[thread_position_in_grid]]) {
        device const uint *counts = bins + channel * 256;
        uint total = 0;
        for (uint i = 0; i < 256; ++i) total += counts[i];
        if (!total) { levels[channel] = float2(0.0, 1.0); return; }
        uint cutLow = uint(floor(clip.x * float(total)));
        uint cutHigh = uint(floor(clip.y * float(total)));
        uint lo = 0, hi = 255, accumulated = 0;
        for (; lo < 255; ++lo) { accumulated += counts[lo]; if (accumulated > cutLow) break; }
        accumulated = 0;
        for (; hi > 0; --hi) { accumulated += counts[hi]; if (accumulated > cutHigh) break; }
        levels[channel] = hi > lo ? float2(lo, hi) / 255.0 : float2(0.0, 1.0);
    }
    fragment float4 phasma_autotone_apply(PhasmaVertex in [[stage_in]], texture2d<float> input [[texture(0)]],
                                          device const float2 *levels [[buffer(0)]],
                                          constant float2 &u [[buffer(1)]]) {
        float4 c = phasma_unpremultiply(input.read(uint2(in.position.xy)));
        float3 lo = u.y ? float3(levels[3].x) : float3(levels[0].x, levels[1].x, levels[2].x);
        float3 hi = u.y ? float3(levels[3].y) : float3(levels[0].y, levels[1].y, levels[2].y);
        c.rgb = mix(c.rgb, saturate((c.rgb - lo) / (hi - lo)), u.x);
        return phasma_premultiply(c);
    }
    """
}
