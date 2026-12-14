import Metal
import PhasmaCore

/// Texture-space deformation by an editable mesh or a tensor-product cubic Bézier surface.
struct GridWarpEffect: LayerBoundsEffect {
    static let all = [Self(bezier: false), Self(bezier: true)]
    let descriptor: EffectDescriptor
    let bezier: Bool
    private static let controls = (0..<16).map { "point\($0)" }

    private init(bezier: Bool) {
        self.bezier = bezier
        let points = Self.controls.enumerated().map { index, id in
            PropertySpec.point(id, "Row \(index / 4 + 1), Column \(index % 4 + 1) Offset")
        }
        descriptor = EffectDescriptor(id: bezier ? "distort.bezierWarp" : "distort.meshWarp",
                                      name: bezier ? "Bezier Warp" : "Mesh Warp", category: "Distort", parameters: points)
    }

    func isIdentity(_ params: EffectValues) -> Bool { Self.controls.allSatisfy { vec2($0, in: params) == .zero } }

    func expansion(_ params: EffectValues, sourceBounds: Rect) -> Double {
        paddingOutside(sourceBounds, points: points(sourceBounds, params))
    }

    func expansion(_ params: EffectValues) -> Double {
        Self.controls.reduce(0) {
            let p = vec2($1, in: params)
            return ceil(max($0, abs(p.x), abs(p.y)))
        }
    }

    private func points(_ bounds: Rect, _ params: EffectValues) -> [Vec2] {
        Self.controls.enumerated().map { i, id in
            let offset = vec2(id, in: params)
            let p = Vec2(bounds.x + Double(i % 4) * bounds.width / 3, bounds.y + Double(i / 4) * bounds.height / 3)
            return offset.x.isFinite && offset.y.isFinite ? p + offset : p
        }
    }

    func render(_ input: any MTLTexture, params: EffectValues, in context: EffectContext) throws -> any MTLTexture {
        try render(input, params: params, sourceBounds: context.layerRect, in: context)
    }

    private struct Uniforms {
        var points = InlineArray<16, SIMD2<Float>>(repeating: .zero)
        var source: SIMD4<Float>
        var divisions: UInt32
        var bezier: UInt32
    }

    func render(_ input: any MTLTexture, params: EffectValues, sourceBounds: Rect,
                in context: EffectContext) throws -> any MTLTexture {
        guard !isIdentity(params), !sourceBounds.isEmpty else { return input }
        let divisions = bezier ? 48 : 3
        var u = Uniforms(source: context.effectBoundsUV(sourceBounds), divisions: UInt32(divisions), bezier: bezier ? 1 : 0)
        for (i, position) in points(sourceBounds, params).enumerated() { u.points[i] = context.uv(for: position) }
        let pipeline = try Self.pipeline(context.device)
        let target = try context.makeTexture(width: input.width, height: input.height)
        let encoder = try context.renderPass(into: target, load: .clear)
        defer { encoder.endEncoding() }
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentTexture(input, index: 0)
        withMetalUniforms(u) { encoder.setVertexBytes($0, length: $1, index: 0) }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: divisions * divisions)
        return target
    }

    static func pipeline(_ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.renderPipeline(fragment: "phasma_warp_sample", source: shader, format: RenderDevice.workingFormat,
                                  sourceOver: false, vertex: "phasma_warp_grid")
    }

    private static let shader = """
    struct WarpData { float2 points[16]; float4 source; uint divisions, bezier; };
    static float4 warp_bernstein(float t) {
        float a = 1.0 - t;
        return float4(a * a * a, 3.0 * t * a * a, 3.0 * t * t * a, t * t * t);
    }
    vertex PhasmaVertex phasma_warp_grid(uint id [[vertex_id]], uint quad [[instance_id]],
                                         constant WarpData &u [[buffer(0)]]) {
        const uint2 corner[6] = {uint2(0,0), uint2(1,0), uint2(0,1), uint2(0,1), uint2(1,0), uint2(1,1)};
        uint2 k = uint2(quad % u.divisions, quad / u.divisions) + corner[id];
        float2 uv = float2(k) / float(u.divisions);
        float2 p = 0.0;
        if (u.bezier) {
            // Bernstein basis of a tensor-product cubic Bézier surface.
            float4 x = warp_bernstein(uv.x), y = warp_bernstein(uv.y);
            for (uint j = 0; j < 4; ++j)
                for (uint i = 0; i < 4; ++i)
                    p += u.points[j * 4 + i] * x[i] * y[j];
        } else {
            p = u.points[k.y * 4 + k.x];
        }
        return {float4(2.0 * p.x - 1.0, 1.0 - 2.0 * p.y, 0.0, 1.0),
                mix(u.source.xy, u.source.zw, uv)};
    }
    fragment float4 phasma_warp_sample(PhasmaVertex in [[stage_in]], texture2d<float> src [[texture(0)]],
                                       sampler s [[sampler(0)]]) {
        return src.sample(s, in.uv);
    }
    """
}
