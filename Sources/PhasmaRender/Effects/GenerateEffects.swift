import PhasmaCore

enum GenerateEffects {
    private static let category = "Generate"
    private static let red = RGBAColor(red: 1, green: 0.15, blue: 0.1)
    private static let green = RGBAColor(red: 0.2, green: 1, blue: 0.45)
    private static let blue = RGBAColor(red: 0.13, green: 0.45, blue: 1)
    private static let yellow = RGBAColor(red: 1, green: 0.82, blue: 0.15)

    static let all: [FragmentEffect] = [
        .init("generate.gradientRamp", "Gradient Ramp", category, [
            .point("start", "Start Of Ramp", 160, 40), .color("startColor", "Start Color", default: .black),
            .point("end", "End Of Ramp", 160, 240), .color("endColor", "End Color", default: .white),
            .mode("shape", "Ramp Shape", ["Linear Ramp", "Radial Ramp"]), .pct("scatter", "Ramp Scatter", 0),
        ], body: """
        float2 d = (p_end-p_start)*span;
        float2 p = (uv-p_start)*span;
        float t = p_shape == 0 ? dot(p,d)/max(dot(d,d),0.00001) : length(p)/max(length(d),0.00001);
        float jitter = (fx_random(int2(floor(xy)), 97U)-0.5)*p_scatter*0.035;
        result = fx_color(mix(p_startColor, p_endColor, saturate(t+jitter)), original.a);
        """),
        .init("generate.fourColorGradient", "4-Color Gradient", category, [
            .point("point1", "Point 1", 48, 42), .color("color1", "Color 1", default: red),
            .point("point2", "Point 2", 272, 42), .color("color2", "Color 2", default: green),
            .point("point3", "Point 3", 48, 198), .color("color3", "Color 3", default: blue),
            .point("point4", "Point 4", 272, 198), .color("color4", "Color 4", default: yellow),
            .pct("smoothness", "Blend", 50),
        ], body: """
        float2 p = uv * span;
        float4 x = fma(-float4(p_point1.x, p_point2.x, p_point3.x, p_point4.x), span.x, p.x);
        float4 y = fma(-float4(p_point1.y, p_point2.y, p_point3.y, p_point4.y), span.y, p.y);
        float4 squared = max(fma(x, x, y * y), 0.0001);
        float nearest = min(min(squared.x, squared.y), min(squared.z, squared.w));
        half4 relative = half4(nearest * fast::divide(float4(1.0), squared));
        half4 w = fma(relative * relative * relative - relative, half(p_smoothness), relative);
        half normalizer = half(fast::divide(1.0, float(w.x + w.y + w.z + w.w)));
        half4 sum = fma(w.x, half4(p_color1), fma(w.y, half4(p_color2), fma(w.z, half4(p_color3), w.w * half4(p_color4))));
        result = fx_color(float4(sum * normalizer), original.a);
        """),
        .init("generate.grid", "Grid", category, [
            .point("anchor", "Anchor"), .px("width", "Width", 40, 1...1024), .px("height", "Height", 40, 1...1024),
            .px("border", "Border", 2, 0...200), .color("color", "Color", default: .white), .pct("opacity", "Opacity"),
        ], identity: { $0.bounded("opacity",$1) == 0 || $0.bounded("border",$1) == 0 }, body: """
        float2 cell = float2(p_width,p_height);
        float2 d = abs(fract((uv-p_anchor)*span/cell+0.5)-0.5)*cell;
        float line = 1.0-fx_ramp(-pixel*0.5,pixel*0.5,min(d.x,d.y)-p_border*0.5);
        result = fx_over(fx_color(p_color,line*original.a*p_opacity),original);
        """),
        .init("generate.checkerboard", "Checkerboard", category, [
            .point("anchor", "Anchor"), .px("width", "Width", 32, 1...1024), .px("height", "Height", 32, 1...1024),
            .color("light", "Light Color", default: .white), .color("dark", "Dark Color", default: .black), .pct("opacity", "Opacity"),
        ], identity: { $0.bounded("opacity",$1) == 0 }, body: """
        float2 cell = float2(p_width,p_height);
        float2 q = (uv-p_anchor)*span/cell;
        float2 d = (0.5-abs(fract(q)-0.5))*cell;
        int2 index = int2(floor(q));
        float weight = 0.5+0.5*float(1-2*((index.x+index.y)&1))*saturate(2*d.x/pixel)*saturate(2*d.y/pixel);
        result = mix(original,fx_color(mix(p_dark,p_light,weight),original.a),p_opacity);
        """),
        shape(circle: true),
        shape(circle: false),
        .init("generate.lensFlare", "Lens Flare", category, [
            .point("center", "Flare Center", 128, 70), .pct("brightness", "Flare Brightness", 100, 0...300),
            .mode("type", "Lens Type", ["50–300mm Zoom", "35mm Prime", "105mm Prime"]),
        ], identity: { $0.bounded("brightness",$1) == 0 }, body: """
        float2 d = (uv-p_center)*span;
        float size = max(1.0,min(span.x,span.y));
        float r = length(d)/size;
        float2 axis = (0.5-p_center)*span;
        float bloom = exp(-r*r*400.0) + 0.18*exp(-r*r*25.0);
        float streak = 0.1*exp(-abs(d.y)/max(size*0.006,1.0)-abs(d.x)/(size*0.32));
        float3 flare = (bloom+streak)*float3(1.0,0.88,0.65);
        for (int i=0; i<4; ++i) {
            float f = float(i);
            float ghost = length(d-axis*(0.45+f*0.46))/size;
            float radius = (0.035+f*0.022)*(1.0+0.22*float(p_type));
            float ring = 0.13*exp(-pow((ghost-radius)/0.008,2.0)) + 0.06*(1.0-smoothstep(radius,radius+0.01,ghost));
            flare += ring*(i&1 ? float3(0.3,0.8,0.6) : float3(1,0.35,0.25));
        }
        result.rgb += flare*p_brightness*original.a;
        """),
        .init("generate.fractalNoise", "Fractal Noise", category, [
            .mode("type", "Fractal Type", ["Basic", "Turbulent", "Ridged", "Dynamic"]),
            .pct("contrast", "Contrast", 100, 0...400), .pct("brightness", "Brightness", 0, -100...100),
            .point("offset", "Offset Turbulence", group: "Transform"),
            .px("scale", "Scale", 86, 1...2048, group: "Transform"), .angle("rotation", "Rotation"),
            .fx("complexity", "Complexity", 5, 1...8), .pct("subInfluence", "Sub Influence", 55),
            .pct("subScale", "Sub Scaling", 50, 15...90),
            .angle("evolution", "Evolution"), .flag("cycle", "Cycle Evolution", false),
            .fx("cycleRevolutions", "Cycle Revolutions", 1, 1...32), .fx("seed", "Random Seed", 0, 0...65535),
            .flag("animate", "Advance With Layer Time", false),
        ], usesTime: true, body: """
        float2 q = fx_rotate((uv-p_offset)*span,-p_rotation)/p_scale;
        float evolution = p_evolution/(2.0*fx_pi) + (p_animate ? u.clock.y : 0.0);
        int base = int(floor(evolution)), next = base+1, period = int(round(p_cycleRevolutions));
        if (p_cycle) { base = (base%period+period)%period; next = (base+1)%period; }
        uint a = fx_hash(uint(base)^uint(p_seed)), b = fx_hash(uint(next)^uint(p_seed));
        float phase = smoothstep(0.0,1.0,fract(evolution));
        float value = 0, weight = 0, amplitude = 1, scale = p_scale;
        int octaves = int(ceil(p_complexity));
        for (int i=0; i<octaves; ++i) {
            float w = amplitude*saturate(p_complexity-float(i))*smoothstep(pixel,pixel*3.0,scale);
            if (w <= 0) break;
            uint salt = uint(i)*91771U;
            float n = mix(fx_noise(q,a+salt),fx_noise(q,b+salt),phase);
            if (p_type == 1) n = abs(2*n-1);
            if (p_type == 2) n = 1.0-abs(2*n-1);
            if (p_type == 3) q += (n-0.5)*1.3;
            value += w*n; weight += w;
            q = q/p_subScale+17.17; scale *= p_subScale; amplitude *= p_subInfluence;
        }
        float tone = saturate((weight > 0 ? value/weight : 0.5)*p_contrast+0.5*(1.0-p_contrast)+p_brightness);
        result = float4(float3(tone*original.a),original.a);
        """),
        .init("generate.cellPattern", "Cell Pattern", category, [
            .point("offset", "Offset"), .px("size", "Size", 44, 2...1024), .fx("seed", "Random Seed", 0, 0...65535),
            .mode("pattern", "Cell Pattern", ["Crystals", "Plates", "Bubbles"]),
            .pct("contrast", "Contrast", 100, 0...400),
        ], body: """
        // Worley, A Cellular Texture Basis Function (SIGGRAPH 1996), nearest two feature points.
        float2 q = (uv-p_offset)*span/p_size;
        int2 cell = int2(floor(q));
        float closest = 10.0, next = 10.0, tone = 0;
        for (int j=-2; j<=2; ++j) for (int i=-2; i<=2; ++i) {
            int2 neighbor = cell+int2(i,j);
            uint seed = uint(p_seed);
            float2 feature = float2(neighbor)+0.1+0.8*float2(fx_random(neighbor,seed),fx_random(neighbor,seed+293U));
            float2 delta = q-feature;
            float d = dot(delta,delta);
            if (d < closest) { next=closest; closest=d; tone=fx_random(neighbor,seed+1039U); }
            else { next=min(next,d); }
        }
        float v = p_pattern == 0 ? sqrt(next)-sqrt(closest) : (p_pattern == 1 ? tone : 1.0-sqrt(closest));
        result = float4(float3(saturate((v-0.5)*p_contrast+0.5)*original.a),original.a);
        """),
        .init("generate.beam", "Beam", category, [
            .point("start", "Starting Point", 36, 40), .point("end", "Ending Point", 270, 174),
            .px("width", "Thickness", 8, 0...256), .pct("softness", "Softness", 50),
            .color("inside", "Inside Color", default: .white), .color("outside", "Outside Color", default: blue),
            .pct("length", "Length"), .pct("time", "Time", 50),
        ], identity: { $0.bounded("width",$1) == 0 || $0.bounded("length",$1) == 0 },
            boundsExpansion: { e,p,bounds in
                let a = e.vec2("start",in:p), b = e.vec2("end",in:p)
                let r = e.bounded("width",p)/2 + 2
                return paddingOutside(bounds,points:[Vec2(min(a.x,b.x)-r,min(a.y,b.y)-r),
                                                    Vec2(max(a.x,b.x)+r,max(a.y,b.y)+r)])
            }, body: """
        float2 d = (p_end-p_start)*span;
        float2 q = (uv-p_start)*span;
        float mid = mix(-0.5*p_length,1.0+0.5*p_length,p_time);
        float lo = saturate(mid-0.5*p_length), hi = saturate(mid+0.5*p_length);
        float t = clamp(dot(q,d)/max(dot(d,d),0.00001),lo,hi);
        float dist = length(q-t*d);
        float radius = p_width*0.5;
        float coverage = (1.0-fx_ramp(radius*(1.0-p_softness)-pixel*0.5,radius+pixel*0.5,dist))*step(0.00001,hi-lo);
        result = fx_over(fx_color(mix(p_inside,p_outside,saturate(dist/max(radius,0.001))),coverage),original);
        """),
    ]

