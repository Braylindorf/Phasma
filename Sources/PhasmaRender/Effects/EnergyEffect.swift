import Foundation
import Metal
import PhasmaCore
import simd

/// Linear-light emission from editable layer-space contours.
struct EnergyEffect: LayerBoundsEffect {
    static let id = "generate.energy"
    private static let noiseTypes = ["Smooth", "Fractal", "Ridge"]

    let descriptor: EffectDescriptor = {
        var descriptor = Self.baseDescriptor
        // Still unless something with an amount is also moving: a static look keeps its key.
        descriptor.timeGates = [["coreDistortion", "coreNoiseSpeed"], ["glowDistortion", "glowNoiseSpeed"], ["flickerAmount", "flickerSpeed"]]
        return descriptor
    }()

    private static let baseDescriptor = EffectDescriptor(id: Self.id, name: "Energy", category: "Generate", parameters: [
        .mode("coreSource", "Core Source", ["Text & Shape Paths", "Masks", "Line"], group: "Core"),
        .point("startPoint", "Line Start", group: "Core"),
        .point("endPoint", "Line End", 256, 0, group: "Core"),
        .color("coreColor", "Core Color", default: .white, group: "Core"),
        .px("coreSize", "Core Size", 3, 0...128, group: "Core"),
        .pct("startOffset", "Start Offset", 0, group: "Trim"),
        .pct("endOffset", "End Offset", 100, group: "Trim"),
        .pct("startTaper", "Start Taper", 0, group: "Trim"),
        .pct("endTaper", "End Taper", 0, group: "Trim"),
        .mode("trimOrder", "Trim Order", ["Simultaneous", "Sequential"], group: "Trim"),
        .color("glowColor", "Glow Color", default: RGBAColor(red: 0.25, green: 0.8, blue: 1), group: "Glow"),
        .pct("glowIntensity", "Glow Intensity", 150, 0...800, group: "Glow"),
        .px("glowSpread", "Glow Spread", 48, 0...512, group: "Glow"),
        .fx("glowBias", "Glow Bias", 1.5, 0.25...4, group: "Glow"),
    ] + [12.5, 25, 50, 100].enumerated().flatMap { index, radius -> [PropertySpec] in
        let n = index + 1
        return [
            .pct("glow\(n)Size", "Glow \(n) Size", radius, 0...200, group: "Glow Layers"),
            .pct("glow\(n)Intensity", "Glow \(n) Intensity", 100, 0...400, group: "Glow Layers"),
        ]
    } + [
        .mode("coreNoiseType", "Core Noise Type", Self.noiseTypes, group: "Distortion"),
        .px("coreDistortion", "Core Distortion", 0, 0...128, group: "Distortion"),
        .px("coreNoiseScale", "Core Wavelength", 32, 1...1024, group: "Distortion"),
        .fx("coreNoiseSpeed", "Core Noise Speed", 1, -20...20, group: "Distortion"),
        .mode("glowNoiseType", "Glow Noise Type", Self.noiseTypes, group: "Distortion"),
        .px("glowDistortion", "Glow Distortion", 0, 0...128, group: "Distortion"),
        .px("glowNoiseScale", "Glow Wavelength", 64, 1...1024, group: "Distortion"),
        .fx("glowNoiseSpeed", "Glow Noise Speed", 0.5, -20...20, group: "Distortion"),
        .fx("glowDistortionAngle", "Flow Direction", -90, -360000...360000, .degrees,
            slider: -180...180, group: "Distortion"),
        .pct("flickerAmount", "Flicker Amount", 0, group: "Flicker"),
        .fx("flickerSpeed", "Flicker Speed (Hz)", 6, 0...30, group: "Flicker"),
        .fx("seed", "Seed", 1, 0...65535),
        .mode("composite", "Composite", ["Add Over", "Transparent", "Alpha Matte"]),
    ], usesTime: true, summary: "Draw a glowing core along text, shapes, masks, or a line.",
       contourInput: EffectContourInput(sourceParameterID: "coreSource", lineStartParameterID: "startPoint", lineEndParameterID: "endPoint"))

    var prefersLinearInput: Bool { true }

    private func draws(_ params: EffectValues) -> Bool {
        guard let path = params["contours"]?.path, path.contours.contains(where: { $0.segmentCount > 0 }) else { return false }
        return bounded("coreSize", params) > 0 && bounded("endOffset", params) > bounded("startOffset", params)
    }

    func isIdentity(_ params: EffectValues) -> Bool {
        composite(params) == 0 && !draws(params)
    }

    private func composite(_ params: EffectValues) -> UInt32 {
        let value = choice("composite", in: params)
        return (1...2).contains(value) ? UInt32(value) : 0
    }

