import PhasmaCore

enum TransitionEffects {
    private static let category = "Transition"
    private static let completion = PropertySpec.pct("completion", "Transition Completion", 0)
    private static let feather = PropertySpec.px("feather", "Feather", 0, 0...1000)
    static let gradient = MapFragmentEffect(effect: FragmentEffect("transition.gradientWipe", "Gradient Wipe", category, [
        .layer("gradient", "Gradient Layer"), completion, .pct("softness", "Transition Softness", 10),
        .flag("invert", "Invert Gradient", false),
    ], identity: { $0.bounded("completion",$1) == 0 }, body: """
    float4 gradient = map.sample(s,uv);
    float l = saturate(phasma_luma(phasma_unpremultiply(gradient).rgb));
    if (p_invert) l = 1.0-l;
    float edge = mix(-p_softness,1.0+p_softness,p_completion);
    result = original * ((1.0-step(1.0,p_completion))*fx_ramp(edge-p_softness,edge+p_softness,l));
    """), inputParameterID: "gradient")

    static let all: [FragmentEffect] = [
        wipe("linearWipe","Linear Wipe",[.angle("angle", "Wipe Angle", 90), feather], body: """
            float2 axis = float2(sin(p_angle),-cos(p_angle));
            float2 content = (u.bounds.zw-u.bounds.xy)*span;
            float2 center = 0.5*(u.bounds.xy+u.bounds.zw);
            float halfWidth = dot(abs(axis),content)*0.5;
            float width = max(pixel*0.5,p_feather*0.5);
            float edge = mix(-halfWidth-width,halfWidth+width,p_completion);
            float d = dot((uv-center)*span,axis);
            coverage = fx_ramp(edge-width,edge+width,d);
            """),
        wipe("radialWipe","Radial Wipe",[
            .point("center", "Wipe Center", 160, 120), .angle("start", "Start Angle"),
            .mode("direction", "Wipe", ["Clockwise", "Counterclockwise", "Both"]), feather,
        ], body: """
            float2 d = (uv-p_center)*span;
            float a = fract((atan2(d.x,-d.y)-p_start)/(2*fx_pi));
            if (p_direction == 1) a = fract(1.0-a);
            if (p_direction == 2) a = 2.0*min(a,1.0-a);
            float soft = clamp(max(p_feather,pixel)/(2.0*fx_pi*max(length(d),pixel)),0.00001,0.5);
            coverage = fx_ramp(p_completion-soft,p_completion+soft,a);
            """),
        wipe("irisWipe","Iris Wipe",[.point("center", "Iris Center", 160, 120),
            .fx("points", "Iris Points", 6, 3...32), .angle("rotation", "Rotation"), feather,
            .pct("roundness", "Roundness", 100),
        ], body: """
            float2 d = (uv-p_center)*span;
            float2 maxCorner = max(abs(p_center),abs(1.0-p_center))*span;
            float side = 2*fx_pi/round(p_points);
            float phase = (fract((atan2(d.y,d.x)-p_rotation)/side+0.5)-0.5)*side;
            float polygon = cos(phase)/cos(side*0.5);
            float factor = mix(polygon,1.0,p_roundness);
            float soft = max(pixel*0.5,p_feather*0.5);
            float radius = mix(-soft,length(maxCorner)/cos(side*0.5)+soft,1.0-p_completion);
            coverage = 1.0-fx_ramp(radius-soft,radius+soft,length(d)*factor);
            """),
        wipe("venetianBlinds","Venetian Blinds",[
            .angle("direction", "Direction", 90), .px("width", "Width", 28, 1...2048), feather,
        ], body: """
            float2 axis = float2(sin(p_direction),-cos(p_direction));
            float d = fract(dot(xy,axis)/p_width);
            float soft = min(0.5,max(pixel,p_feather)*0.5/p_width);
            coverage = fx_ramp(p_completion-soft,p_completion+soft,d);
            """),
        wipe("blockDissolve","Block Dissolve",[
            .px("width", "Block Width", 16, 1...512), .px("height", "Block Height", 16, 1...512),
            .fx("seed", "Random Seed", 0, 0...65535), .pct("softness", "Block Softness", 0),
        ], body: """
            int2 block = int2(floor(xy/float2(p_width,p_height)));
            float rank = fx_random(block,uint(p_seed));
            float progress = mix(-p_softness,1.0+p_softness,p_completion);
            coverage = fx_ramp(progress-p_softness,progress+p_softness,rank);
            """),
    ]

    private static func wipe(_ id: String, _ name: String, _ params: [PropertySpec], body: String) -> FragmentEffect {
        FragmentEffect("transition."+id,name,category,[completion]+params,
                       identity: { $0.bounded("completion",$1) == 0 }, body: """
        float coverage = 0.0;
        if (p_completion < 1.0) {
            \(body)
        }
        result = original*coverage;
        """)
    }
}

