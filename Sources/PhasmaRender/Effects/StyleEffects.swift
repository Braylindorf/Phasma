import Foundation
import Metal
import PhasmaCore

struct HaloEffect: LayerEffect {
    enum Kind: Sendable { case glow, shadow, radialShadow }
    static let all = [Self(.glow), Self(.shadow), Self(.radialShadow)]

    let descriptor: EffectDescriptor
    let kind: Kind
    var prefersLinearInput: Bool { kind == .glow }

    private init(_ kind: Kind) {
        self.kind = kind
        switch kind {
        case .glow:
            descriptor = .init(id: "stylize.glow", name: "Glow", category: "Stylize", parameters: [
                .pct("threshold", "Glow Threshold", 60), .px("radius", "Glow Radius", 12, 0...200), .pct("intensity", "Glow Intensity", 100, 0...600),
                .mode("colors", "Glow Colors", ["Original Colors", "A & B Colors"]),
                .color("colorA", "Color A", default: .white, group: "Glow Colors"),
                .color("colorB", "Color B", default: RGBAColor(red: 1, green: 0.35, blue: 0.08), group: "Glow Colors"),
                .mode("composite", "Composite Original", ["On Top", "Behind", "None"]),
                .mode("operation", "Glow Operation", ["Add", "Screen", "Normal"]),
            ])
        case .shadow, .radialShadow:
            let radial = kind == .radialShadow
            let direction: PropertySpec = radial ? .point("light", "Light Source", 60, 50) : .angle("direction", "Direction", 135)
            descriptor = .init(id: radial ? "perspective.radialShadow" : "perspective.dropShadow",
                               name: radial ? "Radial Shadow" : "Drop Shadow", category: "Perspective", parameters: [
                .color("color", "Shadow Color", default: .black), .pct("opacity", "Opacity", 55),
                direction, .px("distance", radial ? "Projection Distance" : "Distance", 12, 0...500, slider: 0...100),
                .px("softness", "Softness", 5, 0...200, slider: 0...50), .flag("shadowOnly", "Shadow Only", false),
            ])
        }
    }

    func isIdentity(_ params: EffectValues) -> Bool {
        if kind == .glow { return bounded("intensity",params) == 0 && choice("composite",in:params) != 2 }
        return (bounded("opacity",params) == 0 || color("color",in:params).alpha == 0) && !bool("shadowOnly",in:params)
    }

    func expansion(_ params: EffectValues) -> Double {
        if isIdentity(params) { return 0 }
        if kind == .glow { return BlurKernel.expansion(radius: bounded("radius",params))+2 }
        return ceil(bounded("distance",params))+BlurKernel.expansion(radius: bounded("softness",params))+2
    }

    func render(_ input: any MTLTexture, params: EffectValues, in context: EffectContext) throws -> any MTLTexture {
        if isIdentity(params) { return input }
        if kind == .glow {
            let threshold = Float(bounded("threshold",params)/100)
            let domainThreshold = context.usesLinearInput ? WorkingColor.light(threshold) : threshold
            let colorA = vector("colorA", params), colorB = vector("colorB", params)
            let bright = try context.run(Self.pipeline("phasma_fx_glow_extract", context.device), inputs: [input], uniforms: domainThreshold)
            let blurred = try BlurKernel.apply(bright, radius: context.texels(bounded("radius",params)), in: context)
            return try context.run(Self.pipeline("phasma_fx_glow_combine", context.device), inputs: [input,blurred],
                uniforms: Glow(colorA: context.usesLinearInput ? WorkingColor.light(colorA) : colorA,
                               colorB: context.usesLinearInput ? WorkingColor.light(colorB) : colorB,
                               settings: SIMD4(Float(bounded("intensity",params)/100), Float(choice("colors",in:params)),
                                               Float(choice("composite",in:params)), Float(choice("operation",in:params)))))
        }
        let softness = context.texels(bounded("softness",params))
        let blur = try BlurKernel.apply(input, radius: softness, in: context)
        let angle = bounded("direction",params) * .pi / 180
        let shift = context.texels(bounded("distance",params))
        let size = SIMD2(Float(input.width), Float(input.height))
        let u = Shadow(color: vector("color",params),
                       offset: SIMD2(Float(sin(angle)),Float(-cos(angle)))*shift/size,
                       light: context.uv(for: vec2("light",in:params)), size: size, reach: shift,
                       opacity: Float(bounded("opacity",params)/100), radial: kind == .radialShadow ? 1 : 0,
                       only: bool("shadowOnly",in:params) ? 1 : 0)
        return try context.run(Self.pipeline("phasma_fx_shadow", context.device), inputs: [input,blur], uniforms: u)
    }

