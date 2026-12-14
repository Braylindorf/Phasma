import PhasmaCore

enum ColorEffects {
    private static let category = "Color Correction"
    private static let temperature = PropertySpec.pct("temperature", "Temperature", 0, -100...100, group: "White Balance")
    private static let tint = PropertySpec.pct("tint", "Tint", 0, -100...100, group: "White Balance")
    private static let exposure = PropertySpec.fx("exposure", "Exposure", 0, -12...12, slider: -5...5, group: "Tone")
    private static let contrast = PropertySpec.pct("contrast", "Contrast", 0, -100...100, group: "Tone")
    private static let saturation = PropertySpec.pct("saturation", "Saturation", 100, 0...300)

    static let all: [FragmentEffect] = [
        color("brightnessContrast", "Brightness & Contrast", [
            .pct("brightness", "Brightness", 0, -100...100), contrast,
        ], neutral: ["brightness": 0, "contrast": 0], body: """
            c = brightness(c, grade).rgb;
            """),
        color("levels", "Levels", levelControls, neutral: levelDefaults, body: levels),
        color("hueSaturation", "Hue/Saturation", [
            .angle("hue", "Master Hue"), .pct("saturation", "Master Saturation", 0, -100...100),
            .pct("lightness", "Master Lightness", 0, -100...100), .flag("colorize", "Colorize", false),
            .angle("colorizeHue", "Colorize Hue"), .pct("colorizeSaturation", "Colorize Saturation", 25),
            .pct("colorizeLightness", "Colorize Lightness", 0, -100...100),
        ], neutral: ["hue": 0, "saturation": 0, "lightness": 0], excluding: ["colorize"], body: """
            // HSL preserves the selected lightness and gives Colorize control on neutral input.
            float hi = max(c.r, max(c.g,c.b)), lo = min(c.r,min(c.g,c.b));
            float delta = hi-lo, light = (hi+lo)*0.5;
            float hue = 0.0;
            if (delta > 0.00001) {
                hue = hi == c.r ? (c.g-c.b)/delta : (hi == c.g ? 2.0+(c.b-c.r)/delta : 4.0+(c.r-c.g)/delta);
            }
            float sat = delta/max(0.00001, 1.0-abs(2.0*light-1.0));
            if (p_colorize) {
                hue = 6.0*p_colorizeHue/(2.0*fx_pi);
                sat = p_colorizeSaturation;
            } else {
                hue += 6.0*p_hue/(2.0*fx_pi);
                sat = p_saturation > 0.0 ? mix(sat,1.0,p_saturation)*step(0.00001,delta) : sat*(1.0+p_saturation);
            }
            float shift = p_colorize ? p_colorizeLightness : p_lightness;
            light = shift > 0.0 ? mix(light,1.0,shift) : light*(1.0+shift);
            float chroma = (1.0-abs(2.0*light-1.0))*sat;
            float3 wave = clamp(abs(fract((hue+float3(0,4,2))/6.0)*6.0-3.0)-1.0, 0.0, 1.0);
            c = light + chroma*(wave-0.5);
            """),
        color("exposure", "Exposure", [exposure, .fx("offset", "Offset", 0, -1...1),
            .fx("gamma", "Gamma Correction", 1, 0.05...10, slider: 0.25...4)],
            neutral: ["exposure": 0, "offset": 0, "gamma": 1], body: """
            if (p_exposure != 0.0) c = phasma_from_linear(lightGrade(phasma_to_linear(c), grade).rgb);
            c = gammaGrade(c + p_offset, grade).rgb;
            """),
        color("balance", "Color Balance", balanceControls, neutral: balanceDefaults, body: """
            float l = saturate(phasma_luma(c));
            float shadow = (1.0-l)*(1.0-l), highlight = l*l;
            float3 shift = shadow*float3(p_shadowRed,p_shadowGreen,p_shadowBlue)
                + highlight*float3(p_highlightRed,p_highlightGreen,p_highlightBlue)
                + (1.0-shadow-highlight)*float3(p_midRed,p_midGreen,p_midBlue);
            c += p_preserveLuminosity ? shift-phasma_luma(shift) : shift;
            """),
        color("tint", "Tint", [.color("mapBlack", "Map Black To", default: .black), .color("mapWhite", "Map White To", default: .white),
            .pct("amount", "Amount To Tint")], neutral: ["amount": 0], body: """
            c = mix(c, mix(p_mapBlack.rgb, p_mapWhite.rgb, phasma_luma(c)), p_amount);
            """),
        color("tritone", "Tritone", [.color("shadows", "Shadows", default: .black),
            .color("midtones", "Midtones", default: RGBAColor(red: 0.55, green: 0.27, blue: 0.12)),
            .color("highlights", "Highlights", default: .white)], body: """
            float l = phasma_luma(c);
            c = l < 0.5 ? mix(p_shadows.rgb,p_midtones.rgb,2.0*l) : mix(p_midtones.rgb,p_highlights.rgb,2.0*l-1.0);
            """),
        color("vibrance", "Vibrance", [.pct("vibrance", "Vibrance", 0, -100...100), saturation],
            neutral: ["vibrance": 0, "saturation": 100], body: """
            float luma = phasma_luma(c);
            float spread = max(c.r,max(c.g,c.b))-min(c.r,min(c.g,c.b));
            c = luma + (c-luma)*(p_saturation + p_vibrance*(1.0-saturate(spread)));
            """),
        color("blackWhite", "Black & White", [
            .pct("reds", "Reds", 40), .pct("yellows", "Yellows", 60), .pct("greens", "Greens", 40),
            .pct("cyans", "Cyans", 60), .pct("blues", "Blues", 20), .pct("magentas", "Magentas", 40),
        ], body: """
            float lo = min(c.r,min(c.g,c.b));
            float3 d = c-lo;
            float l = lo + max(d.r-max(d.g,d.b),0.0)*p_reds
                + max(d.g-max(d.r,d.b),0.0)*p_greens + max(d.b-max(d.r,d.g),0.0)*p_blues
                + min(d.r,d.g)*p_yellows + min(d.g,d.b)*p_cyans + min(d.b,d.r)*p_magentas;
            c = float3(l);
            """),
        color("photoFilter", "Photo Filter", [.color("filter", "Filter Color", default: RGBAColor(red: 1, green: 0.54, blue: 0.17)),
            .pct("density", "Density", 25), .flag("preserveLuminosity", "Preserve Luminosity", true)],
            neutral: ["density": 0], body: """
            float3 filtered = c*mix(float3(1.0), p_filter.rgb, p_density);
            c = p_preserveLuminosity ? filtered + phasma_luma(c-filtered) : filtered;
            """),
        color("gammaPedestalGain", "Gamma/Pedestal/Gain", [
            .vec3("gamma", "RGB Gamma", default: Vec3(1,1,1)),
            .vec3("pedestal", "RGB Pedestal", default: .zero),
            .vec3("gain", "RGB Gain", default: Vec3(1,1,1)),
        ], body: """
            float3 v = c*p_gain+p_pedestal;
            c = sign(v)*pow(abs(v),1.0/max(p_gamma,0.05));
            """),
        color("channelMixer", "Channel Mixer", [
            .vec3("red", "Red Output (%)", default: Vec3(100,0,0), group: "Output Channels"),
            .vec3("green", "Green Output (%)", default: Vec3(0,100,0), group: "Output Channels"),
            .vec3("blue", "Blue Output (%)", default: Vec3(0,0,100), group: "Output Channels"),
            .vec3("constant", "Constant (%)", default: .zero), .flag("monochrome", "Monochrome", false),
        ], body: """
            c = (float3(dot(c,p_red),dot(c,p_green),dot(c,p_blue))+p_constant)/100.0;
            if (p_monochrome) c = c.rrr;
            """),
        color("lumetri", "Lumetri Color", [
            temperature, tint, exposure, contrast,
            .pct("highlights", "Highlights", 0, -100...100, group: "Tone"),
            .pct("shadows", "Shadows", 0, -100...100, group: "Tone"),
            .pct("whites", "Whites", 0, -100...100, group: "Tone"),
            .pct("blacks", "Blacks", 0, -100...100, group: "Tone"), saturation,
            .vec3("lift", "Lift", default: .zero, group: "Color Wheels"),
            .vec3("gamma", "Gamma", default: Vec3(1,1,1), group: "Color Wheels"),
            .vec3("gain", "Gain", default: Vec3(1,1,1), group: "Color Wheels"),
        ], body: """
            if (p_temperature != 0.0 || p_tint != 0.0 || p_exposure != 0.0)
                c = phasma_from_linear(lightGrade(phasma_to_linear(c), grade).rgb);
            if (p_shadows != 0.0 || p_highlights != 0.0 || p_blacks != 0.0 || p_whites != 0.0) {
                float y = saturate(phasma_luma(c));
                float shadow = (1.0-y)*(1.0-y), highlight = y*y;
                if (p_contrast != 0.0) c = contrastGrade(c, grade).rgb;
                c += 0.35*(p_shadows*shadow*y + p_highlights*highlight*(1.0-y)
                          + p_blacks*shadow*shadow + p_whites*highlight*highlight);
            } else if (p_contrast != 0.0) {
                c = contrastGrade(c, grade).rgb;
            }
            if (any(p_gain != 1.0) || any(p_lift != 0.0) || any(p_gamma != 1.0)) c = wheels(c, grade).rgb;
            if (p_saturation != 1.0) c = saturationGrade(c, grade).rgb;
            """),
        color("leaveColor", "Leave Color", [
            .color("color", "Color To Leave", default: RGBAColor(red: 1, green: 0, blue: 0)),
            .pct("amount", "Amount To Decolor"), .pct("tolerance", "Tolerance", 15), .pct("softness", "Edge Softness", 15),
        ], neutral: ["amount": 0], body: """
            float l = phasma_luma(c);
            float d = distance(c-l, p_color.rgb-phasma_luma(p_color.rgb));
            c = mix(c, float3(l), p_amount*fx_ramp(p_tolerance, p_tolerance+p_softness, d));
            """),
        color("changeToColor", "Change To Color", [
            .color("from", "From", default: RGBAColor(red: 1, green: 0, blue: 0)),
            .color("to", "To", default: RGBAColor(red: 0, green: 0.5, blue: 1)),
            .pct("tolerance", "Tolerance", 25), .pct("softness", "Softness", 15),
        ], body: """
            float d = distance(c,p_from.rgb);
            c += (p_to.rgb-p_from.rgb)*(1.0-fx_ramp(p_tolerance,p_tolerance+p_softness,d));
            """),
        color("shadowHighlight", "Shadow/Highlight", [
            .pct("shadows", "Shadow Amount", 30, -100...100), .pct("highlights", "Highlight Amount", 0, -100...100),
        ], neutral: ["shadows": 0, "highlights": 0], body: """
            float y = saturate(phasma_luma(c));
            c += (p_shadows*(1-y)*(1-y)-p_highlights*y*y)*4*y*(1-y);
            """),
    ]