    private static func shape(circle: Bool) -> FragmentEffect {
        let radii: [PropertySpec] = circle ? [.px("radius", "Radius", 52)]
            : [.px("width", "Width", 138), .px("height", "Height", 86)]
        let axes = circle ? "float2(p_radius)" : "0.5*float2(p_width,p_height)"
        return FragmentEffect(circle ? "generate.circle" : "generate.ellipse", circle ? "Circle" : "Ellipse", category,
            [.point("center", "Center", 160, 120)] + radii + [.px("feather", "Feather", 0, 0...300),
             .color("color", "Color", default: .white), .pct("opacity", "Opacity"), .flag("composite", "Composite On Original", true)],
            identity: { $0.bounded("opacity",$1) == 0 && $0.bool("composite",in:$1) },
            boundsExpansion: { e,p,bounds in
                let center = e.vec2("center",in:p)
                let softness = max(2,e.bounded("feather",p)/2)
                let rx = (circle ? e.bounded("radius",p) : e.bounded("width",p)/2)+softness
                let ry = (circle ? e.bounded("radius",p) : e.bounded("height",p)/2)+softness
                return paddingOutside(bounds,points:[center-Vec2(rx,ry),center+Vec2(rx,ry)])
            }, body: """
            float2 axes = \(axes);
            float2 d = (uv-p_center)*span;
            float2 axis = max(axes,0.001);
            float q = length(d/axis);
            float gradient = max(length(d/(axis*axis))/max(q,0.001),0.00001);
            float distance = (q-1.0)/gradient;
            float edge = max(pixel*0.5,p_feather*0.5);
            float fill = 1.0-fx_ramp(-edge,edge,distance);
            float4 front = fx_color(p_color,fill*p_opacity*step(0.001,min(axes.x,axes.y)));
            result = p_composite ? fx_over(front,original) : front;
            """)
    }
}
