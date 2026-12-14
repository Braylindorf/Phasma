import Foundation
import Metal
import PhasmaCore
import simd

/// Four normalized Gaussian lobes of the premultiplied source, tinted in linear light.
struct EnergyHaloEffect: LayerEffect {
    let descriptor = EffectDescriptor(id: "stylize.energyHalo", name: "Energy Halo", category: "Stylize", parameters: [
        .color("coreColor", "Core Color", default: .white),
        .color("tint", "Tint", default: RGBAColor(red: 0.25, green: 0.8, blue: 1)),
        .fx("falloff", "Falloff", 1.5, 0.25...4),
        .px("radius", "Radius", 48, 0...512),
        .pct("intensity", "Intensity", 100, 0...800),
    ])
    var prefersLinearInput: Bool { true }

    func isIdentity(_ params: EffectValues) -> Bool {
        bounded("radius", params) == 0 || bounded("intensity", params) == 0
    }

    func expansion(_ params: EffectValues) -> Double {
        // Three sigma, rounded coarse taps, and both the box and reconstruction footprints.
        isIdentity(params) ? 0 : ceil(4 * bounded("radius", params)) + 2
    }

    private struct Level {
        var origin: SIMD2<Int32>
        let image: any MTLTexture
        let size: SIMD2<Int32>
    }

    private struct Reduce {
        var offset, sourceSize, resultSize: SIMD2<Int32>
    }

    private struct Gaussian {
        var direction: SIMD2<Float>
        var size: SIMD2<Int32>
        var count: UInt32
        var weights: InlineArray<17, SIMD2<Float>>
    }

    private struct Combine {
        var colors: InlineArray<4, SIMD4<Float>> = .init(repeating: .zero)
        var mappings: InlineArray<4, SIMD4<Float>> = .init(repeating: .zero)
        var sizes: InlineArray<4, SIMD2<Int32>> = .init(repeating: .zero)
        var sourceSize: SIMD2<Int32>
    }

    func render(_ input: any MTLTexture, params: EffectValues, in context: EffectContext) throws -> any MTLTexture {
        try render(input, size: PixelSize(width: input.width, height: input.height), params: params, in: context, pooled: false)
    }

