import Foundation
import Metal
import PhasmaCore

enum MatteEffects {
    static let green = RGBAColor(red: 0, green: 1, blue: 0)
    static let fragments: [FragmentEffect] = [
        .init("keying.keylight", "Keylight", "Keying", [
            .color("screen", "Screen Colour", default: green, group: "Screen"),
            .pct("gain", "Screen Gain", 100, 0...300, group: "Screen"),
            .pct("balance", "Screen Balance", 50, group: "Screen"),
            .pct("clipBlack", "Clip Black", 5, group: "Screen Matte"), .pct("clipWhite", "Clip White", 95, group: "Screen Matte"),
            .pct("despill", "Despill", 100, group: "Spill"), .mode("view", "View", ["Final Result", "Screen Matte", "Despill"]),
        ], body: """
        float4 q = phasma_unpremultiply(original);
        // Balance changes Prism's soft edge, keeping a full-strength screen transparent.
        float strength = 1.0 - screenKey(max(q.rgb, 0.0), grade).a;
        float raw = 1.0 - saturate(p_gain * strength);
        float matte = saturate((raw-p_clipBlack)/max(0.00001,p_clipWhite-p_clipBlack));
        q.rgb = mix(removeSpill(q.rgb, grade).rgb, q.rgb, matte);
        if (p_view == 1) result = float4(float3(matte*q.a),1.0);
        else {
            if (p_view == 0) q.a *= matte;
            result = phasma_premultiply(q);
        }
        """),
        .init("keying.linearColorKey", "Linear Color Key", "Keying", [
            .color("key", "Key Color", default: green), .pct("tolerance", "Matching Tolerance", 10),
            .pct("softness", "Matching Softness", 12), .mode("operation", "Key Operation", ["Key Colors", "Keep Colors"]),
            .mode("space", "Match Colors", ["RGB", "Chroma", "Luma"]),
        ], body: """
        float4 q = phasma_unpremultiply(original);
        float3 diff = q.rgb-p_key.rgb;
        float l = phasma_luma(diff);
        float d = p_space == 2 ? abs(l) : length(p_space == 1 ? diff-l : diff)*0.577350269;
        float m = fx_ramp(p_tolerance,p_tolerance+p_softness,d);
        result = original*(p_operation == 0 ? m : 1.0-m);
        """),
        .init("keying.lumaKey", "Luma Key", "Keying", [
            .mode("type", "Key Type", ["Key Out Darker", "Key Out Brighter"]),
            .pct("threshold", "Threshold", 45), .pct("tolerance", "Tolerance", 12),
        ], body: """
        float l = phasma_luma(phasma_unpremultiply(original).rgb);
        float m = fx_ramp(p_threshold-p_tolerance*0.5,p_threshold+p_tolerance*0.5,l);
        result = original*(p_type == 0 ? m : 1.0-m);
        """),
        .init("keying.colorRange", "Color Range", "Keying", [
            .color("minimum", "Range Minimum", default: RGBAColor(red: 0, green: 0.55, blue: 0)),
            .color("maximum", "Range Maximum", default: RGBAColor(red: 0.45, green: 1, blue: 0.45)),
            .pct("fuzziness", "Fuzziness", 12),
        ], body: """
        float3 q = phasma_unpremultiply(original).rgb;
        float3 lo = min(p_minimum.rgb,p_maximum.rgb), hi = max(p_minimum.rgb,p_maximum.rgb);
        float d = length(max(max(lo-q,q-hi),0.0));
        float m = p_fuzziness > 0 ? smoothstep(0.0,p_fuzziness,d) : float(d > 0.0);
        result = original*m;
        """),
        .init("matte.refineSoftMatte", "Refine Soft Matte", "Matte", [
            .px("radius", "Feather", 4, 0...64), .pct("contrast", "Contrast", 15, 0...200),
            .pct("shift", "Shift Edge", 0, -100...100), .pct("decontaminate", "Decontaminate Edge Colors", 40),
        ], identity: { e,p in e.bounded("radius",p) == 0 && e.bounded("contrast",p) == 0 && e.bounded("shift",p) == 0
                      && e.bounded("decontaminate",p) == 0 },
            expansion: { e,p in ceil(e.bounded("radius",p))+1 }, body: """
        float4 sum = original*4.0;
        float3 trusted = original.rgb*original.a*4.0;
        float trust = original.a*original.a*4.0;
        for (int j=-1; j<=1; ++j) for (int i=-1; i<=1; ++i) {
            if (i == 0 && j == 0) continue;
            float4 q = src.sample(fx_zero,uv+float2(i,j)*p_radius/span);
            float w = (i==0 || j==0) ? 2.0 : 1.0;
            sum += q*w;
            trusted += q.rgb*q.a*w;
            trust += q.a*q.a*w;
        }
        float raw = sum.a/16.0;
        float alpha = saturate(raw+(raw-0.5)*p_contrast + raw*(1.0-raw)*p_shift*2.0);
        float3 straight = phasma_unpremultiply(original).rgb;
        float3 donor = trust > 0.0 ? trusted/trust : straight;
        float mixFactor = original.a > 0.0 ? (1.0-original.a)*p_decontaminate : 1.0;
        result = float4(mix(straight,donor,mixFactor)*alpha,alpha);
        """),
        .init("keying.spillSuppressor", "Spill Suppressor", "Keying", [
            .color("screen", "Color To Suppress", default: green), .pct("suppression", "Suppression", 70),
        ], identity: { $0.bounded("suppression",$1) == 0 }, body: """
        float4 q = phasma_unpremultiply(original);
        q.rgb = removeSpill(q.rgb, grade).rgb;
        result = phasma_premultiply(q);
        """),
    ]

