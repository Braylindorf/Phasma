import PhasmaCore

extension RGBAColor {
    var renderVector: SIMD4<Float> { SIMD4(Float(red), Float(green), Float(blue), Float(alpha)) }
}

enum LayerShaders {
    static let source = SourceConversion.shader + """

    // W3C Compositing and Blending Level 1, sections 10.1 and 10.2.
    static float blendLum(float3 c) { return dot(c, float3(0.30, 0.59, 0.11)); }
    static float blendSat(float3 c) { return max(c.r, max(c.g,c.b)) - min(c.r,min(c.g,c.b)); }
    static float3 setLum(float3 c, float l) {
        c += l - blendLum(c);
        float lo = min(c.r, min(c.g,c.b)), hi = max(c.r, max(c.g,c.b));
        if (lo < 0.0) c = l + (c - l) * l / max(l - lo, 1e-7);
        if (hi > 1.0) c = l + (c - l) * (1.0 - l) / max(hi - l, 1e-7);
        return c;
    }
    static float3 setSat(float3 c, float s) {
        float span = blendSat(c);
        return span > 0.0 ? (c - min(c.r, min(c.g,c.b))) * s / span : float3(0.0);
    }
    static float3 hardLight(float3 b, float3 s) {
        return select(2.0 * b * s, 1.0 - 2.0 * (1.0 - b) * (1.0 - s), s > 0.5);
    }
    static float burn(float b, float s) { return b >= 1.0 ? 1.0 : s <= 0.0 ? 0.0 : 1.0 - min(1.0, (1.0 - b) / s); }
    static float dodge(float b, float s) { return b <= 0.0 ? 0.0 : s >= 1.0 ? 1.0 : min(1.0, b / (1.0 - s)); }
    static float vivid(float b, float s) { return s < 0.5 ? burn(b, 2.0 * s) : dodge(b, 2.0 * s - 1.0); }
    static float3 blend(float3 b, float3 s, uint mode) {
        switch (mode) {
        case 1: return min(b, s);
        case 2: return b * s;
        case 3: return float3(burn(b.r,s.r), burn(b.g,s.g), burn(b.b,s.b));
        case 4: return max(b + s - 1.0, 0.0);
        case 5: return dot(s, float3(1.0)) < dot(b, float3(1.0)) ? s : b;
        case 6: return b + s;
        case 7: return max(b, s);
        case 8: return b + s - b * s;
        case 9: return float3(dodge(b.r,s.r), dodge(b.g,s.g), dodge(b.b,s.b));
        case 10: return dot(s, float3(1.0)) > dot(b, float3(1.0)) ? s : b;
        case 11: return hardLight(s, b);
        case 12: {
            float3 d = select(((16.0 * b - 12.0) * b + 4.0) * b, sqrt(max(b, 0.0)), b > 0.25);
            return b + (2.0 * s - 1.0) * select(b * (1.0 - b), d - b, s > 0.5);
        }
        case 13: return hardLight(b, s);
        // Adobe After Effects, blending-mode definitions.
        case 14: return clamp(b + 2.0 * s - 1.0, 0.0, 1.0);
        case 15: return float3(vivid(b.r,s.r), vivid(b.g,s.g), vivid(b.b,s.b));
        case 16: return select(min(b, 2.0 * s), max(b, 2.0 * s - 1.0), s >= 0.5);
        case 17: return step(1.0, b + s);
        case 18: return abs(b - s);
        case 19: return b + s - 2.0 * b * s;
        case 20: return b - s;
        case 21: return b / select(s, float3(1e-6), abs(s) < 1e-6);
        case 22: return setLum(setSat(s, blendSat(b)), blendLum(b));
        case 23: return setLum(setSat(b, blendSat(s)), blendLum(b));
        case 24: return setLum(s, blendLum(b));
        case 25: return setLum(b, blendLum(s));
        default: return s;
        }
    }
    static float4 over(float4 b, float4 s, uint mode) {
        if (mode >= 26) {
            float m = (mode & 1) ? saturate(phasma_luma(s.rgb)) : s.a;
            return b * (mode >= 28 ? 1.0 - m : m);
        }
        if (!mode || s.a <= 0.0 || b.a <= 0.0) return s + b * (1.0 - s.a);
        float3 mixed = blend(b.rgb / b.a, s.rgb / s.a, mode);
        return float4(b.rgb * (1.0 - s.a) + s.rgb * (1.0 - b.a) + b.a * s.a * mixed,
                      s.a + b.a * (1.0 - s.a));
    }

    static float orderedDither(float2 position) {
        // Bayer, 1973: a centered, zero-mean 4x4 ordered threshold.
        uint2 p = uint2(position);
        uint2 bits = uint2(p.x ^ p.y, p.y);
        uint threshold = ((bits.x & 1) << 3) | ((bits.y & 1) << 2) | (bits.x & 2) | ((bits.y >> 1) & 1);
        return ((float(threshold) + 0.5) / 16.0 - 0.5) / 255.0;
    }
    static float4 quantize(float4 c, float2 position) {
        // Preserve premultiplication at the 8-bit boundary.
        float3 rgb = clamp(c.rgb + orderedDither(position) * c.a, 0.0, c.a);
        rgb = select(rgb, float3(c.a), c.rgb >= c.a);
        rgb = select(rgb, float3(0.0), c.rgb <= 0.0);
        return float4(rgb, c.a);
    }
    // Keys (1981), cubic convolution with a = -0.5 (Catmull–Rom).
    static float4 cubicWeights(float t) {
        return float4(t * (-0.5 + t * (1.0 - 0.5 * t)),
                      1.0 + t * t * (-2.5 + 1.5 * t),
                      t * (0.5 + t * (2.0 - 1.5 * t)),
                      t * t * (-0.5 + 0.5 * t));
    }
    static float4 sampleRaster(texture2d<float> pic, sampler s, float2 uv, float2 raster) {
        if (raster.x == 0.0) return pic.sample(s, uv);
        float2 texel = clamp(uv * raster, 0.5, raster - 0.5);
        return pic.sample(s, texel / float2(pic.get_width(), pic.get_height()));
    }
    static float4 bicubic(texture2d<float> pic, sampler s, float2 uv, float2 raster) {
        float2 size = raster.x > 0.0 ? raster : float2(pic.get_width(), pic.get_height());
        float2 p = uv * size - 0.5, base = floor(p);
        float4 x = cubicWeights(p.x - base.x), y = cubicWeights(p.y - base.y);
        // Combine the two positive center taps with one hardware-linear lookup.
        float3 xs = float3(base.x - 1.0, base.x + x.z / (x.y + x.z), base.x + 2.0) + 0.5;
        float3 ys = float3(base.y - 1.0, base.y + y.z / (y.y + y.z), base.y + 2.0) + 0.5;
        float3 xw = float3(x.x, x.y + x.z, x.w), yw = float3(y.x, y.y + y.z, y.w);
        float4 result = 0.0;
        for (uint j = 0; j < 3; ++j)
            for (uint i = 0; i < 3; ++i)
                result += sampleRaster(pic, s, float2(xs[i], ys[j]) / size, raster) * xw[i] * yw[j];
        float alpha = clamp(result.a, 0.0, 1.0);
        return float4(alpha > 0.0 ? result.rgb : float3(0.0), alpha);
    }

    fragment float4 phasma_area(PhasmaVertex in [[stage_in]], texture2d<float> pic [[texture(0)]],
                               constant float4 &u [[buffer(0)]]) {
        float2 ratio = u.xy;
        uint2 size = uint2(u.zw);
        float2 lo = floor(in.position.xy) * ratio, hi = lo + ratio;
        int2 first = int2(floor(lo));
        float4 sum = 0.0;
        // Each pass footprints at most two source pixels wide, with up to three fractional taps.
        for (int j = 0; j < 3; ++j) {
            for (int i = 0; i < 3; ++i) {
                int2 xy = first + int2(i, j);
                float2 w = max(min(hi, float2(xy + 1)) - max(lo, float2(xy)), 0.0);
                sum += pic.read(min(uint2(xy), size - 1)) * w.x * w.y;
            }
        }
        return sum / (ratio.x * ratio.y);
    }

    struct Placement {
        float4 x, y, w, color, matteRect;
        float2 rasterSize;
        float opacity;
        uint solid, filter, matte, mode, preserve;
    };
    static float4 place(PhasmaVertex in, texture2d<float> picture, texture2d<float> matte,
                        sampler s, constant Placement &u) {
        float4 pt = float4(in.position.xy, 1.0, 0.0);
        float w = dot(u.w, pt);
        // The inverse homography's w is 1/forwardW. Clip before unprojecting.
        if (w <= 0.0 || w > 1e8) return 0.0;
        float2 uv = float2(dot(u.x, pt), dot(u.y, pt)) / w;
        // Differentiate the homography directly. Screen-space hardware derivatives may lack a
        // neighbor at a scissor or primitive edge.
        float2 dx = (float2(u.x.x, u.y.x) - uv * u.w.x) / w;
        float2 dy = (float2(u.x.y, u.y.y) - uv * u.w.y) / w;
        float2 footprint = max(abs(dx) + abs(dy), float2(1e-7));
        // Integrate the rectangular texture boundary over the output pixel. Exact for a
        // scale/translation; the derivative gives a one-pixel transition on rotated edges.
        float2 overlap = min(uv + footprint * 0.5, 1.0) - max(uv - footprint * 0.5, 0.0);
        float2 cover = saturate(overlap / footprint);
        if (cover.x <= 0.0 || cover.y <= 0.0) return 0.0;
        float4 c = u.color;
        if (!u.solid) {
            if (u.filter == 2) {
                float2 texels = u.rasterSize.x > 0.0 ? u.rasterSize : float2(picture.get_width(), picture.get_height());
                float2 reach = footprint * texels;
                if (max(reach.x, reach.y) > 1.5) {
                    // Integrate a bounded grid over the local projected pixel footprint.
                    uint nx = uint(clamp(ceil(length(dx * texels)), 1.0, 4.0));
                    uint ny = uint(clamp(ceil(length(dy * texels)), 1.0, 4.0));
                    c = 0.0;
                    for (uint i = 0; i < nx; i++)
                        for (uint j = 0; j < ny; j++)
                            c += sampleRaster(picture, s, uv + dx * ((float(i) + 0.5) / nx - 0.5)
                                                            + dy * ((float(j) + 0.5) / ny - 0.5), u.rasterSize);
                    c /= float(nx * ny);
                } else if (max(reach.x, reach.y) < 0.99) {
                    c = bicubic(picture, s, uv, u.rasterSize);
                } else {
                    c = sampleRaster(picture, s, uv, u.rasterSize);
                }
            } else {
                c = u.filter ? bicubic(picture, s, uv, u.rasterSize) : sampleRaster(picture, s, uv, u.rasterSize);
            }
        }
        float weight = 1.0;
        if (u.matte) {
            float2 xy = in.position.xy - u.matteRect.xy;
            float4 m = 0.0;
            if ((u.matte & 4) && all(xy >= 0.0) && all(xy < u.matteRect.zw))
                m = matte.read(uint2(xy));
            weight = (u.matte & 1) ? saturate(phasma_luma(m.rgb)) : m.a;
            if (u.matte & 2) weight = 1.0 - weight;
        }
        return c * (cover.x * cover.y * weight * u.opacity);
    }

    fragment float4 phasma_clip_rectangle(PhasmaVertex in [[stage_in]], texture2d<float> src [[texture(0)]],
        constant float4 &edges [[buffer(0)]]) {
        float2 pixel = floor(in.position.xy);
        float2 span = max(float2(0), min(pixel + 1.0, edges.zw) - max(pixel, edges.xy));
        // Match the precision of the vector mask used by the reference path.
        float coverage = float(half(span.x * span.y));
        return src.read(uint2(pixel)) * coverage;
    }
    fragment float4 phasma_place_over(PhasmaVertex in [[stage_in]], texture2d<float> picture [[texture(0)]],
                                       texture2d<float> matte [[texture(1)]], sampler s [[sampler(0)]],
                                       constant Placement &u [[buffer(0)]]) {
        return place(in, picture, matte, s, u);
    }
    fragment float4 phasma_place_blend(PhasmaVertex in [[stage_in]], texture2d<float> picture [[texture(0)]],
                                        texture2d<float> matte [[texture(1)]], texture2d<float> backdrop [[texture(2)]],
                                        sampler s [[sampler(0)]], constant Placement &u [[buffer(0)]]) {
        float4 b = backdrop.read(uint2(in.position.xy));
        float4 c = place(in, picture, matte, s, u);
        if (u.preserve && u.mode < 26) {
            // Porter–Duff source-atop with the chosen blend function.
            if (b.a <= 0.0 || c.a <= 0.0) return b;
            float3 f = blend(b.rgb / b.a, c.rgb / c.a, u.mode);
            return float4(b.rgb * (1.0 - c.a) + f * (b.a * c.a), b.a);
        }
        return over(b, c, u.mode);
    }
    fragment float4 phasma_adjustment(PhasmaVertex in [[stage_in]], texture2d<float> picture [[texture(0)]],
                                      texture2d<float> matte [[texture(1)]], texture2d<float> backdrop [[texture(2)]],
                                      texture2d<float> filtered [[texture(3)]], sampler s [[sampler(0)]],
                                      constant Placement &u [[buffer(0)]],
                                      constant int2 &padding [[buffer(1)]]) {
        uint2 p = uint2(in.position.xy);
        float4 b = backdrop.read(p);
        float weight = place(in, picture, matte, s, u).a;
        if (u.preserve) weight *= b.a;
        float4 f = filtered.read(p + uint2(padding));
        if (u.mode && u.mode < 26 && b.a > 0.0 && f.a > 0.0)
            f.rgb = blend(b.rgb / b.a, f.rgb / f.a, u.mode) * f.a;
        return mix(b, f, weight);
    }
    fragment float4 phasma_transfer(PhasmaVertex in [[stage_in]], texture2d<float> picture [[texture(0)]],
                                     constant uint &toLinear [[buffer(0)]]) {
        float4 c = phasma_unpremultiply(picture.read(uint2(in.position.xy)));
        c.rgb = toLinear ? phasma_to_linear(c.rgb) : phasma_from_linear(c.rgb);
        return phasma_premultiply(c);
    }
    struct Delivery {
        float4 background;
        float4 region;
        uint dither, linear;
    };
    fragment float4 phasma_deliver(PhasmaVertex in [[stage_in]], texture2d<float> picture [[texture(0)]],
                                   constant Delivery &u [[buffer(0)]]) {
        bool inside = all(in.position.xy >= u.region.xy) && all(in.position.xy < u.region.zw);
        float4 c = inside ? picture.read(uint2(in.position.xy)) : float4(0.0);
        c += u.background * (1.0 - c.a);
        if (u.linear) {
            c = phasma_unpremultiply(c);
            c.rgb = phasma_from_linear(c.rgb);
            c = phasma_premultiply(c);
        }
        if (!inside) return c;
        return u.dither ? quantize(c, in.position.xy) : c;
    }
    fragment float4 phasma_weighted(PhasmaVertex in [[stage_in]], texture2d<float> picture [[texture(0)]],
                                    constant float &weight [[buffer(0)]]) {
        return picture.read(uint2(in.position.xy)) * weight;
    }
    fragment float4 phasma_insert(PhasmaVertex in [[stage_in]], texture2d<float> input [[texture(0)]],
                                  sampler s [[sampler(0)]], constant float4 &rect [[buffer(0)]]) {
        float2 uv = (in.position.xy - rect.xy) / rect.zw;
        if (any(uv < 0.0) || any(uv >= 1.0)) return 0.0;
        return input.sample(s, uv);
    }

    """
}
