import Foundation
import Metal
import PhasmaCore

/// A stateless, GPU-instanced particle generator on the layer's clock.
struct ParticleEffect: LayerEffect {
    let descriptor = EffectDescriptor(id: "generate.particles", name: "Particle Generator", category: "Generate", parameters: [
        .point("emitter", "Emitter Position", 100, 100), .point("emitterSize", "Emitter Size", 10, 10),
        .fx("birthRate", "Particles per Second", 80, 0...4096), .fx("life", "Lifetime (Seconds)", 1.5, 0.01...15),
        .angle("direction", "Direction", -90), .fx("spread", "Spread", 60, 0...360, .degrees),
        .px("velocity", "Speed (Pixels per Second)", 90), .point("gravity", "Gravity (Pixels per Second Squared)", 0, 120),
        .px("startSize", "Birth Size", 8, 0...512), .px("endSize", "Death Size", 2, 0...512),
        .color("startColor", "Birth Color", default: RGBAColor(red: 1, green: 0.75, blue: 0.15)),
        .color("endColor", "Death Color", default: RGBAColor(red: 1, green: 0.2, blue: 0, alpha: 0)),
        .fx("seed", "Random Seed", 0, 0...4_294_967_295), .flag("particlesOnly", "Particles Only", false),
    ], usesTime: true)

    func isIdentity(_ params: EffectValues) -> Bool { bounded("birthRate", params) == 0 && !bool("particlesOnly", in: params) }

    private struct Emitter {
        var region, birthColor, deathColor: SIMD4<Float>
        var motion, life: SIMD4<Float>
        var grid: SIMD4<Float>
        var acceleration: SIMD2<Float>
        var lastHigh, lastLow, seed, count: UInt32
    }

    func render(_ input: any MTLTexture, params: EffectValues, in context: EffectContext) throws -> any MTLTexture {
        if isIdentity(params) { return input }
        let rate = bounded("birthRate", params), life = bounded("life", params)
        let now = context.layerTime.seconds
        let clock = rate * now
        let whole = floor(clock)
        let live = rate > 0 && now >= 0 ? min(whole + 1, ceil(rate * life) + 1) : 0
        // MediaTime is Int64 ticks. At our maximum birth rate its index still fits a UInt64.
        let newest = UInt64(max(whole, 0))
        let origin = vec2("emitter", in: params), span = vec2("emitterSize", in: params)
        let gravity = vec2("gravity", in: params)
        let u = Emitter(region: SIMD4(Float(origin.x), Float(origin.y), Float(abs(span.x)), Float(abs(span.y))),
                        birthColor: color("startColor", in: params).renderVector, deathColor: color("endColor", in: params).renderVector,
                        motion: SIMD4(Float(bounded("direction", params) * .pi / 180), Float(bounded("spread", params) * .pi / 180),
                                      Float(bounded("velocity", params)), Float(rate)),
                        life: SIMD4(Float(clock - whole), Float(life), Float(bounded("startSize", params)), Float(bounded("endSize", params))),
                        grid: context.layerRect.isEmpty ? SIMD4(0, 0, Float(input.width), Float(input.height)) : context.layerRect.renderVector,
                        acceleration: SIMD2(Float(gravity.x), Float(gravity.y)), lastHigh: UInt32(truncatingIfNeeded: newest >> 32),
                        lastLow: UInt32(truncatingIfNeeded: newest), seed: UInt32(bounded("seed", params).rounded()), count: UInt32(live))
        let target = try context.makeTexture(width: input.width, height: input.height)
        let pipeline = try Self.pipeline(context.device)
        let copy = try context.device.pipeline(fragment: "phasma_copy_fragment", source: "")
        let encoder = try context.renderPass(into: target, load: .clear)
        defer { encoder.endEncoding() }
        if !bool("particlesOnly", in: params) {
            encoder.setRenderPipelineState(copy)
            encoder.setFragmentTexture(input, index: 0)
            encoder.fullscreen()
        }
        if live > 0 {
            encoder.setRenderPipelineState(pipeline)
            withMetalUniforms(u) { encoder.setVertexBytes($0, length: $1, index: 0) }
            // Old particles are drawn first. Every birth is reproducible in isolation.
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: Int(live))
        }
        return target
    }

    static func pipeline(_ device: RenderDevice) throws -> any MTLRenderPipelineState {
        try device.renderPipeline(fragment: "phasma_particle_fragment", source: shader, format: RenderDevice.workingFormat,
                                  sourceOver: true, vertex: "phasma_particle_vertex")
    }

    private static let shader = """
    struct Emitter {
        float4 region, birthColor, deathColor, motion, life, grid;
        float2 acceleration;
        uint lastHigh, lastLow, seed, count;
    };
    struct ParticleVertex {
        float4 position [[position]];
        float2 uv;
        float4 color [[flat]];
    };
    // SplitMix-style integer avalanche on the two words of a birth index.
    static uint particle_hash(uint x) {
        x ^= x >> 16; x *= 0x7feb352du;
        x ^= x >> 15; x *= 0x846ca68bu;
        return x ^ (x >> 16);
    }
    static float particle_unit(uint x) { return float(particle_hash(x) >> 8) / 16777216.0; }
    vertex ParticleVertex phasma_particle_vertex(uint vid [[vertex_id]], uint instance [[instance_id]],
                                                  constant Emitter &u [[buffer(0)]]) {
        uint back = u.count - 1 - instance;
        uint low = u.lastLow - back, high = u.lastHigh - uint(back > u.lastLow);
        uint random = particle_hash(low ^ particle_hash(high ^ u.seed));
        float age = (u.life.x + float(back)) / u.motion.w;
        float t = age / u.life.y;
        float2 q = float2(vid & 1, vid >> 1) * 2.0 - 1.0;
        float2 spawn = u.region.xy + u.region.zw * (float2(particle_unit(random), particle_unit(random + 1)) - 0.5);
        float angle = u.motion.x + u.motion.y * (particle_unit(random + 2) - 0.5);
        float speed = u.motion.z * mix(0.5, 1.0, particle_unit(random + 3));
        float2 p = spawn + age * speed * float2(cos(angle), sin(angle)) + 0.5 * age * age * u.acceleration;
        p += q * (0.5 * mix(u.life.z, u.life.w, saturate(t)));
        p = 2.0 * (p - u.grid.xy) / u.grid.zw - 1.0;
        float4 color = mix(u.birthColor, u.deathColor, saturate(t));
        if (t >= 1.0) color.a = 0.0;
        return {float4(p.x, -p.y, 0.0, 1.0), q, color};
    }
    fragment float4 phasma_particle_fragment(ParticleVertex in [[stage_in]]) {
        float r = length(in.uv);
        float w = max(fwidth(r), 1e-5);
        float4 c = in.color;
        c.a *= saturate((1.0 - r) / w + 0.5);
        return phasma_premultiply(c);
    }
    """
}
