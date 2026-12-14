enum EnergyShaders {
    static let source = FragmentEffect.common + "\n" + """
    constexpr sampler path_energy_zero(coord::pixel, address::clamp_to_zero, filter::linear);

    static float path_energy_read(texture2d<half> src, int2 p, int2 size) {
        if (any(p < 0) || any(p >= size)) return 0.0;
        return float(src.read(uint2(p)).r);
    }

    static float path_energy_sample(texture2d<half> src, float2 p, int2 size) {
        if (any(p <= -0.5) || any(p >= float2(size) + 0.5)) return 0.0;
        return float(src.sample(path_energy_zero, p).r);
    }

    fragment float phasma_path_energy_coverage(PhasmaVertex in [[stage_in]], texture2d<float> area [[texture(0)]],
        constant int2 &size [[buffer(0)]]) {
        int2 p = int2(in.position.xy);
        return any(p >= size) ? 0.0 : saturate(area.read(uint2(p)).r);
    }

    struct EnergyPathWarp {
        int2 origin, size; float amplitude, wavelength, phase; uint seed, noiseType; float2 direction;
    };

    fragment float phasma_path_energy_warp(PhasmaVertex in [[stage_in]], texture2d<half> core [[texture(0)]],
        constant EnergyPathWarp &u [[buffer(0)]]) {
        int2 p = int2(in.position.xy);
        if (any(p >= u.size)) return 0.0;
        // The field lives on the anchored layer grid. Translate it continuously in layer time.
        float2 world = float2(p + u.origin) + 0.5;
        float2 q = world / u.wavelength;
        float2 offset;
        if (u.noiseType == 2) {
            float2 crossFlow = float2(-u.direction.y, u.direction.x);
            float2 t = float2(dot(q, crossFlow) * 1.8, dot(q, u.direction) * 0.6 - u.phase);
            float ridge = 1.0 - abs(2.0 * fx_noise(t, u.seed) - 1.0);
            float lick = ridge * ridge * ridge;
            float turbulence = 2.0 * fx_noise(t * 2.7 + float2(0.0, -u.phase * 0.7), u.seed ^ 0xa35be521) - 1.0;
            offset = u.amplitude * (u.direction * lick * (0.78 + 0.16 * turbulence)
                                    + crossFlow * turbulence * 0.25);
        } else {
            q += u.phase * float2(1.0, 0.47);
            uint count = u.noiseType == 0 ? 1 : 3;
            float2 flow = float2(0.0);
            float weight = 1.0, total = 0.0;
            for (uint i = 0; i < count; ++i) {
                uint seed = u.seed + i * 0x9e3779b9;
                float2 value = float2(fx_noise(q, seed), fx_noise(q, seed ^ 0x734ab9d1));
                flow += weight * (value * 2.0 - 1.0);
                total += weight;
                weight *= 0.55;
                q *= 2.0;
            }
            offset = flow * (u.amplitude * 0.70710678 / total);
        }
        // Keep part of the emission on the wire to connect warped filaments to the core.
        float anchored = path_energy_read(core, p, u.size);
        return mix(anchored, path_energy_sample(core, in.position.xy - offset, u.size), 0.76);
    }

    struct EnergyPathReduce { int2 offset, sourceSize, targetSize; };
    fragment float phasma_path_energy_reduce(PhasmaVertex in [[stage_in]], texture2d<half> src [[texture(0)]],
        constant EnergyPathReduce &u [[buffer(0)]]) {
        int2 pixel = int2(in.position.xy);
        if (any(pixel >= u.targetSize)) return 0.0;
        int2 p = pixel * 2 + u.offset;
        return (path_energy_read(src, p, u.sourceSize) + path_energy_read(src, p + int2(1,0), u.sourceSize)
              + path_energy_read(src, p + int2(0,1), u.sourceSize) + path_energy_read(src, p + 1, u.sourceSize)) * 0.25;
    }

    struct EnergyPathGaussian {
        int2 offset, sourceSize, targetSize; float2 direction; uint count; float2 weights[17];
    };
    fragment float phasma_path_energy_filter(PhasmaVertex in [[stage_in]], texture2d<half> src [[texture(0)]],
        constant EnergyPathGaussian &u [[buffer(0)]]) {
        int2 pixel = int2(in.position.xy);
        if (any(pixel >= u.targetSize)) return 0.0;
        float2 p = in.position.xy + float2(u.offset);
        float sum = path_energy_read(src, pixel + u.offset, u.sourceSize) * u.weights[0].y;
        for (uint i = 1; i < u.count; ++i) {
            float2 d = u.direction * u.weights[i].x;
            float a = path_energy_sample(src, p - d, u.sourceSize);
            float b = path_energy_sample(src, p + d, u.sourceSize);
            sum += (a + b) * u.weights[i].y;
        }
        return sum;
    }

    struct EnergyPathMap { int2 offset, size; float factor, gain; };
    struct EnergyPathComposite {
        float4 coreColor, glowColor; EnergyPathMap core, lobes[4]; float flicker, coreCoverageScale; uint mode; int4 lightRect;
    };
    static float path_energy_lobe(texture2d<half> src, int2 p, EnergyPathMap map) {
        if (map.gain == 0.0) return 0.0;
        return path_energy_sample(src, (float2(p + map.offset) + 0.5) * map.factor, map.size) * map.gain;
    }

    fragment float4 phasma_path_energy_combine(PhasmaVertex in [[stage_in]], texture2d<half> original [[texture(0)]],
        texture2d<half> core [[texture(1)]], texture2d<half> a [[texture(2)]], texture2d<half> b [[texture(3)]],
        texture2d<half> c [[texture(4)]], texture2d<half> d [[texture(5)]], constant EnergyPathComposite &u [[buffer(0)]]) {
        int2 p = int2(in.position.xy);
        if (any(p < u.lightRect.xy) || any(p >= u.lightRect.zw)) {
            return u.mode == 0 ? float4(original.read(uint2(p))) : float4(0.0);
        }
        float edge = saturate(path_energy_read(core, p + u.core.offset, u.core.size));
        float glow = (path_energy_lobe(a, p, u.lobes[0]) + path_energy_lobe(b, p, u.lobes[1])
                    + path_energy_lobe(c, p, u.lobes[2]) + path_energy_lobe(d, p, u.lobes[3])) * u.glowColor.a * u.flicker;
        float coreAlpha = edge * u.coreColor.a * u.flicker;
        float3 coreInk = mix(u.glowColor.rgb, u.coreColor.rgb, smoothstep(0.0, 0.85, edge / u.coreCoverageScale));
        float3 light = coreInk * coreAlpha + u.glowColor.rgb * glow;
        // The emissive RGB stays linear and unclipped. Convert energy to bounded
        // opacity by transmittance, with a luminance term to avoid a dark halo.
        float glowAlpha = 1.0 - exp(-glow * max(0.05, phasma_luma(u.glowColor.rgb)));
        float alpha = coreAlpha + glowAlpha * (1.0 - coreAlpha);
        if (u.mode == 2) return float4(alpha);
        if (u.mode == 1) return float4(light, alpha);
        float4 base = float4(original.read(uint2(p)));
        return float4(base.rgb + light, alpha + base.a * (1.0 - alpha));
    }
    """
}