    // The logical extent selects pyramid phase, edges and reconstruction coordinates. Only the
    // allocation is rounded, so trim animation doesn't need a new texture for every ink rectangle.
    func render(_ input: any MTLTexture, size: PixelSize, params: EffectValues, in context: EffectContext,
                pooled: Bool) throws -> any MTLTexture {
        guard !isIdentity(params) else { return input }
        let radius = context.texels(bounded("radius", params))
        // Only the layer-space phase matters. The period exceeds the coarsest possible level
        // at RenderRequest's maximum scale, and keeps distant layer origins in integer range.
        func phase(_ origin: Double) -> Int32 {
            let pixel = (origin * context.renderScale).rounded()
            return pixel.isFinite ? Int32(pixel.truncatingRemainder(dividingBy: Double(1 << 24))) : 0
        }
        let sourceSize = SIMD2(Int32(size.width), Int32(size.height))
        let first = Level(origin: SIMD2(phase(context.layerRect.x), phase(context.layerRect.y)), image: input, size: sourceSize)
        var level = first
        var factor: Float = 1
        var combine = Combine(sourceSize: sourceSize)
        var lobes: [any MTLTexture] = []
        lobes.reserveCapacity(4)
        let core = WorkingColor.light(color("coreColor", in: params).renderVector)
        let tint = WorkingColor.light(color("tint", in: params).renderVector)
        let falloff = Float(bounded("falloff", params))
        let weights = SIMD4<Float>(1, exp2(-falloff), exp2(-2 * falloff), exp2(-3 * falloff))
        let energy = Float(bounded("intensity", params) / 100) / (weights.x + weights.y + weights.z + weights.w)
        let reduce = try Self.pipeline("phasma_energy_reduce", context.device)
        let filter = try Self.pipeline("phasma_energy_filter", context.device)

        // Burt and Adelson, "The Laplacian Pyramid as a Compact Image Code" (1983):
        // represent wide filters at successively lower sample densities. Here consecutive box
        // averages are the reduction filter. Their variance and the bilinear reconstruction's
        // variance are subtracted from the desired Gaussian variance.
        for i in 0..<4 {
            let sigma = radius / Float(8 >> i)
            while sigma / factor >= 6 {
                let origin = level.origin &>> 1
                let end = (level.origin &+ level.size &+ SIMD2(repeating: 1)) &>> 1
                let dimensions = end &- origin
                let uniforms = Reduce(offset: (origin &* 2) &- level.origin, sourceSize: level.size, resultSize: dimensions)
                let image = try draw(reduce, inputs: [level.image], uniforms: uniforms, size: dimensions, pooled: pooled, in: context)
                if level.image !== input { context.reuseTextureAfterEncoding(level.image) }
                level = Level(origin: origin, image: image, size: dimensions)
                factor *= 2
            }

            let scaled = sigma / factor
            let foot = factor == 1 ? 0 : (1 - 1 / (factor * factor)) / 12 + 1 / Float(6)
            let taps = BlurKernel.taps(sqrt(max(0, scaled * scaled - foot)), step: .zero, box: false,
                                      repeatEdge: false, edge: BlurKernel.fullBounds)
            let horizontal = try draw(filter, inputs: [level.image],
                                      uniforms: Gaussian(direction: SIMD2(1, 0), size: level.size, count: taps.count, weights: taps.weights),
                                      size: level.size, pooled: pooled, in: context)
            let lobe = try draw(filter, inputs: [horizontal],
                                uniforms: Gaussian(direction: SIMD2(0, 1), size: level.size, count: taps.count, weights: taps.weights),
                                size: level.size, pooled: pooled, in: context)
            context.reuseTextureAfterEncoding(horizontal)
            lobes.append(lobe)
            let ink = core + (tint - core) * (Float(i) / 3)
            let amplitude = ink.w * weights[i] * energy
            combine.colors[i] = SIMD4(ink.x, ink.y, ink.z, 1) * amplitude
            let offset = SIMD2<Float>(first.origin) / factor - SIMD2<Float>(level.origin)
            combine.mappings[i] = SIMD4(1 / factor, 0, offset.x, offset.y)
            combine.sizes[i] = level.size
        }

        if level.image !== input { context.reuseTextureAfterEncoding(level.image) }
        let result = try draw(Self.pipeline("phasma_energy_combine", context.device), inputs: [input] + lobes,
                              uniforms: combine, size: sourceSize, pooled: pooled, in: context)
        for lobe in lobes { context.reuseTextureAfterEncoding(lobe) }
        return result
    }

    static func samplingExtent(_ size: PixelSize, in texture: any MTLTexture) -> PixelSize {
        // Write one transparent guard texel on the right and bottom when the backing continues.
        PixelSize(width: min(size.width + 1, texture.width), height: min(size.height + 1, texture.height))
    }

    private func draw<Uniforms>(_ pipeline: any MTLRenderPipelineState, inputs: [any MTLTexture], uniforms: Uniforms,
                                size: SIMD2<Int32>, pooled: Bool, in context: EffectContext) throws -> any MTLTexture {
        let logical = PixelSize(width: Int(size.x), height: Int(size.y))
        let target = try context.texture(pooled ? vectorStorageSize(logical) : logical)
        try context.drawRaster(pipeline, inputs: inputs, uniforms: uniforms, into: target,
                               extent: Self.samplingExtent(logical, in: target))
        return target
    }

    private static let fragments = ["phasma_energy_reduce", "phasma_energy_filter", "phasma_energy_combine"]

    static func warmUp(_ device: RenderDevice) throws -> Int {
        for fragment in fragments { _ = try pipeline(fragment, device) }
        return fragments.count
    }

    private static func pipeline(_ fragment: String, _ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.pipeline(fragment: fragment, source: shader)
    }

