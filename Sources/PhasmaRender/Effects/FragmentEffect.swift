import Foundation
import Metal
import PhasmaCore

typealias EffectValues = [String: PropertyValue]

extension PropertySpec {
    static func fx(_ id: String, _ name: String, _ value: Double, _ range: ClosedRange<Double>,
                   _ unit: PropertyUnit = .none, slider: ClosedRange<Double>? = nil, group: String? = nil) -> Self {
        .number(id, name, default: value, min: range.lowerBound, max: range.upperBound, slider: slider, unit: unit, group: group)
    }

    static func pct(_ id: String, _ name: String, _ value: Double = 100,
                    _ range: ClosedRange<Double> = 0...100, group: String? = nil) -> Self {
        .fx(id, name, value, range, .percent, group: group)
    }

    static func px(_ id: String, _ name: String, _ value: Double, _ range: ClosedRange<Double> = 0...1000,
                   slider: ClosedRange<Double>? = nil, group: String? = nil) -> Self {
        .fx(id, name, value, range, .pixels, slider: slider, group: group)
    }

    static func point(_ id: String, _ name: String, _ x: Double = 0, _ y: Double = 0, group: String? = nil) -> Self {
        .vec2(id, name, default: Vec2(x, y), unit: .pixels, spatial: true, group: group)
    }

    static func angle(_ id: String, _ name: String, _ value: Double = 0) -> Self {
        .number(id, name, default: value, min: -360000, max: 360000, slider: -180...180, unit: .degrees)
    }

    static func mode(_ id: String, _ name: String, _ options: [String], _ index: Int = 0, group: String? = nil) -> Self {
        .init(id: id, name: name, kind: .choice, defaultValue: .choice(index), choices: options, group: group)
    }

    static func flag(_ id: String, _ name: String, _ value: Bool) -> Self {
        .init(id: id, name: name, kind: .bool, defaultValue: .bool(value))
    }
}