    private func vector(_ id: String, _ params: EffectValues) -> SIMD4<Float> {
        let p = color(id,in:params)
        return SIMD4(Float(p.red),Float(p.green),Float(p.blue),Float(p.alpha))
    }

    private struct Glow {
        var colorA: SIMD4<Float>
        var colorB: SIMD4<Float>
        var settings: SIMD4<Float>
    }

    private struct Shadow {
        var color: SIMD4<Float>
        var offset: SIMD2<Float>
        var light: SIMD2<Float>
        var size: SIMD2<Float>
        var reach: Float
        var opacity: Float
        var radial: Float
        var only: Float
    }

    static let fragments = ["phasma_fx_glow_extract", "phasma_fx_glow_combine", "phasma_fx_shadow"]
    static func pipeline(_ fragment: String, _ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.pipeline(fragment: fragment, source: shader)
    }

    private static let shader = """
    constexpr sampler halo_zero(address::clamp_to_zero, filter::linear);
    fragment float4 phasma_fx_glow_extract(PhasmaVertex in [[stage_in]], texture2d<float> src [[texture(0)]],
        sampler s [[sampler(0)]], constant float &threshold [[buffer(0)]]) {
        float4 c = src.sample(s,in.uv);
        float y = phasma_luma(phasma_unpremultiply(c).rgb);
        return c*smoothstep(threshold-0.025,threshold+0.025,y);
    }
    struct GlowUniforms { float4 colorA,colorB,settings; };
    fragment float4 phasma_fx_glow_combine(PhasmaVertex in [[stage_in]], texture2d<float> src [[texture(0)]],
        texture2d<float> glow [[texture(1)]], sampler s [[sampler(0)]], constant GlowUniforms &u [[buffer(0)]]) {
        float4 c = src.sample(s,in.uv), g = glow.sample(s,in.uv);
        if (u.settings.y != 0) {
            float4 color = mix(u.colorB,u.colorA,saturate(g.a));
            g = phasma_premultiply(float4(color.rgb,color.a*g.a));
        }
        g *= u.settings.x;
        g.a = saturate(g.a);
        if (u.settings.z == 2) return g;
        float4 front = u.settings.z == 0 ? c : g, back = u.settings.z == 0 ? g : c;
        float a = front.a+back.a*(1.0-front.a);
        if (u.settings.w == 0) return float4(c.rgb+g.rgb,a);
        if (u.settings.w == 1) return float4(c.rgb+g.rgb-c.rgb*g.rgb,a);
        return float4(front.rgb+back.rgb*(1.0-front.a),a);
    }
    struct ShadowUniforms { float4 color; float2 offset,light,size; float reach,opacity,radial,only; };
    fragment float4 phasma_fx_shadow(PhasmaVertex in [[stage_in]], texture2d<float> src [[texture(0)]],
        texture2d<float> mask [[texture(1)]], sampler s [[sampler(0)]], constant ShadowUniforms &u [[buffer(0)]]) {
        float2 q = in.uv-u.offset;
        if (u.radial != 0) {
            float2 d = (in.uv-u.light)*u.size;
            q = in.uv-d*min(0.8,u.reach/max(length(d),0.0001))/u.size;
        }
        float4 shadow = phasma_premultiply(float4(u.color.rgb,u.color.a*u.opacity*mask.sample(halo_zero,q).a));
        float4 source = src.sample(s,in.uv);
        return u.only != 0 ? shadow : source+shadow*(1.0-source.a);
    }
    """
}