    static let setMatte = MapFragmentEffect(effect: FragmentEffect("channel.setMatte", "Set Matte", "Channel", [
        .layer("matte", "Take Matte From Layer"), .mode("channel", "Use For Matte", ChannelEffects.channels, 3),
        .flag("invert", "Invert Matte", false), .flag("composite", "Composite With Original", true),
    ], body: """
    float4 m = phasma_unpremultiply(map.sample(s,uv));
    float a = saturate(fx_channel(m,p_channel));
    if (p_invert) a = 1.0-a;
    if (p_composite) result = original*a;
    else {
        float4 q = phasma_unpremultiply(original);
        q.a = a;
        result = phasma_premultiply(q);
    }
    """), inputParameterID: "matte")
}

enum ChannelEffects {
    static let channels = ["Red", "Green", "Blue", "Alpha", "Luminance", "Off", "Full On"]
    private static let category = "Channel"
    static let fragments: [FragmentEffect] = [
        shiftChannels,
        .init("channel.removeColorMatting", "Remove Color Matting", category, [
            .color("background", "Background Color", default: .black), .pct("amount", "Amount"),
        ], identity: { $0.bounded("amount",$1) == 0 }, body: """
        // Invert the source-over equation for RGB already composited on the selected backing.
        float3 observed = phasma_unpremultiply(original).rgb;
        float3 clean = observed-p_background.rgb*(1.0-original.a);
        result.rgb = original.a > 0.0 ? mix(original.rgb,clean,p_amount) : float3(0.0);
        """),
        .init("channel.solidComposite", "Solid Composite", category, [
            .color("color", "Color", default: .white), .pct("opacity", "Opacity"), .pct("sourceOpacity", "Source Opacity"),
        ], identity: { $0.bounded("opacity",$1) == 0 && $0.bounded("sourceOpacity",$1) == 100 }, body: """
        result = fx_over(original*p_sourceOpacity,fx_color(p_color,p_opacity));
        """),
        .init("channel.alphaLevels", "Alpha Levels", category, [
            .pct("inputBlack", "Input Black", 0), .pct("inputWhite", "Input White"),
            .fx("gamma", "Gamma", 1, 0.05...10), .pct("outputBlack", "Output Black", 0), .pct("outputWhite", "Output White"),
        ], identity: { effect, values in
            effect.descriptor.parameters.dropLast().allSatisfy { (values[$0.id] ?? $0.defaultValue) == $0.defaultValue }
        }, body: """
        float4 q = phasma_unpremultiply(original);
        float t = saturate((q.a-p_inputBlack)/max(0.00001,p_inputWhite-p_inputBlack));
        q.a = mix(p_outputBlack,p_outputWhite,pow(t,1.0/p_gamma));
        result = phasma_premultiply(q);
        """),
    ]

    static let setChannels = MapFragmentEffect(effect: FragmentEffect("channel.setChannels", "Set Channels", category, [
        .layer("source", "Source Layer"), .mode("red", "Set Red To", ["Original"] + channels),
        .mode("green", "Set Green To", ["Original"] + channels), .mode("blue", "Set Blue To", ["Original"] + channels),
        .mode("alpha", "Set Alpha To", ["Original"] + channels),
    ], identity: { e,p in ["red","green","blue","alpha"].allSatisfy { e.choice($0,in:p) == 0 } }, body: """
    float4 c = phasma_unpremultiply(original), m = phasma_unpremultiply(map.sample(s,uv));
    if (p_red > 0) c.r = fx_channel(m,p_red-1);
    if (p_green > 0) c.g = fx_channel(m,p_green-1);
    if (p_blue > 0) c.b = fx_channel(m,p_blue-1);
    if (p_alpha > 0) c.a = saturate(fx_channel(m,p_alpha-1));
    result = phasma_premultiply(c);
    """), inputParameterID: "source")