extension LayerEffect {
    func bounded(_ id: String, _ params: EffectValues) -> Double {
        let spec = descriptor.parameter(id)
        let value = params[id]?.number ?? spec?.defaultValue.number ?? 0
        guard value.isFinite else { return spec?.defaultValue.number ?? 0 }
        guard let range = spec?.range else { return value }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

/// Optional secondary picture for effects that read an isolated layer. The compositor supplies a
/// working-format premultiplied texture aligned to the primary input's layer rect.
public protocol LayerInputEffect: LayerEffect {
    /// Identifier of the descriptor's layer-valued property.
    var inputParameterID: String { get }

    /// Draws using an aligned secondary texture, or returns the input when the map is unavailable.
    func render(_ input: any MTLTexture, layerInput: (any MTLTexture)?, params: [String: PropertyValue],
                in context: EffectContext) throws -> any MTLTexture
}

extension LayerInputEffect {
    public func render(_ input: any MTLTexture, params: [String: PropertyValue], in context: EffectContext) throws -> any MTLTexture {
        try render(input, layerInput: nil, params: params, in: context)
    }
}

/// An effect whose repeat boundary or expansion depends on the unpadded source bounds. The
/// compositor can provide these bounds in layer pixels when it knows them.
public protocol LayerBoundsEffect: LayerEffect {
    /// Bounds-aware padding for the effect stack, in layer pixels.
    func expansion(_ params: [String: PropertyValue], sourceBounds: Rect) -> Double

    /// Draws on the usual padded texture with the source boundary supplied separately.
    func render(_ input: any MTLTexture, params: [String: PropertyValue], sourceBounds: Rect,
                in context: EffectContext) throws -> any MTLTexture
}

/// A fullscreen shader with named bindings generated from the effect's descriptor. Each pass gets
/// its own entry point, so pixels pay only for the bindings and math that effect uses.
struct FragmentEffect: LayerBoundsEffect {
    struct Uniforms {
        var slots: InlineArray<24, SIMD4<Float>> = .init(repeating: .zero)
        var geometry: SIMD4<Float> = .zero
        var bounds: SIMD4<Float> = SIMD4(0,0,1,1)
        var clock: SIMD4<Float> = .zero
        var tickBits: SIMD2<UInt32> = .zero
    }

    let descriptor: EffectDescriptor
    let fragment: String
    let function: String
    private let identity: @Sendable (FragmentEffect, EffectValues) -> Bool
    private let padding: @Sendable (FragmentEffect, EffectValues) -> Double
    private let boundsPadding: (@Sendable (FragmentEffect, EffectValues, Rect) -> Double)?

    init(_ id: String, _ name: String, _ category: String, _ parameters: [PropertySpec],
         usesTime: Bool = false,
         identity: @escaping @Sendable (FragmentEffect, EffectValues) -> Bool = { _, _ in false },
         expansion: @escaping @Sendable (FragmentEffect, EffectValues) -> Double = { _, _ in 0 },
         boundsExpansion: (@Sendable (FragmentEffect, EffectValues, Rect) -> Double)? = nil,
         body: String) {
        let specs: [PropertySpec] = parameters.map { original in
            var spec = original
            spec.isAnimatable = true
            return spec
        } + [.pct("blend", "Blend With Original", 0)]
        precondition(specs.count <= 24)
        descriptor = .init(id: id, name: name, category: category, parameters: specs, usesTime: usesTime)
        fragment = "phasma_fx_" + id.replacingOccurrences(of: ".", with: "_")
        self.identity = identity
        padding = expansion
        boundsPadding = boundsExpansion
        let bindings = specs.enumerated().compactMap { index, spec -> String? in
            let slot = "u.values[\(index)]"
            return switch spec.kind {
            case .number: "float p_\(spec.id) = \(slot).x;"
            case .choice: "int p_\(spec.id) = int(\(slot).x);"
            case .bool: "bool p_\(spec.id) = \(slot).x != 0;"
            case .color: "float4 p_\(spec.id) = \(slot);"
            case .vec2: "float2 p_\(spec.id) = \(slot).xy;"
            case .vec3: "float3 p_\(spec.id) = \(slot).xyz;"
            default: nil
            }
        }.joined(separator: "\n")
        let mapDeclaration = specs.contains { $0.kind == .layer } ? "texture2d<float> map [[texture(1)]]," : ""
        let grade = PrismGrade.Operation(rawValue: id) == nil ? "" : "device const float *grade [[buffer(1)]],"
        function = """
        fragment float4 \(fragment)(PhasmaVertex in [[stage_in]], texture2d<float> src [[texture(0)]],
            \(mapDeclaration) \(grade) sampler s [[sampler(0)]], constant FXUniforms &u [[buffer(0)]]) {
            \(bindings)
            float2 uv = in.uv;
            float2 dimensions = float2(src.get_width(), src.get_height());
            float2 span = u.geometry.zw;
            float2 xy = u.geometry.xy + uv * span;
            float pixel = 1.0 / u.clock.x;
            float4 original = src.read(uint2(in.position.xy));
            float4 result = original;
            \(body)
            return mix(result, original, p_blend);
        }
        """
    }

    func isIdentity(_ params: EffectValues) -> Bool { bounded("blend", params) >= 100 || identity(self, params) }
    func expansion(_ params: EffectValues) -> Double { isIdentity(params) ? 0 : max(0, padding(self, params)) }

    func expansion(_ params: EffectValues, sourceBounds: Rect) -> Double {
        if isIdentity(params) { return 0 }
        return max(0, boundsPadding?(self, params, sourceBounds) ?? padding(self, params))
    }

    func render(_ input: any MTLTexture, params: EffectValues, in context: EffectContext) throws -> any MTLTexture {
        try render(input, secondary: nil, params: params, in: context)
    }

    func render(_ input: any MTLTexture, params: EffectValues, sourceBounds: Rect,
                in context: EffectContext) throws -> any MTLTexture {
        try render(input, secondary: nil, params: params, sourceBounds: sourceBounds, in: context)
    }

    func render(_ input: any MTLTexture, secondary: (any MTLTexture)?, params: EffectValues,
                sourceBounds: Rect? = nil, in context: EffectContext) throws -> any MTLTexture {
        if isIdentity(params) { return input }
        if secondary == nil && descriptor.parameters.contains(where: { $0.kind == .layer }) { return input }
        let grade = try PrismGrade.program(for: self, values: params)
        let source = grade?.source ?? FragmentSources.byID[descriptor.id] ?? Self.common + function
        let pipeline = try context.device.pipeline(fragment: fragment, source: source)
        let rect = context.layerRect
        let scale = max(Float(context.renderScale), 0.00001)
        var uniforms = Uniforms()
        uniforms.geometry = SIMD4(Float(rect.x), Float(rect.y),
                                  rect.width > 0 ? Float(rect.width) : Float(input.width) / scale,
                                  rect.height > 0 ? Float(rect.height) : Float(input.height) / scale)
        if let sourceBounds, rect.width > 0 && rect.height > 0 {
            uniforms.bounds = context.effectBoundsUV(sourceBounds)
        }
        if descriptor.usesTime {
            let time = context.layerTime
            let ticks = UInt64(bitPattern: time.ticks)
            uniforms.tickBits = SIMD2(UInt32(truncatingIfNeeded: ticks), UInt32(ticks >> 32))
            uniforms.clock.y = Float(time.seconds)
        }
        uniforms.clock.x = scale
        for (index, spec) in descriptor.parameters.enumerated() {
            let value = params[spec.id] ?? spec.defaultValue
            switch spec.kind {
            case .number:
                let factor: Double = switch spec.unit {
                case .percent: 0.01
                case .degrees: .pi / 180
                default: 1
                }
                uniforms.slots[index].x = Float(bounded(spec.id, params) * factor)
            case .choice:
                let choice = value.choice ?? spec.defaultValue.choice ?? 0
                uniforms.slots[index].x = Float(spec.choices.indices.contains(choice) ? choice : spec.defaultValue.choice ?? 0)
            case .bool:
                uniforms.slots[index].x = (value.bool ?? spec.defaultValue.bool ?? false) ? 1 : 0
            case .color:
                let c = value.color ?? spec.defaultValue.color ?? .white
                uniforms.slots[index] = SIMD4(Float(c.red), Float(c.green), Float(c.blue), Float(c.alpha))
            case .vec2:
                let p = value.vec2 ?? spec.defaultValue.vec2 ?? .zero
                let point = spec.unit == .pixels && rect.width > 0 && rect.height > 0
                    ? context.uv(for: p) : SIMD2(Float(p.x), Float(p.y))
                uniforms.slots[index] = SIMD4(point.x, point.y, 0, 0)
            case .vec3:
                let v = value.vec3 ?? spec.defaultValue.vec3 ?? .zero
                uniforms.slots[index] = SIMD4(Float(v.x), Float(v.y), Float(v.z), 0)
            default: break
            }
        }
        if let grade {
            let target = try context.makeTexture(width: input.width, height: input.height)
            let encoder = try context.renderPass(into: target)
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentTexture(input, index: 0)
            encoder.setFragmentSamplerState(context.device.linearSampler, index: 0)
            encoder.uniforms(uniforms)
            try context.bind(grade.coefficients, to: encoder, index: 1)
            encoder.fullscreen()
            encoder.endEncoding()
            return target
        }
        let inputs = secondary.map { [input, $0] } ?? [input]
        return try context.run(pipeline, inputs: inputs, uniforms: uniforms)
    }

    static let common = """
    struct FXUniforms {
        float4 values[24];
        float4 geometry;
        float4 bounds;
        float4 clock;
        uint2 tickBits;
    };
    constexpr sampler fx_zero(address::clamp_to_zero, filter::linear);
    constexpr sampler fx_repeat(address::repeat, filter::linear);
    constant float fx_pi = 3.14159265359;
    static inline bool fx_inside(float2 uv, float4 bounds) {
        return all(uv >= bounds.xy) && all(uv <= bounds.zw);
    }
    static inline float2 fx_edge(float2 uv, float4 bounds, float2 dimensions) {
        float2 inset = min(0.5/dimensions,0.5*(bounds.zw-bounds.xy));
        return clamp(uv,bounds.xy+inset,bounds.zw-inset);
    }
    static inline float4 fx_over(float4 front, float4 back) { return front + back * (1.0 - front.a); }
    static inline float4 fx_color(float4 color, float coverage) {
        color.a *= saturate(coverage);
        return phasma_premultiply(color);
    }
    static inline float2 fx_rotate(float2 p, float a) {
        float c = cos(a), s = sin(a);
        return float2(c*p.x-s*p.y, s*p.x+c*p.y);
    }
    static inline float fx_ramp(float lo, float hi, float x) {
        return hi > lo ? smoothstep(lo, hi, x) : step(lo, x);
    }
    static inline uint fx_hash(uint v) {
        v ^= v >> 16; v *= 0x7feb352dU; v ^= v >> 15; v *= 0x846ca68bU; return v ^ (v >> 16);
    }
    static inline float fx_random(int2 p, uint seed) {
        return float(fx_hash(uint(p.x) ^ fx_hash(uint(p.y) ^ seed)) >> 8) / 16777216.0;
    }
    static inline float fx_noise(float2 p, uint seed) {
        int2 cell = int2(floor(p));
        float2 f = fract(p); f = f*f*(3.0-2.0*f);
        return mix(mix(fx_random(cell, seed), fx_random(cell + int2(1,0), seed), f.x),
                   mix(fx_random(cell + int2(0,1), seed), fx_random(cell + int2(1,1), seed), f.x), f.y);
    }
    static inline float fx_channel(float4 straight, int channel) {
        switch (channel) {
            case 0: return straight.r;
            case 1: return straight.g;
            case 2: return straight.b;
            case 3: return straight.a;
            case 4: return phasma_luma(straight.rgb);
            case 5: return 0.0;
            default: return 1.0;
        }
    }
    """
}

struct MapFragmentEffect: LayerInputEffect {
    let effect: FragmentEffect
    let inputParameterID: String
    var descriptor: EffectDescriptor { effect.descriptor }

    func isIdentity(_ params: EffectValues) -> Bool {
        params[inputParameterID]?.layerID == nil || effect.isIdentity(params)
    }

    func expansion(_ params: EffectValues) -> Double {
        isIdentity(params) ? 0 : effect.expansion(params)
    }

    func render(_ input: any MTLTexture, layerInput: (any MTLTexture)?, params: EffectValues,
                in context: EffectContext) throws -> any MTLTexture {
        guard !isIdentity(params), let layerInput else { return input }
        return try effect.render(input, secondary: layerInput, params: params, in: context)
    }
}


extension EffectContext {
    func effectBoundsUV(_ bounds: Rect) -> SIMD4<Float> {
        let lo = uv(for: Vec2(bounds.x,bounds.y))
        let hi = uv(for: Vec2(bounds.x+bounds.width,bounds.y+bounds.height))
        return SIMD4(lo.x,lo.y,hi.x,hi.y)
    }
}

func paddingOutside(_ rect: Rect, points: [Vec2]) -> Double {
    var padding = 0.0
    for p in points {
        padding = max(padding, rect.x-p.x, rect.y-p.y, p.x-rect.x-rect.width, p.y-rect.y-rect.height)
    }
    return max(0,padding.rounded(.up))
}
