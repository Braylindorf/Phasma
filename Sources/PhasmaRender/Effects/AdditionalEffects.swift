import Foundation
import PhasmaCore

enum AdditionalEffects {
    static let maps: [MapFragmentEffect] = [
        variableBlur(lens: false), variableBlur(lens: true),
        MapFragmentEffect(effect: FragmentEffect("stylize.texturize", "Texturize", "Stylize", [
            .layer("texture", "Texture Layer"),
            .px("depth", "Texture Depth", 2, 0...50), .angle("direction", "Light Direction", 135),
            .pct("amount", "Texture Contrast", 70),
        ], identity: { $0.bounded("depth",$1) == 0 || $0.bounded("amount",$1) == 0 }, body: """
        float2 d = float2(sin(p_direction),-cos(p_direction))*p_depth/span;
        float a = phasma_luma(phasma_unpremultiply(map.sample(s,uv-d)).rgb);
        float b = phasma_luma(phasma_unpremultiply(map.sample(s,uv+d)).rgb);
        result.rgb *= exp2((a-b)*p_amount*2.0);
        """), inputParameterID: "texture"),
    ]

    static let all: [FragmentEffect] = [
        .init("blur.smart", "Smart Blur", "Blur & Sharpen", [
            .px("radius", "Radius", 6, 0...80), .pct("threshold", "Threshold", 16),
        ], identity: { $0.bounded("radius",$1) == 0 || $0.bounded("threshold",$1) == 0 }, body: """
        float4 center = phasma_unpremultiply(original);
        float4 total = center;
        float weights = 1;
        for (int j=-2; j<=2; ++j) for (int i=-2; i<=2; ++i) {
            if (i==0 && j==0) continue;
            float2 d = float2(i,j)*0.5;
            float4 q = phasma_unpremultiply(src.sample(s,uv+d*p_radius/span));
            float delta = distance(q.rgb,center.rgb)*0.577350269;
            float w = exp(-1.2*dot(d,d))*(1.0-fx_ramp(p_threshold*0.75,p_threshold,delta))*q.a;
            total.rgb += q.rgb*w; weights += w;
        }
        result.rgb = original.a*total.rgb/weights;
        """),
        .init("color.selectiveColor", "Selective Color", "Color Correction", [
            .mode("colors", "Colors", ["Reds", "Yellows", "Greens", "Cyans", "Blues", "Magentas", "Whites", "Neutrals", "Blacks"]),
            .pct("cyan", "Cyan", 0, -100...100), .pct("magenta", "Magenta", 0, -100...100),
            .pct("yellow", "Yellow", 0, -100...100), .pct("black", "Black", 0, -100...100),
            .mode("method", "Method", ["Relative", "Absolute"]),
        ], identity: { e,p in ["cyan","magenta","yellow","black"].allSatisfy { e.bounded($0,p) == 0 } }, body: """
        float3 c = phasma_unpremultiply(original).rgb;
        float l = saturate(phasma_luma(c));
        float3 v = c-min(c.r,min(c.g,c.b));
        float3 exclusive = max(v-max(v.gbr,v.brg),0.0);
        float weights[9] = {exclusive.r,min(v.r,v.g),exclusive.g,min(v.g,v.b),exclusive.b,min(v.b,v.r),
                            smoothstep(0.5,1.0,l),1.0-abs(2.0*l-1.0),1.0-smoothstep(0.0,0.5,l)};
        float3 shift = (float3(p_cyan,p_magenta,p_yellow)+p_black)*saturate(weights[p_colors]);
        float3 factor = p_method == 0 ? max(1.0-c,0.0) : float3(1);
        result.rgb = (c-shift*factor)*original.a;
        """),
        .init("distort.warp", "Warp", "Distort", [
            .mode("style", "Warp Style", ["Arc", "Bulge", "Flag", "Wave"]),
            .mode("axis", "Axis", ["Horizontal", "Vertical"]), .pct("bend", "Bend", 40, -100...100),
        ], identity: { $0.bounded("bend",$1) == 0 }, body: """
        float2 q = p_axis == 0 ? uv : uv.yx;
        float x = q.x*2.0-1.0;
        if (p_style == 1) q.y = (q.y-0.5)/(1.0+0.7*p_bend*(1.0-x*x))+0.5;
        else {
            float t = p_style == 0 ? x*x : (p_style == 2 ? sin(fx_pi*x)*(0.5+0.5*x) : sin(2.0*fx_pi*x));
            q.y -= 0.25*p_bend*t;
        }
        result = src.sample(fx_zero,p_axis == 0 ? q : q.yx);
        """),
        .init("blur.radialFast", "Radial Fast Blur", "Blur & Sharpen", [
            .point("center", "Center", 160, 120), .pct("amount", "Amount", 20),
            .mode("zoom", "Zoom", ["Standard", "Brightest", "Darkest"]),
        ], identity: { $0.bounded("amount",$1) == 0 }, body: """
        float2 d = (p_center-uv)*p_amount/8.0;
        float4 total = original*9.0;
        float4 extreme = original;
        float luma = phasma_luma(original.rgb);
        for (int i=1; i<=8; ++i) {
            float4 q = src.sample(s,uv+d*float(i));
            total += q*float(9-i);
            float y = phasma_luma(q.rgb);
            if ((p_zoom == 1 && y > luma) || (p_zoom == 2 && y < luma)) { luma=y; extreme=q; }
        }
        result = p_zoom == 0 ? total/45.0 : extreme;
        """),
        .init("generate.lightSweep", "Light Sweep", "Generate", [
            .point("center", "Center", 160, 120), .angle("angle", "Direction", 35),
            .px("width", "Width", 40, 0...500), .pct("intensity", "Sweep Intensity", 100, 0...400),
            .color("color", "Light Color", default:.white), .mode("shape", "Shape", ["Smooth", "Sharp"]),
        ], identity: { $0.bounded("width",$1) == 0 || $0.bounded("intensity",$1) == 0 }, body: """
        float2 n = float2(cos(p_angle),sin(p_angle));
        float d = abs(dot((uv-p_center)*span,n))/max(p_width,0.001);
        float peak = p_shape == 0 ? exp(-6.0*d*d) : max(0.0,1.0-d);
        result.rgb += original.a*p_color.rgb*(p_color.a*p_intensity*peak);
        """),
        .init("generate.lightRays", "Light Rays", "Generate", [
            .point("center", "Center", 100, 84), .pct("length", "Ray Length", 68), .pct("intensity", "Intensity", 80, 0...300),
            .pct("threshold", "Threshold", 60), .color("color", "Color", default:.white),
        ], identity: { $0.bounded("length",$1) == 0 || $0.bounded("intensity",$1) == 0 }, body: """
        float2 d = (p_center-uv)*(p_length/16.0);
        float3 accum = float3(0);
        float alpha = 0;
        for (int i=1; i<=16; ++i) {
            float4 q = src.sample(fx_zero,uv+d*float(i));
            float strength = smoothstep(p_threshold-0.025,p_threshold+0.025,phasma_luma(phasma_unpremultiply(q).rgb));
            float w = float(17-i)*strength/136.0;
            accum += q.rgb*w; alpha += q.a*w;
        }
        float gain = p_intensity*p_color.a;
        result = float4(original.rgb+accum*p_color.rgb*gain,original.a+(1.0-original.a)*saturate(alpha*gain));
        """),
        .init("stylize.cartoon", "Cartoon", "Stylize", [
            .px("detail", "Detail Radius", 2, 0...20), .fx("shading", "Shading Steps", 5, 2...24),
            .pct("edge", "Edge Threshold", 19), .pct("strength", "Edge Strength", 80),
            .mode("render", "Render", ["Fill & Edges", "Fill", "Edges"]),
        ], body: """
        float4 center = phasma_unpremultiply(original);
        float2 d = p_detail/span;
        float4 neigh[4] = {
            src.sample(s,uv+float2(d.x,0)), src.sample(s,uv-float2(d.x,0)),
            src.sample(s,uv+float2(0,d.y)), src.sample(s,uv-float2(0,d.y)) };
        float3 avg=center.rgb;
        float norm=1, edge=0;
        for (int i=0; i<4; ++i) {
            float3 c=phasma_unpremultiply(neigh[i]).rgb;
            float diff=distance(c,center.rgb)*0.577350269;
            float w=(1.0-smoothstep(0.06,0.28,diff))*neigh[i].a;
            avg+=w*c; norm+=w;
            edge=max(edge,diff*neigh[i].a);
        }
        float steps=round(p_shading)-1.0;
        float3 fill=round(avg/norm*steps)/steps;
        float ink = 1.0-p_strength*smoothstep(p_edge-0.025,p_edge+0.025,edge);
        float3 out = p_render == 2 ? float3(ink) : (p_render == 1 ? fill : fill*ink);
        result.rgb=out*original.a;
        """),
        .init("stylize.tiles", "Tiles", "Stylize", [
            .fx("columns", "Columns", 3, 1...24), .fx("rows", "Rows", 2, 1...24),
            .pct("offset", "Maximum Displacement", 12, 0...90), .fx("seed", "Random Seed", 0, 0...65535),
        ], identity: { e,p in e.bounded("columns",p) == 1 && e.bounded("rows",p) == 1 && e.bounded("offset",p) == 0 }, body: """
        float2 grid = round(float2(p_columns,p_rows));
        float2 q = uv*grid;
        int2 cell = int2(floor(q));
        uint seed = uint(p_seed);
        float2 offset = (2.0*float2(fx_random(cell,seed),fx_random(cell,seed+572U))-1.0)*p_offset;
        result = src.sample(fx_repeat,fract(q)+offset/grid);
        """),
    ]