    private static let shiftChannels = FragmentEffect("channel.shiftChannels", "Shift Channels", category, [
            .mode("red", "Take Red From", channels), .mode("green", "Take Green From", channels, 1),
            .mode("blue", "Take Blue From", channels, 2), .mode("alpha", "Take Alpha From", channels, 3),
        ], identity: { effect, values in
            effect.descriptor.parameters.dropLast().allSatisfy { (values[$0.id] ?? $0.defaultValue) == $0.defaultValue }
        }, body: """
        float4 c = phasma_unpremultiply(original);
        result = phasma_premultiply(float4(fx_channel(c,p_red),fx_channel(c,p_green),
                                           fx_channel(c,p_blue),saturate(fx_channel(c,p_alpha))));
        """)
}

struct MorphologyEffect: LayerEffect {
    enum Kind: Sendable { case choke, matteChoker, minimax, stroke }
    static let all = [Self(.choke), Self(.matteChoker), Self(.minimax), Self(.stroke)]

    let descriptor: EffectDescriptor
    let kind: Kind
    private init(_ kind: Kind) {
        self.kind = kind
        let choke = PropertySpec.px("choke", "Choke Matte", 0, -64...64, slider: -12...12)
        switch kind {
        case .choke:
            descriptor = .init(id: "matte.simpleChoker", name: "Simple Choker", category: "Matte", parameters: [choke])
        case .matteChoker:
            descriptor = .init(id: "matte.matteChoker", name: "Matte Choker", category: "Matte", parameters: [
                .px("choke", "Choke 1", 2, -64...64, group: "Stage 1"), .px("softness", "Softness 1", 1, 0...32, group: "Stage 1"),
                .px("choke2", "Choke 2", -1, -64...64, group: "Stage 2"), .px("softness2", "Softness 2", 0, 0...32, group: "Stage 2"),
            ])
        case .minimax:
            descriptor = .init(id: "channel.minimax", name: "Minimax", category: "Channel", parameters: [
                .px("radius", "Radius", 0, 0...64), .mode("operation", "Operation", ["Maximum", "Minimum", "Maximum Then Minimum", "Minimum Then Maximum"]),
                .mode("channel", "Channel", ["Alpha", "Color", "Color And Alpha"]),
                .mode("axis", "Direction", ["Horizontal and Vertical", "Horizontal", "Vertical"]),
            ])
        case .stroke:
            descriptor = .init(id: "generate.stroke", name: "Stroke", category: "Generate", parameters: [
                .px("width", "Brush Size", 4, 0...64), .pct("opacity", "Opacity"), .color("color", "Color", default: .white),
                .mode("mode", "Paint Style", ["On Original Image", "On Transparent", "Reveal Original Image"]),
            ])
        }
    }

    func isIdentity(_ params: EffectValues) -> Bool {
        switch kind {
        case .choke, .matteChoker:
            ["choke", "softness", "choke2", "softness2"].allSatisfy { bounded($0,params) == 0 }
        case .minimax: bounded("radius",params) == 0
        case .stroke: (bounded("width",params) == 0 || bounded("opacity",params) == 0) && choice("mode",in:params) == 0
        }
    }

    func expansion(_ params: EffectValues) -> Double {
        if isIdentity(params) { return 0 }
        switch kind {
        case .choke, .matteChoker:
            return ceil(max(0,-bounded("choke",params)) + max(0,-bounded("choke2",params)))
                + BlurKernel.expansion(radius: bounded("softness",params))
                + BlurKernel.expansion(radius: bounded("softness2",params))
        case .minimax:
            return choice("operation",in:params) == 1 || choice("channel",in:params) == 1 ? 0 : ceil(bounded("radius",params))
        case .stroke: return ceil(bounded("width",params))
        }
    }

    private struct Uniforms {
        var delta: SIMD2<Float>
        var radius: Float
        var channel: Int32
    }