    private static let shader = """
    constexpr sampler energy_zero(coord::normalized, address::clamp_to_zero, filter::linear);

    static float4 energy_read(texture2d<float> src, int2 p, int2 size) {
        if (any(p < 0) || any(p >= size)) return float4(0);
        return src.read(uint2(p));
    }
    struct EnergySampling {
        float2 scale, guardUV;
    };
    static EnergySampling energy_sampling(int2 size, uint width, uint height) {
        float2 backing = float2(width, height);
        return {float2(size) / backing, (float2(size) + 0.5) / backing};
    }
    static float2 energy_uv(float2 uv, EnergySampling s) {
        // The guard is zero at its center and beyond. Clamp distant reads to it.
        return min(uv * s.scale, s.guardUV);
    }

    struct EnergyReduce { int2 offset, sourceSize, resultSize; };
    fragment float4 phasma_energy_reduce(PhasmaVertex in [[stage_in]], texture2d<float> src [[texture(0)]],
        constant EnergyReduce &u [[buffer(0)]]) {
        // Parent texel (x,y) always averages layer texels (2x,2y) through (2x+1,2y+1).
        int2 pixel = int2(in.position.xy);
        if (any(pixel >= u.resultSize)) return float4(0);
        int2 p = pixel * 2 + u.offset;
        return (energy_read(src, p, u.sourceSize) + energy_read(src, p + int2(1,0), u.sourceSize)
              + energy_read(src, p + int2(0,1), u.sourceSize) + energy_read(src, p + 1, u.sourceSize)) * 0.25;
    }

    struct EnergyGaussian { float2 direction; int2 size; uint count; float2 weights[17]; };
    fragment float4 phasma_energy_filter(PhasmaVertex in [[stage_in]], texture2d<half> src [[texture(0)]],
        constant EnergyGaussian &u [[buffer(0)]]) {
        if (any(int2(in.position.xy) >= u.size)) return float4(0);
        float2 inv = 1.0 / float2(u.size);
        float2 uv = in.position.xy * inv, step = u.direction * inv;
        float4 sum = float4(src.read(uint2(in.position.xy))) * u.weights[0].y;
        if (all(u.size == int2(src.get_width(), src.get_height()))) {
            for (uint i = 1; i < u.count; ++i) {
                float2 d = u.weights[i].x * step;
                sum += (float4(src.sample(energy_zero, uv - d)) + float4(src.sample(energy_zero, uv + d))) * u.weights[i].y;
            }
        } else {
            EnergySampling sampling = energy_sampling(u.size, src.get_width(), src.get_height());
            for (uint i = 1; i < u.count; ++i) {
                float2 d = u.weights[i].x * step;
                sum += (float4(src.sample(energy_zero, energy_uv(uv - d, sampling)))
                      + float4(src.sample(energy_zero, energy_uv(uv + d, sampling)))) * u.weights[i].y;
            }
        }
        return sum;
    }

    struct EnergyCombine { float4 colors[4]; float4 mappings[4]; int2 sizes[4]; int2 sourceSize; };
    static float4 energy_lobe(texture2d<float> src, float2 p, float4 map, int2 size) {
        float2 uv = (p * map.x + map.zw) / float2(size);
        if (all(size == int2(src.get_width(), src.get_height()))) return src.sample(energy_zero, uv);
        return src.sample(energy_zero, energy_uv(uv, energy_sampling(size, src.get_width(), src.get_height())));
    }
    fragment float4 phasma_energy_combine(PhasmaVertex in [[stage_in]], texture2d<float> src [[texture(0)]],
        texture2d<float> a [[texture(1)]], texture2d<float> b [[texture(2)]],
        texture2d<float> c [[texture(3)]], texture2d<float> d [[texture(4)]],
        constant EnergyCombine &u [[buffer(0)]]) {
        float2 p = in.position.xy;
        if (any(int2(p) >= u.sourceSize)) return float4(0);
        float4 original = src.read(uint2(p));
        float4 halo = energy_lobe(a, p, u.mappings[0], u.sizes[0]) * u.colors[0]
                    + energy_lobe(b, p, u.mappings[1], u.sizes[1]) * u.colors[1]
                    + energy_lobe(c, p, u.mappings[2], u.sizes[2]) * u.colors[2]
                    + energy_lobe(d, p, u.mappings[3], u.sizes[3]) * u.colors[3];
        return original + float4(halo.rgb, saturate(halo.a)) * (1.0 - original.a);
    }
    """
}