enum StyleEffects {
    private static let category = "Stylize"
    static let all: [FragmentEffect] = [
        .init("stylize.mosaic", "Mosaic", category, [
            .fx("horizontal", "Horizontal Blocks", 16, 1...4096), .fx("vertical", "Vertical Blocks", 12, 1...4096),
            .flag("sharp", "Sharp Colors", false),
        ], body: """
        float2 grid = round(float2(p_horizontal,p_vertical));
        float2 q = (floor(uv*grid)+0.5)/grid;
        if (p_sharp) result = src.sample(s,q);
        else {
            float2 d = 0.25/grid;
            result = (src.sample(s,q-d)+src.sample(s,q+d)+src.sample(s,q+float2(d.x,-d.y))
                      +src.sample(s,q+float2(-d.x,d.y)))*0.25;
        }
        """),
        .init("stylize.posterize", "Posterize", category, [.fx("levels", "Level", 6, 2...256)], body: """
        float4 q = phasma_unpremultiply(original);
        float l = round(p_levels)-1.0;
        q.rgb = round(q.rgb*l)/l;
        result = phasma_premultiply(q);
        """),
        .init("stylize.threshold", "Threshold", category, [.pct("level", "Level", 50)], body: """
        result.rgb = float3(step(p_level,phasma_luma(phasma_unpremultiply(original).rgb))*original.a);
        """),
        .init("stylize.findEdges", "Find Edges", category, [
            .flag("invert", "Invert", false), .px("radius", "Edge Width", 1, 0.5...24), .pct("strength", "Strength", 100, 0...400),
        ], identity: { $0.bounded("strength",$1) == 0 }, body: """
        // Sobel-Feldman luminance gradient in layer-pixel units.
        float gx = 0, gy = 0;
        for (int y=-1; y<=1; ++y) for (int x=-1; x<=1; ++x) {
            float l = phasma_luma(phasma_unpremultiply(src.sample(s,uv+float2(x,y)*p_radius/span)).rgb);
            gx += float(x)*(y==0 ? 2.0 : 1.0)*l;
            gy += float(y)*(x==0 ? 2.0 : 1.0)*l;
        }
        float edge = saturate(length(float2(gx,gy))*p_strength*0.25);
        result.rgb = float3((p_invert ? edge : 1.0-edge)*original.a);
        """),
        .init("stylize.emboss", "Emboss", category, [
            .angle("direction", "Direction", 135), .px("relief", "Relief", 2, 0...50),
            .pct("contrast", "Contrast", 100, 0...400), .flag("color", "Use Original Colors", false),
        ], identity: { $0.bounded("relief",$1) == 0 }, body: """
        float2 d = float2(sin(p_direction),-cos(p_direction))*p_relief/span;
        float3 a = phasma_unpremultiply(src.sample(s,uv-d)).rgb, b = phasma_unpremultiply(src.sample(s,uv+d)).rgb;
        float l = phasma_luma(a-b)*p_contrast;
        result.rgb = (p_color ? phasma_unpremultiply(original).rgb+l : float3(0.5+l))*original.a;
        """),
        .init("stylize.roughenEdges", "Roughen Edges", category, [
            .px("border", "Border", 8, 0...128), .px("scale", "Scale", 32, 1...1000),
            .pct("sharpness", "Edge Sharpness", 65), .angle("evolution", "Evolution"), .fx("seed", "Random Seed", 0, 0...65535),
        ], identity: { $0.bounded("border",$1) == 0 }, expansion: { ceil($0.bounded("border",$1))+1 }, body: """
        float2 q = xy/p_scale+float2(p_evolution*0.23,p_evolution*0.37);
        uint seed=uint(p_seed);
        float2 offset = float2(fx_noise(q,seed),fx_noise(q,seed+911U))*2.0-1.0;
        float4 edge = src.sample(fx_zero,uv+offset*p_border/span);
        float alpha = mix(original.a,edge.a,mix(0.65,1.0,p_sharpness));
        float3 rgb = phasma_unpremultiply(original.a > 0.0 ? original : edge).rgb;
        result = float4(rgb*alpha,alpha);
        """),
        .init("stylize.rgbSplit", "RGB Split", category, [
            .px("red", "Red Shift", 5, -200...200), .px("blue", "Blue Shift", -5, -200...200), .angle("direction", "Direction", 90),
        ], identity: { $0.bounded("red",$1) == 0 && $0.bounded("blue",$1) == 0 },
            expansion: { ceil(max(abs($0.bounded("red",$1)),abs($0.bounded("blue",$1))))+1 }, body: """
        float2 d = float2(sin(p_direction),-cos(p_direction))/span;
        float4 r = src.sample(fx_zero,uv+d*p_red), b = src.sample(fx_zero,uv+d*p_blue);
        result = float4(r.r, original.g, b.b, max(original.a,max(r.a,b.a)));
        """),
        .init("stylize.halftone", "Halftone", category, [
            .px("size", "Dot Size", 12, 2...128), .angle("angle", "Angle", 45),
            .color("ink", "Ink", default: .black), .color("paper", "Paper", default: .white),
        ], body: """
        float2 q = fx_rotate(xy,p_angle)/p_size;
        float2 cell = floor(q)+0.5;
        float2 center = fx_rotate(cell*p_size,-p_angle);
        float3 c = phasma_unpremultiply(src.sample(s,(center-u.geometry.xy)/span)).rgb;
        float r = sqrt(1.0-saturate(phasma_luma(c)))*0.70710678;
        float width = 0.5*pixel/p_size;
        float coverage = 1.0-fx_ramp(r-width,r+width,length(q-cell));
        result = fx_color(mix(p_paper,p_ink,coverage),original.a);
        """),
        .init("stylize.scanlines", "Scanlines", category, [
            .px("spacing", "Line Spacing", 5, 1...200), .pct("strength", "Strength", 35), .angle("angle", "Angle"),
        ], identity: { $0.bounded("strength",$1) == 0 }, body: """
        float q = fx_rotate(xy,p_angle).y/p_spacing;
        float antialias = sin(min(fx_pi,fx_pi*pixel/p_spacing))/max(fx_pi*pixel/p_spacing,0.001);
        result.rgb *= 1.0-p_strength*(0.5+0.5*cos(q*2.0*fx_pi)*antialias);
        """),
        .init("stylize.glitch", "Glitch", category, [
            .px("distance", "Maximum Shift", 34, 0...200), .px("size", "Band Size", 11, 2...120),
            .pct("frequency", "Frequency", 22), .fx("seed", "Seed", 0, 0...65535),
        ], usesTime: true, identity: { $0.bounded("distance",$1) == 0 || $0.bounded("frequency",$1) == 0 },
            expansion: { ceil($0.bounded("distance",$1))+1 }, body: """
        uint seed = fx_hash(u.tickBits.x ^ fx_hash(u.tickBits.y) ^ uint(p_seed));
        int2 band = int2(0,int(floor(xy.y/p_size)));
        float jump = (2.0*fx_random(band,seed+541U)-1.0)*p_distance*step(1.0-p_frequency,fx_random(band,seed));
        result = src.sample(fx_zero,uv+float2(jump/span.x,0));
        """),
        .init("stylize.vignette", "Vignette", category, [
            .point("center", "Center", 160, 120), .pct("amount", "Amount", 60, -100...100),
            .px("radius", "Radius", 140, 1...4096), .px("feather", "Feather", 85, 0...2000),
            .fx("roundness", "Aspect Ratio", 1.35, 0.1...10),
        ], identity: { $0.bounded("amount",$1) == 0 }, body: """
        float2 p = (uv-p_center)*span/float2(p_roundness,1);
        float edge = fx_ramp(p_radius-p_feather*0.5,p_radius+p_feather*0.5,length(p));
        result.rgb *= 1.0-p_amount*edge;
        """),
        .init("perspective.bevelAlpha", "Bevel Alpha", "Perspective", [
            .px("thickness", "Edge Thickness", 3, 0...50), .angle("direction", "Light Angle", 315),
            .color("light", "Light Color", default: .white), .pct("intensity", "Light Intensity", 55),
        ], identity: { $0.bounded("thickness",$1) == 0 || $0.bounded("intensity",$1) == 0 }, body: """
        float2 d = float2(sin(p_direction),-cos(p_direction))*p_thickness/span;
        float bump = (src.sample(fx_zero,uv+d).a-src.sample(fx_zero,uv-d).a)*p_intensity;
        result.rgb = mix(original.rgb,original.a*p_light.rgb,max(0.0,-bump))* (1.0-max(0.0,bump));
        """),
        .init("stylize.strobeLight", "Strobe Light", category, [
            .color("color","Strobe Color",default:.white), .fx("period","Strobe Period",1,0.01...60,.seconds),
            .fx("duration","Strobe Duration",0.12,0...60,.seconds), .pct("amount","Strobe Amount"),
            .flag("transparent","Make Layer Transparent",false),
        ], usesTime: true, identity: { $0.bounded("amount",$1) == 0 || $0.bounded("duration",$1) == 0 }, body: """
        float phase = fract(u.clock.y/p_period)*p_period;
        float strength = p_amount*(1.0-step(p_duration,phase));
        result = mix(original,p_transparent ? float4(0.0) : fx_color(p_color,original.a),strength);
        """),
    ]
}