    private func apply(_ input: any MTLTexture, radius: Double, channel: Int32 = 0, axis: Int = 0,
                       in context: EffectContext) throws -> any MTLTexture {
        if radius == 0 { return input }
        let pipeline = try Self.pipeline("phasma_fx_morphology", context.device)
        var image = input
        if axis != 2 {
            image = try context.run(pipeline, inputs: [image], uniforms: Uniforms(delta: SIMD2(1/Float(input.width),0),
                                    radius: context.texels(radius), channel: channel))
        }
        if axis != 1 {
            image = try context.run(pipeline, inputs: [image], uniforms: Uniforms(delta: SIMD2(0,1/Float(input.height)),
                                    radius: context.texels(radius), channel: channel))
        }
        return image
    }

    func render(_ input: any MTLTexture, params: EffectValues, in context: EffectContext) throws -> any MTLTexture {
        if isIdentity(params) { return input }
        switch kind {
        case .choke, .matteChoker:
            let choked = try apply(input, radius: -bounded("choke",params), in: context)
            if kind == .choke { return choked }
            let softened = try BlurKernel.apply(choked, radius: context.texels(bounded("softness",params)), in: context)
            let second = try apply(softened, radius: -bounded("choke2",params), in: context)
            return try BlurKernel.apply(second, radius: context.texels(bounded("softness2",params)), in: context)
        case .minimax:
            let op = choice("operation",in:params)
            let channel = Int32(clamping: choice("channel",in:params)), axis = choice("axis",in:params)
            let radius = bounded("radius",params) * (op % 2 == 0 ? 1 : -1)
            let first = try apply(input, radius: radius, channel: channel, axis: axis, in: context)
            return op >= 2 ? try apply(first, radius: -radius, channel: channel, axis: axis, in: context) : first
        case .stroke:
            let width = bounded("width",params)
            let dilated = try apply(input, radius: width, in: context)
            let eroded = try apply(input, radius: -width, in: context)
            let c = color("color",in:params)
            let uniforms = Stroke(color: SIMD4(Float(c.red),Float(c.green),Float(c.blue),Float(c.alpha)),
                                  opacity: Float(bounded("opacity",params)/100), mode: Int32(clamping: choice("mode",in:params)))
            return try context.run(Self.pipeline("phasma_fx_stroke", context.device),
                                   inputs: [input,dilated,eroded], uniforms: uniforms)
        }
    }

    private struct Stroke {
        var color: SIMD4<Float>
        var opacity: Float
        var mode: Int32
    }

    static let fragments = ["phasma_fx_morphology", "phasma_fx_stroke"]
    static func pipeline(_ fragment: String, _ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.pipeline(fragment: fragment, source: shader)
    }

    private static let shader = """
    constexpr sampler morph_zero(address::clamp_to_zero, filter::linear);
    struct MorphUniforms { float2 delta; float radius; int channel; };
    fragment float4 phasma_fx_morphology(PhasmaVertex in [[stage_in]], texture2d<float> src [[texture(0)]],
        sampler s [[sampler(0)]], constant MorphUniforms &u [[buffer(0)]]) {
        float4 original = phasma_unpremultiply(src.sample(s,in.uv));
        float4 out = original;
        bool grow = u.radius > 0.0;
        float radius = abs(u.radius);
        int last = int(ceil(radius));
        for (int i=-last; i<=last; ++i) {
            if (i == 0) continue;
            float d = clamp(float(i),-radius,radius);
            float4 q = phasma_unpremultiply(src.sample(morph_zero,in.uv+d*u.delta));
            if (u.channel == 0 && grow && q.a > out.a) out.rgb = q.rgb;
            if (u.channel != 0 && q.a > 0.0) out.rgb = grow ? max(out.rgb,q.rgb) : min(out.rgb,q.rgb);
            if (u.channel != 1) out.a = grow ? max(out.a,q.a) : min(out.a,q.a);
        }
        return phasma_premultiply(out);
    }
    struct StrokeUniforms { float4 color; float opacity; int mode; };
    fragment float4 phasma_fx_stroke(PhasmaVertex in [[stage_in]], texture2d<float> source [[texture(0)]],
        texture2d<float> outer [[texture(1)]], texture2d<float> inner [[texture(2)]],
        sampler s [[sampler(0)]], constant StrokeUniforms &u [[buffer(0)]]) {
        float4 src = source.sample(s,in.uv), color = u.color;
        float mask = saturate(outer.sample(s,in.uv).a-inner.sample(s,in.uv).a)*u.opacity;
        if (u.mode == 2) return src*mask;
        color.a *= mask;
        float4 stroke = phasma_premultiply(color);
        return u.mode == 1 ? stroke : stroke+src*(1.0-stroke.a);
    }
    """
}
