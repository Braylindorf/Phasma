import Metal
import PhasmaCore

/// The full-size plate is averaged once, and the stack is sampled in its original order where it
/// intersects the title's swept ink. Source-over is affine in one varying premultiplied picture
/// outside that rectangle (W3C Compositing and Blending Level 1, §9.1.4).
struct ShutterPair {
    let context: EffectContext
    let raster: PixelSize
    let dummy: any MTLTexture
    let plate: Int
    /// Samples in shutter order, layers in painter order. Nil means zero coverage in that pose.
    let poses: [[LayerPlacement?]]

    func encode(interaction: MTLScissorRect) throws -> any MTLTexture {
        let whole = try context.texture(raster)
        let weight = 1 / Float(poses.count)
        let interior = SIMD4(Float(interaction.x), Float(interaction.y),
                             Float(interaction.x + interaction.width), Float(interaction.y + interaction.height))
        try averagePlate(into: whole, weight: weight, excluding: interior)

        let localSize = PixelSize(width: interaction.width, height: interaction.height)
        let local = try context.texture(localSize)
        let mean = try context.texture(localSize)
        let localPipeline = try pipeline("phasma_shutter_place_offset", over: true)
        let origin = SIMD2(Float(interaction.x), Float(interaction.y))
        for (i, sample) in poses.enumerated() {
            let encoder = try context.renderPass(into: local, load: .clear)
            encoder.setRenderPipelineState(localPipeline)
            encoder.uniforms(origin, index: 1)
            for placement in sample.compactMap({ $0 }) {
                let bounds = placement.bounds
                let localBounds = Rect(x: bounds.x - Double(interaction.x), y: bounds.y - Double(interaction.y),
                                       width: bounds.width, height: bounds.height)
                guard let scissor = localBounds.scissor(in: localSize) else { continue }
                encoder.setScissorRect(scissor)
                placement.bind(to: encoder, dummy: dummy)
                encoder.fullscreen()
            }
            encoder.endEncoding()
            try accumulate(local, into: mean, first: i == 0, weight: weight)
        }
        guard let blit = context.commandBuffer.makeBlitCommandEncoder() else {
            throw PhasmaError("Couldn't combine the shutter's pictures.")
        }
        blit.copy(from: mean, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: localSize.width, height: localSize.height, depth: 1),
                  to: whole, destinationSlice: 0, destinationLevel: 0,
                  destinationOrigin: MTLOrigin(x: interaction.x, y: interaction.y, z: 0))
        blit.endEncoding()
        context.reuseTextureAfterEncoding(local)
        context.reuseTextureAfterEncoding(mean)
        return whole
    }

    private func averagePlate(into target: any MTLTexture, weight: Float, excluding interior: SIMD4<Float>) throws {
        let placements = poses.compactMap { $0[plate] }
        if let source = placements.first?.texture, placements.allSatisfy({ $0.texture === source }) {
            // Ordinary footage: one converted source and one pass. Quantize each contribution
            // in the same order as the rgba16Float shutter targets in the reference stack.
            let average = try pipeline("phasma_shutter_average_placements")
            let encoder = try context.renderPass(into: target)
            encoder.setRenderPipelineState(average)
            encoder.setFragmentTexture(source, index: 0)
            encoder.setFragmentTexture(dummy, index: 1)
            try context.bind(placements.map(\.uniforms), to: encoder, index: 0)
            encoder.uniforms(UInt32(placements.count), index: 1)
            encoder.uniforms(weight, index: 2)
            encoder.uniforms(interior, index: 3)
            encoder.fullscreen()
            encoder.endEncoding()
        } else {
            // A mask or effect can change the source per pose. Keep those textures, with no
            // composition-sized intermediates for them, and blend their samples in shutter order.
            let weighted = try pipeline("phasma_shutter_weighted_placement", additive: true)
            let encoder = try context.renderPass(into: target, load: .clear)
            encoder.setRenderPipelineState(weighted)
            encoder.uniforms(weight, index: 1)
            encoder.uniforms(interior, index: 2)
            for placement in placements {
                guard let scissor = placement.bounds.scissor(in: raster) else { continue }
                encoder.setScissorRect(scissor)
                placement.bind(to: encoder, dummy: dummy)
                encoder.fullscreen()
            }
            encoder.endEncoding()
        }
    }

    private func accumulate(_ sample: any MTLTexture, into mean: any MTLTexture, first: Bool, weight: Float) throws {
        let weighted = try context.pipeline("phasma_weighted", additive: !first)
        let encoder = try context.renderPass(into: mean, load: first ? .dontCare : .load)
        encoder.setRenderPipelineState(weighted)
        encoder.setFragmentTexture(sample, index: 0)
        encoder.uniforms(weight)
        encoder.fullscreen()
        encoder.endEncoding()
    }

    private func pipeline(_ fragment: String, over: Bool = false, additive: Bool = false) throws -> any MTLRenderPipelineState {
        try context.device.renderPipeline(fragment: fragment, source: Self.shader, format: RenderDevice.workingFormat,
                                          sourceOver: over, additive: additive)
    }

    private static let shader = LayerShaders.source + """

    fragment float4 phasma_shutter_place_offset(PhasmaVertex in [[stage_in]], texture2d<float> picture [[texture(0)]],
                                                 texture2d<float> matte [[texture(1)]], sampler s [[sampler(0)]],
                                                 constant Placement &u [[buffer(0)]], constant float2 &origin [[buffer(1)]]) {
        in.position.xy += origin;
        return place(in, picture, matte, s, u);
    }

    static bool shutterInterior(float2 p, float4 r) { return all(p >= r.xy) && all(p < r.zw); }

    fragment float4 phasma_shutter_weighted_placement(PhasmaVertex in [[stage_in]], texture2d<float> picture [[texture(0)]],
                                                      texture2d<float> matte [[texture(1)]], sampler s [[sampler(0)]],
                                                      constant Placement &u [[buffer(0)]], constant float &weight [[buffer(1)]],
                                                      constant float4 &interior [[buffer(2)]]) {
        if (shutterInterior(in.position.xy, interior)) return 0.0;
        return float4(half4(place(in, picture, matte, s, u))) * weight;
    }

    fragment float4 phasma_shutter_average_placements(PhasmaVertex in [[stage_in]], texture2d<float> picture [[texture(0)]],
                                                      texture2d<float> matte [[texture(1)]], sampler s [[sampler(0)]],
                                                      constant Placement *poses [[buffer(0)]], constant uint &count [[buffer(1)]],
                                                      constant float &weight [[buffer(2)]], constant float4 &interior [[buffer(3)]]) {
        if (shutterInterior(in.position.xy, interior)) return 0.0;
        half4 sum(0.0h);
        for (uint i = 0; i < count; ++i) {
            float4 sample = float4(half4(place(in, picture, matte, s, poses[i])));
            sum = half4(float4(sum) + sample * weight);
        }
        return float4(sum);
    }
    """
}
