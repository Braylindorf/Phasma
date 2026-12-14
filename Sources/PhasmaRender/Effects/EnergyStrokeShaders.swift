enum EnergyStrokeShaders {
    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Segment { float4 a, b, lengths, contour; };
    struct Uniforms {
        float2 origin, viewport; float4 trim;
        float radius, amplitude, wavelength, phase;
        uint seed, kind, sequential;
    };
    struct Vertex {
        float4 position [[position]];
        float2 a [[flat]], b [[flat]], origin [[flat]], stations [[flat]];
        float4 taper [[flat]];
        float radius [[flat]];
    };

    // SplitMix64 lattice. Each octave wraps at the closed
    // contour's seam. Quintic interpolation keeps motion continuous through cell edges.
    static float value_at(long x, long y, ulong seed) {
        ulong n = (ulong(x) * 0x9e3779b97f4a7c15ul) ^ (ulong(y) * 0xd1b54a32d192ed03ul) ^ seed;
        n = (n ^ (n >> 30)) * 0xbf58476d1ce4e5b9ul;
        n = (n ^ (n >> 27)) * 0x94d049bb133111ebul;
        return float((n ^ (n >> 31)) >> 40) / 8388608.0 - 1.0;
    }

    static float fade(float x) { return x*x*x*(x*(x*6.0-15.0)+10.0); }

    static float displacement(float distance, float length, float4 contour, constant Uniforms &u) {
        bool closed = contour.w != 0.0;
        long period = closed ? long(clamp(floor(length / u.wavelength + 0.5), 1.0, 1e12)) : 0;
        float x = closed ? (distance == length ? 0.0 : (distance / length) * float(period))
                         : distance / u.wavelength;
        float y = u.phase;
        ulong seed = ulong(u.seed) ^ (ulong(contour.z) * 0x9e3779b97f4a7c15ul);
        uint count = u.kind == 0 ? 1 : (u.kind == 1 ? 4 : 3);
        float weight = 1.0, total = 0.0, sum = 0.0;
        for (uint i = 0; i < count; ++i) {
            long x0 = long(floor(x)), y0 = long(floor(y));
            long x1 = x0 + 1;
            if (period != 0) {
                if (x0 >= period) x0 -= period;
                if (x1 >= period) x1 -= period;
            }
            ulong octaveSeed = seed + ulong(i) * 0x9e3779b9ul;
            float fx = fade(fract(x)), fy = fade(fract(y));
            float lo = mix(value_at(x0, y0, octaveSeed), value_at(x1, y0, octaveSeed), fx);
            float hi = mix(value_at(x0, y0 + 1, octaveSeed), value_at(x1, y0 + 1, octaveSeed), fx);
            float noise = mix(lo, hi, fy);
            if (u.kind == 1) noise *= 0.72 + 0.28 * noise * noise;
            if (u.kind == 2) {
                float crest = 1.0 - abs(noise);
                noise = 2.0 * crest * crest - 1.0;
            }
            sum += weight * noise;
            total += weight;
            weight *= u.kind == 1 ? 0.6 : 0.5;
            x *= 2.0;
            y *= 2.0;
            period *= 2;
        }
        return u.amplitude * sum / total;
    }

    vertex Vertex energy_segment(uint vertexID [[vertex_id]], uint instance [[instance_id]],
                                 constant Uniforms &u [[buffer(0)]], const device Segment *segments [[buffer(1)]]) {
        Segment segment = segments[instance];
        float length = segment.lengths.z;
        float2 window = u.trim.xy;
        if (u.sequential != 0) window = (window - segment.contour.x) / segment.contour.y;
        window = clamp(window, 0.0, 1.0);
        bool ring = segment.contour.w != 0.0 && window.x == 0.0 && window.y >= 1.0;
        window *= length;
        float2 stations = segment.lengths.xy;
        float2 clipped = float2(max(stations.x, window.x), min(stations.y, window.y));
        Vertex out;
        if (clipped.y <= clipped.x) {
            out.position = float4(2.0, 2.0, 0.0, 1.0);
            return out;
        }

        float2 a = segment.a.xy + segment.a.zw * displacement(stations.x, length, segment.contour, u);
        float2 b = segment.b.xy + segment.b.zw * displacement(stations.y, length, segment.contour, u);
        float2 t = (clipped - stations.x) / (stations.y - stations.x);
        out.a = mix(a, b, t.x);
        out.b = mix(a, b, t.y);
        out.origin = u.origin;
        out.radius = u.radius;
        out.stations = clipped;
        out.taper = float4(window, ring ? float2(0.0) : u.trim.zw);

        // Rasterize only the capsule's tight bounds. Do the distance calculation in
        // centerline space, so rendering from any raster origin gives the same samples.
        float2 margin = float2(u.radius + 1.0);
        float2 lo = min(out.a, out.b) - margin - u.origin;
        float2 hi = max(out.a, out.b) + margin - u.origin;
        float2 corner = float2((vertexID & 1) ? hi.x : lo.x, (vertexID & 2) ? hi.y : lo.y);
        out.position = float4(corner / u.viewport * float2(2.0, -2.0) + float2(-1.0, 1.0), 0.0, 1.0);
        return out;
    }

    fragment float energy_capsule(Vertex in [[stage_in]]) {
        float2 p = float2(int2(in.position.xy)) + in.origin + 0.5;
        float2 direction = in.b - in.a;
        float t = saturate(dot(p - in.a, direction) / max(dot(direction, direction), 1e-12));
        float r = in.radius;
        if (any(in.taper.zw > 0.0)) {
            float fraction = (mix(in.stations.x, in.stations.y, t) - in.taper.x) / (in.taper.y - in.taper.x);
            if (in.taper.z > 0.0) r *= smoothstep(0.0, in.taper.z, fraction);
            if (in.taper.w > 0.0) r *= smoothstep(0.0, in.taper.w, 1.0 - fraction);
        }
        float d = length(p - mix(in.a, in.b, t));
        return saturate(0.5 + r - d) - saturate(0.5 - r - d);
    }
    """
}
