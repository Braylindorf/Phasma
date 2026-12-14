import Metal
import PhasmaCore

/// A cyclic transfer gradient, driven by a sampled channel or hue.
struct ColoramaEffect: LayerEffect {
    let descriptor = EffectDescriptor(id: "color.colorama", name: "Colorama", category: "Color Correction", parameters: [
        .mode("phase", "Input Phase", ["Luminance", "Red", "Green", "Blue", "Alpha", "Hue"]),
        .gradient("cycle", "Output Cycle", default: Gradient(stops: [
            GradientStop(offset: 0, color: .black), GradientStop(offset: 0.24, color: RGBAColor(red: 0, green: 0.2, blue: 1)),
            GradientStop(offset: 0.5, color: RGBAColor(red: 1, green: 0.15, blue: 0)),
            GradientStop(offset: 0.75, color: RGBAColor(red: 1, green: 0.8, blue: 0)), GradientStop(offset: 1, color: .black),
        ])),
        .fx("repetitions", "Cycle Repetitions", 1, 0.1...32), .angle("rotation", "Cycle Rotation"),
        .pct("blend", "Blend With Original", 0),
    ])

    private struct Stop {
        var color: SIMD4<Float>
        var position, midpoint: Float
    }

    private struct Settings {
        var repeats, offset, weight: Float
        var channel, count: UInt32
    }

    func isIdentity(_ params: EffectValues) -> Bool { bounded("blend", params) == 100 }

    func render(_ input: any MTLTexture, params: EffectValues, in context: EffectContext) throws -> any MTLTexture {
        if isIdentity(params) { return input }
        let ramp = params["cycle"]?.gradient ?? descriptor.parameter("cycle")?.defaultValue.gradient ?? .blackToWhite
        let stops = ramp.stops.map { Stop(color: $0.color.renderVector, position: Float($0.offset), midpoint: Float($0.midpoint)) }
        guard !stops.isEmpty else { return input }
        let u = Settings(repeats: Float(bounded("repetitions", params)), offset: Float(bounded("rotation", params) / 360),
                         weight: Float(1 - bounded("blend", params) / 100),
                         channel: UInt32(clamping: choice("phase", in: params)), count: UInt32(stops.count))
        let pipeline = try Self.pipeline(context.device)
        let target = try context.makeTexture(width: input.width, height: input.height)
        let encoder = try context.renderPass(into: target)
        defer { encoder.endEncoding() }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(input, index: 0)
        encoder.uniforms(u)
        try context.bind(stops, to: encoder, index: 1)
        encoder.fullscreen()
        return target
    }

    static func pipeline(_ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.pipeline(fragment: "phasma_colorama", source: shader)
    }

    private static let shader = """
    struct CycleStop { float4 color; float position, midpoint; };
    struct Cycle { float repeats, offset, weight; uint channel, count; };
    fragment float4 phasma_colorama(PhasmaVertex in [[stage_in]], texture2d<float> src [[texture(0)]],
                                    constant Cycle &u [[buffer(0)]], device const CycleStop *stops [[buffer(1)]]) {
        float4 original = src.read(uint2(in.position.xy));
        float4 c = phasma_unpremultiply(original);
        float phase = phasma_luma(c.rgb);
        if (u.channel >= 1 && u.channel <= 4) phase = c[u.channel - 1];
        if (u.channel == 5) {
            float high = max(c.r, max(c.g, c.b)), low = min(c.r, min(c.g, c.b));
            float span = high - low;
            phase = span <= 0.0 ? 0.0 : fract((high == c.r ? (c.g - c.b) / span :
                    high == c.g ? 2.0 + (c.b - c.r) / span : 4.0 + (c.r - c.g) / span) / 6.0);
        }
        float t = fract(saturate(phase) * u.repeats + u.offset);
        uint lo = 0, hi = u.count;
        while (lo + 1 < hi) {
            uint mid = (lo + hi) / 2;
            if (stops[mid].position <= t) lo = mid;
            else hi = mid;
        }
        float4 ink = stops[lo].color;
        if (lo + 1 < u.count) {
            float f = saturate((t - stops[lo].position) / max(stops[lo + 1].position - stops[lo].position, 1e-6));
            float m = clamp(stops[lo].midpoint, 1e-6, 1.0 - 1e-6);
            float blend = f < m ? f * 0.5 / m : 0.5 + (f - m) * 0.5 / (1.0 - m);
            ink = mix(ink, stops[lo + 1].color, blend);
        }
        ink.a *= c.a;
        return mix(original, phasma_premultiply(ink), u.weight);
    }
    """
}