    private static func variableBlur(lens: Bool) -> MapFragmentEffect {
        let common: [PropertySpec] = [.layer("map","Blur Layer"), .px("radius","Maximum Blur",15,0...120),
                                      .flag("invert","Invert Blur Map",false)]
        let iris: [PropertySpec] = lens ? [.fx("blades","Iris Blades",6,3...12), .angle("rotation","Iris Rotation")] : []
        let aperture = lens ? """
            float sector = 2.0*fx_pi/round(p_blades);
            float edge = cos(sector*0.5)/cos((fract(a/sector)-0.5)*sector);
            returnRadius *= edge;
            a += p_rotation;
            """ : ""
        let fragment = FragmentEffect(lens ? "blur.cameraLensMap" : "blur.compound", lens ? "Camera Lens Blur (Map)" : "Compound Blur",
            "Blur & Sharpen", common+iris,
            identity: { $0.bounded("radius",$1) == 0 }, expansion: { ceil($0.bounded("radius",$1))+1 }, body: """
            float extent = saturate(phasma_luma(phasma_unpremultiply(map.sample(s,uv)).rgb));
            if (p_invert) extent = 1.0-extent;
            float radius = extent*p_radius;
            if (radius > 0.01) {
                int count = clamp(int(ceil(radius*radius/(pixel*pixel)*2.0)),8,32);
                float4 sum = float4(0);
                for (int i=0; i<count; ++i) {
                    float a = float(i)*2.39996323;
                    float returnRadius = sqrt((float(i)+0.5)/float(count))*radius;
                    \(aperture)
                    sum += src.sample(fx_zero,uv+returnRadius*float2(cos(a),sin(a))/span);
                }
                result = sum/float(count);
            }
            """)
        return MapFragmentEffect(effect:fragment,inputParameterID:"map")
    }
}