    private func lobes(_ params: EffectValues) -> [EnergyGlow.Lobe] {
        let spread = bounded("glowSpread", params)
        let intensity = bounded("glowIntensity", params) / 100
        guard intensity > 0, color("glowColor", in: params).alpha > 0 else { return [] }
        let bias = bounded("glowBias", params)
        let weights = (0..<4).map { exp2(-bias * Double($0)) }
        let gain = intensity / weights.reduce(0, +)
        return weights.enumerated().compactMap { i, weight in
            let radius = spread * bounded("glow\(i + 1)Size", params) / 100
            let amplitude = gain * weight * bounded("glow\(i + 1)Intensity", params) / 100
            return amplitude > 0 ? EnergyGlow.Lobe(radius: radius, gain: Float(amplitude)) : nil
        }
    }

    func expansion(_ params: EffectValues) -> Double {
        guard draws(params) else { return 0 }
        let lobes = lobes(params)
        let core = bounded("coreDistortion", params)
        let glow = lobes.isEmpty ? 0 : bounded("glowDistortion", params) + 4 * (lobes.map(\.radius).max() ?? 0)
        return ceil(bounded("coreSize", params) / 2 + core + glow) + 2
    }

    func expansion(_ params: EffectValues, sourceBounds: Rect) -> Double {
        let reach = expansion(params)
        guard reach > 0, let path = params["contours"]?.path else { return 0 }
        let extents = path.controlBounds.expanded(by: reach)
        // Only expand the original raster by the extra reach beyond its edges.
        return paddingOutside(sourceBounds, points: [Vec2(extents.minX, extents.minY), Vec2(extents.maxX, extents.maxY)])
    }

    func render(_ input: any MTLTexture, params: EffectValues, sourceBounds: Rect,
                in context: EffectContext) throws -> any MTLTexture {
        try render(input, params: params, in: context)
    }

    func render(_ input: any MTLTexture, params: EffectValues, in context: EffectContext) throws -> any MTLTexture {
        let mode = composite(params)
        func empty() throws -> any MTLTexture {
            guard mode != 0 else { return input }
            let clear = try context.makeTexture(width: input.width, height: input.height)
            try context.clear(clear)
            return clear
        }

        guard draws(params), let path = params["contours"]?.path else { return try empty() }
        let seed = UInt64(bounded("seed", params).rounded())
        let seconds = context.layerTime.seconds
        func noise(_ prefix: String, seed: UInt64) -> EnergyNoise {
            let amount = bounded(prefix + "Distortion", params)
            let speed = bounded(prefix + "NoiseSpeed", params)
            return EnergyNoise(amount: amount, wavelength: bounded(prefix + "NoiseScale", params),
                               phase: amount > 0 && speed != 0 ? seconds * speed : 0, seed: seed,
                               kind: EnergyNoise.Kind(rawValue: choice(prefix + "NoiseType", in: params)) ?? .smooth)
        }
        let coreNoise = noise("core", seed: seed)
        let lobes = lobes(params)
        let glowNoise = noise("glow", seed: seed ^ 0x95f2_bea3)
        let style = EnergyStroke.Style(radius: bounded("coreSize", params) / 2,
                                       trim: SIMD4(bounded("startOffset", params), bounded("endOffset", params),
                                                   bounded("startTaper", params), bounded("endTaper", params)) / 100,
                                       sequential: choice("trimOrder", in: params) == 1)
        let shiftedGlow = !lobes.isEmpty && glowNoise.amount > 0
        // Keep the scratch rectangle independent of trim and time so a moving end or a flicker
        // never rephases the pyramid or changes the texture pool's allocation classes.
        let bounds = path.controlBounds.expanded(by: style.radius + coreNoise.amount +
                                                (shiftedGlow ? glowNoise.amount : 0) + 1 / context.renderScale)
        let glow = try EnergyGlow(context: context, input: input)
        guard let core = try glow.coverage(path, bounds: bounds, style: style, noise: coreNoise) else {
            return try empty()
        }
        let emission = shiftedGlow
            ? try glow.warp(core, noise: glowNoise, angle: bounded("glowDistortionAngle", params))
            : core

        let flicker = bounded("flickerAmount", params) / 100
        let speed = bounded("flickerSpeed", params)
        let modulation = flicker > 0
            ? 1 - flicker * (0.5 - 0.5 * EnergyNoise.flicker(speed == 0 ? 0 : seconds * speed, seed: seed))
            : 1
        return try glow.combine(core: core, emission: emission, lobes: lobes,
                                coreColor: WorkingColor.light(color("coreColor", in: params).renderVector),
                                glowColor: WorkingColor.light(color("glowColor", in: params).renderVector),
                                intensity: Float(modulation), coreRadius: style.radius, composite: mode)
    }
}