    private static func color(_ id: String, _ name: String, _ parameters: [PropertySpec],
                              neutral: [String: Double] = [:], excluding: [String] = [], body: String) -> FragmentEffect {
        FragmentEffect("color." + id, name, category, parameters, identity: { effect, values in
            if id == "gammaPedestalGain" || id == "channelMixer" || id == "lumetri" {
                return parameters.allSatisfy { (values[$0.id] ?? $0.defaultValue) == $0.defaultValue }
            }
            return !neutral.isEmpty && neutral.allSatisfy { effect.bounded($0.key, values) == $0.value }
                && !excluding.contains { effect.bool($0, in: values) }
        }, body: """
        float4 straight = phasma_unpremultiply(original);
        float3 c = straight.rgb;
        \(body)
        result = float4(c*straight.a, straight.a);
        """)
    }

    private static let levelChannels = [("rgb", "RGB"), ("r", "Red"), ("g", "Green"), ("b", "Blue")]
    private static let levelControls: [PropertySpec] = levelChannels.flatMap { prefix, group in
        [.pct(prefix + "InputBlack", "Input Black", 0, group: group), .pct(prefix + "InputWhite", "Input White", group: group),
         .fx(prefix + "Gamma", "Gamma", 1, 0.05...10, slider: 0.25...4, group: group),
         .pct(prefix + "OutputBlack", "Output Black", 0, group: group), .pct(prefix + "OutputWhite", "Output White", group: group)]
    }
    private static let levelDefaults = Dictionary(uniqueKeysWithValues: levelControls.map { ($0.id, $0.defaultValue.number ?? 0) })
    private static let levels = """
        float3 low = float3(p_rInputBlack,p_gInputBlack,p_bInputBlack);
        float3 high = float3(p_rInputWhite,p_gInputWhite,p_bInputWhite);
        float3 gamma = float3(p_rGamma,p_gGamma,p_bGamma);
        float3 black = float3(p_rOutputBlack,p_gOutputBlack,p_bOutputBlack);
        float3 white = float3(p_rOutputWhite,p_gOutputWhite,p_bOutputWhite);
        float3 graded = mix(black,white,channelLevels(c, grade).rgb);
        bool3 edited = (low != 0.0) | (high != 1.0) | (gamma != 1.0) | (black != 0.0) | (white != 1.0);
        c = select(c,graded,edited);
        if (p_rgbInputBlack != 0.0 || p_rgbInputWhite != 1.0 || p_rgbGamma != 1.0 ||
            p_rgbOutputBlack != 0.0 || p_rgbOutputWhite != 1.0) {
            c = mix(p_rgbOutputBlack,p_rgbOutputWhite,
                    masterLevels(c, grade).rgb);
        }
        """

    private static let balanceControls: [PropertySpec] = [
        ("shadow", "Shadows"), ("mid", "Midtones"), ("highlight", "Highlights"),
    ].flatMap { prefix, group in
        ["Red", "Green", "Blue"].map { .pct(prefix + $0, $0, 0, -100...100, group: group) }
    } + [.flag("preserveLuminosity", "Preserve Luminosity", false)]
    private static let balanceDefaults: [String: Double] = Dictionary(uniqueKeysWithValues:
        balanceControls.filter { $0.kind == .number }.map { ($0.id, 0) })
}
