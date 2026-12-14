enum PathShaders {
    static let source = """

    struct Trapezoid { float4 sides; float2 height; };
    struct CoverageVertex {
        float4 position [[position]];
        float4 sides [[flat]];
        float2 height [[flat]];
        float2 offset [[flat]];
    };
    vertex CoverageVertex phasma_coverage_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                                  constant float2 &size [[buffer(0)]],
                                                  device const Trapezoid *spans [[buffer(1)]]) {
        Trapezoid span = spans[iid];
        float2 lower = floor(float2(min(span.sides.x, span.sides.y), span.height.x));
        float2 upper = ceil(float2(max(span.sides.z, span.sides.w), span.height.y));
        float2 p = mix(lower, upper, float2(vid & 1, vid >> 1));
        p = p / size * 2.0 - 1.0;
        return {float4(p.x, -p.y, 0.0, 1.0), span.sides, span.height, float2(0.0)};
    }

    struct AtlasSpan { float4 sides; float2 height; uint tile; };
    vertex CoverageVertex phasma_atlas_coverage_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
        constant float2 &size [[buffer(0)]], device const AtlasSpan *spans [[buffer(1)]],
        constant float4 *tiles [[buffer(2)]]) {
        AtlasSpan span = spans[iid];
        float4 tile = tiles[span.tile];
        float2 lower = clamp(floor(float2(min(span.sides.x, span.sides.y), span.height.x)), float2(0.0), tile.zw);
        float2 upper = clamp(ceil(float2(max(span.sides.z, span.sides.w), span.height.y)), float2(0.0), tile.zw);
        float2 p = (mix(lower, upper, float2(vid & 1, vid >> 1)) + tile.xy) / size * 2.0 - 1.0;
        return {float4(p.x, -p.y, 0.0, 1.0), span.sides, span.height, tile.xy};
    }
    vertex float4 phasma_atlas_clear_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
        constant float2 &size [[buffer(0)]], constant float4 *tiles [[buffer(1)]]) {
        float4 tile = tiles[iid];
        float2 p = (tile.xy + tile.zw * float2(vid & 1, vid >> 1)) / size * 2.0 - 1.0;
        return float4(p.x, -p.y, 0.0, 1.0);
    }

    // Mean of the positive part of a linear ramp: the trapezoid if both endpoints
    // are positive, the triangle bounded by its zero crossing if only one is.
    static float hinge(float a, float b) {
        if (a >= 0.0 && b >= 0.0) return (a + b) * 0.5;
        float hi = max(a,b);
        return hi <= 0.0 ? 0.0 : 0.5 * hi * (hi / abs(a - b));
    }
    static float integral(float2 edge, float x) {
        if (all(edge <= x)) return 0.0;
        if (all(edge >= x + 1.0)) return 1.0;
        return hinge(edge.x - x, edge.y - x) - hinge(edge.x - x - 1.0, edge.y - x - 1.0);
    }
    static float coverageInPixel(CoverageVertex in) {
        float2 p = floor(in.position.xy) - in.offset;
        float lo = max(p.y, in.height.x), hi = min(p.y + 1.0, in.height.y);
        float2 t = (float2(lo, hi) - in.height.x) / (in.height.y - in.height.x);
        float2 left = mix(in.sides.x, in.sides.y, t);
        float2 right = mix(in.sides.z, in.sides.w, t);
        return max(0.0, (hi - lo) * (integral(right, p.x) - integral(left, p.x)));
    }

    fragment float phasma_coverage(CoverageVertex in [[stage_in]]) {
        return coverageInPixel(in);
    }

    fragment float phasma_clear_coverage() { return 0.0; }

    struct AtlasQuad { float4 rect, color; int2 cell; };
    struct AtlasVertex {
        float4 position [[position]];
        float4 color [[flat]];
        int2 offset [[flat]];
    };
    vertex AtlasVertex phasma_atlas_quad(uint vid [[vertex_id]], uint iid [[instance_id]],
                                         constant float2 &size [[buffer(0)]],
                                         device const AtlasQuad *items [[buffer(1)]]) {
        AtlasQuad q = items[iid];
        float2 p = q.rect.xy + q.rect.zw * float2(vid & 1, vid >> 1);
        p = p / size * 2.0 - 1.0;
        return {float4(p.x, -p.y, 0.0, 1.0), q.color, q.cell - int2(q.rect.xy)};
    }
    fragment float4 phasma_atlas_ink(AtlasVertex in [[stage_in]], texture2d<float> atlas [[texture(0)]]) {
        float coverage = saturate(atlas.read(uint2(int2(in.position.xy) + in.offset)).r);
        return phasma_premultiply(in.color) * coverage;
    }

    struct Expansion { float distance; uint edges; };
    fragment float phasma_expand(PhasmaVertex in [[stage_in]], constant Expansion &u [[buffer(0)]],
                                  device const float4 *edges [[buffer(1)]]) {
        int winding = 0;
        float nearest = INFINITY;
        float2 p = in.position.xy;
        for (uint i = 0; i < u.edges; ++i) {
            float4 edge = edges[i];
            float2 a = edge.xy, b = edge.zw, d = b - a, q = p - a;
            float length2 = dot(d,d);
            if (length2 > 0.0) {
                float2 delta = q - d * clamp(dot(q,d) / length2, 0.0, 1.0);
                nearest = min(nearest, dot(delta,delta));
            }
            if ((a.y > p.y) != (b.y > p.y) && p.x < a.x + d.x * q.y / d.y) winding ^= 1;
        }
        float distance = (winding ? 1.0 : -1.0) * sqrt(nearest);
        return saturate(0.5 + distance + u.distance);
    }

    struct Feather { float2 axis; uint pairs; };
    fragment float phasma_feather(PhasmaVertex in [[stage_in]], texture2d<float> coverage [[texture(0)]],
                                   sampler s [[sampler(0)]], constant Feather &u [[buffer(0)]],
                                   device const float2 *taps [[buffer(1)]]) {
        float value = coverage.read(uint2(in.position.xy)).r * taps[0].y;
        for (uint i = 1; i < u.pairs; ++i) {
            float2 delta = u.axis * taps[i].x;
            value += taps[i].y * (coverage.sample(s, in.uv - delta).r + coverage.sample(s, in.uv + delta).r);
        }
        return value;
    }
    struct MaskCombine { int2 offset; uint mode, invert, first; float opacity; };
    fragment float phasma_combine_mask(PhasmaVertex in [[stage_in]], texture2d<float> previous [[texture(0)]],
                                        texture2d<float> next [[texture(1)]],
                                        constant MaskCombine &u [[buffer(0)]]) {
        uint2 p = uint2(in.position.xy);
        float c = saturate(next.read(p + uint2(u.offset)).r);
        c = (u.invert ? 1.0 - c : c) * u.opacity;
        float a = u.first ? float(u.mode == 2 || u.mode == 3 || u.mode == 5) : previous.read(p).r;
        switch (u.mode) {
            case 1: return a + c - a*c;
            case 2: return a*(1.0-c);
            case 3: return a*c;
            case 4: return max(a,c);
            case 5: return min(a,c);
            default: return a+c-2.0*a*c;
        }
    }
    fragment float4 phasma_apply_mask(PhasmaVertex in [[stage_in]], texture2d<float> picture [[texture(0)]],
                                      texture2d<float> coverage [[texture(1)]]) {
        uint2 p = uint2(in.position.xy);
        return picture.read(p) * coverage.read(p).r;
    }

    struct PaintUniforms {
        float4 grid, geometry, color, ellipse;
        uint count, kind, linear;
        float opacity;
    };
    struct RampStop { float4 color; float offset, midpoint; };
    fragment float4 phasma_paint_coverage(CoverageVertex in [[stage_in]],
                                          constant PaintUniforms &u [[buffer(0)]],
                                          device const RampStop *stops [[buffer(1)]]) {
        float4 color = u.color;
        if (u.kind && u.count) {
            float2 p = u.grid.xy + in.position.xy * u.grid.z - u.geometry.xy;
            float2 delta = u.geometry.zw;
            float t = u.kind == 1 ? dot(p, delta) / max(dot(delta, delta), 1e-8) : length(p) / max(delta.x, 1e-8);
            if (u.kind == 3) t = length(float2(dot(u.ellipse.xy, p), dot(u.ellipse.zw, p)));
            if (u.kind == 4) t = all(p == 0.0) ? 0.0 : INFINITY;
            uint i = 0;
            while (i + 1 < u.count && t >= stops[i + 1].offset) ++i;
            color = stops[i].color;
            if (i + 1 < u.count) {
                float t0 = stops[i].offset, t1 = stops[i + 1].offset;
                float f = saturate((t - t0) / max(t1 - t0, 1e-8));
                float m = clamp(stops[i].midpoint, 1e-6, 1.0 - 1e-6);
                float mixAmount = f < m ? f * 0.5 / m : 0.5 + (f - m) * 0.5 / (1.0 - m);
                color = mix(color, stops[i + 1].color, mixAmount);
            }
        }
        if (u.linear) color.rgb = phasma_to_linear(color.rgb);
        return phasma_premultiply(color) * (u.opacity * coverageInPixel(in));
    }
    """
}