enum NoiseEffects {
    private static let category = "Noise & Grain"
    static let all: [FragmentEffect] = [
        .init("noise.noise", "Noise", category, [
            .pct("amount", "Amount Of Noise", 12), .flag("color", "Use Color Noise", true), .flag("clip", "Clip Result Values", false),
            .px("size", "Noise Size", 1, 0.25...64), .fx("seed", "Random Seed", 0, 0...65535),
        ], usesTime: true, identity: { $0.bounded("amount",$1) == 0 }, body: """
        uint seed = fx_hash(u.tickBits.x ^ fx_hash(u.tickBits.y) ^ uint(p_seed));
        int2 cell = int2(floor(xy/p_size));
        float r = fx_random(cell,seed);
        float3 n = p_color ? float3(r,fx_random(cell,seed+13U),fx_random(cell,seed+227U)) : float3(r);
        float4 q = phasma_unpremultiply(original);
        q.rgb += (2.0*n-1.0)*p_amount*min(1.0,p_size/pixel);
        if (p_clip) q.rgb = saturate(q.rgb);
        result = phasma_premultiply(q);
        """),
        .init("noise.addGrain", "Add Grain", category, [
            .pct("intensity", "Intensity", 26, 0...200), .px("size", "Size", 1.6, 0.25...32), .pct("color", "Color", 35),
            .pct("shadows", "Shadows", 90), .pct("midtones", "Midtones", 100), .pct("highlights", "Highlights", 40),
            .fx("seed", "Random Seed", 0, 0...65535),
        ], usesTime: true, identity: { $0.bounded("intensity",$1) == 0 }, body: """
        uint seed = fx_hash(u.tickBits.x ^ fx_hash(u.tickBits.y) ^ uint(p_seed));
        float2 q = xy/p_size;
        float grain = fx_noise(q,seed)+fx_noise(q*1.47,seed+89U)-1.0;
        float3 chroma = float3(fx_noise(q,seed+47U),fx_noise(q,seed+127U),fx_noise(q,seed+929U))-0.5;
        float l = saturate(phasma_luma(phasma_unpremultiply(original).rgb));
        float tone = l < 0.5 ? mix(p_shadows,p_midtones,l*2.0) : mix(p_midtones,p_highlights,l*2.0-1.0);
        result.rgb += original.a*mix(float3(grain),chroma,p_color)*p_intensity*tone*min(1.0,p_size/pixel);
        """),
        median(dust: false),
        median(dust: true),
    ]

    private static func median(dust: Bool) -> FragmentEffect {
        let threshold: [PropertySpec] = dust ? [.pct("threshold", "Threshold", 8)] : []
        let apply = dust ? """
            float delta = abs(phasma_luma(phasma_unpremultiply(filtered).rgb) -
                              phasma_luma(phasma_unpremultiply(original).rgb));
            result = mix(original,filtered,step(p_threshold+0.00001,delta));
            """ : "result = filtered;"
        return FragmentEffect(dust ? "noise.dustScratches" : "noise.median", dust ? "Dust & Scratches" : "Median",
            category, [.px("radius", "Radius", 1, 0...32)] + threshold,
            identity: { $0.bounded("radius",$1) == 0 }, body: """
            // Rank all texels in the square window by their premultiplied luma. The
            // row-major order breaks equal-rank ties. Use insertion for the 3×3 case.
            int r = clamp(int(round(p_radius / pixel)), 1, 64);
            int2 center = int2(in.position.xy), last = int2(dimensions) - 1;
            float4 chosen = original;
            if (r == 1) {
                float4 samples[9];
                half scores[9];
                int n = 0;
                for (int y = -1; y <= 1; ++y) for (int x = -1; x <= 1; ++x) {
                    float4 q = src.read(uint2(clamp(center + int2(x,y), int2(0), last)));
                    half l = half(phasma_luma(q.rgb) + 0.00001 * q.a);
                    int i = n;
                    while (i > 0 && l < scores[i-1]) {
                        scores[i] = scores[i-1]; samples[i] = samples[i-1]; --i;
                    }
                    samples[i] = q; scores[i] = l; ++n;
                }
                chosen = samples[4];
            } else {
                // Radix selection over the sortable half-float luma code, using sixteen
                // counters per pass regardless of window size. No neighboring texel is skipped.
                uint side = uint(2 * r + 1), rank = (side * side) / 2;
                uint prefix = 0, mask = 0;
                for (int shift = 12; shift >= 0; shift -= 4) {
                    uint bins[16] = {0};
                    for (int y = -r; y <= r; ++y) for (int x = -r; x <= r; ++x) {
                        float4 q = src.read(uint2(clamp(center + int2(x,y), int2(0), last)));
                        ushort bits = as_type<ushort>(half(phasma_luma(q.rgb) + 0.00001 * q.a));
                        uint code = (bits & 0x8000) ? uint(bits ^ 0xffff) : uint(bits ^ 0x8000);
                        if ((code & mask) == prefix) ++bins[(code >> shift) & 15];
                    }
                    uint bucket = 0;
                    while (bucket < 15 && rank >= bins[bucket]) rank -= bins[bucket++];
                    mask |= 15u << shift;
                    prefix |= bucket << shift;
                }
                bool found = false;
                for (int y = -r; y <= r && !found; ++y) for (int x = -r; x <= r; ++x) {
                    float4 q = src.read(uint2(clamp(center + int2(x,y), int2(0), last)));
                    ushort bits = as_type<ushort>(half(phasma_luma(q.rgb) + 0.00001 * q.a));
                    uint code = (bits & 0x8000) ? uint(bits ^ 0xffff) : uint(bits ^ 0x8000);
                    if (code == prefix && rank-- == 0) { chosen = q; found = true; break; }
                }
            }
            float4 filtered = mix(original, chosen, min(1.0, p_radius / pixel));
            \(apply)
            """)
    }
}
