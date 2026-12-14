import Foundation
import PhasmaCore
import PrismColorCore
import PrismColorMetal
import Synchronization

/// Translate sampled controls to Prism stages. Only the operation sequence enters the
/// pipeline key. Each draw gets a separate inline copy of the sampled coefficients.
struct PrismGrade: Sendable {
    let source: String
    let coefficients: [Float]

    enum Operation: String, Sendable {
        case brightness = "color.brightnessContrast"
        case exposure = "color.exposure"
        case levels = "color.levels"
        case lumetri = "color.lumetri"
        case key = "keying.keylight"
        case spill = "keying.spillSuppressor"
    }

    // One entry per operation, with a fixed number of scalar/color controls. No media or LUTs.
    private static let recent = Mutex<[Operation: (EffectValues, PrismGrade)]>([:])

    static func program(for effect: FragmentEffect, values: EffectValues) throws -> PrismGrade? {
        guard let operation = Operation(rawValue: effect.descriptor.id) else { return nil }
        if let hit = recent.withLock({ $0[operation] }), hit.0 == values { return hit.1 }
        do {
            let result = try PrismGrade(operation, effect: effect, values: values)
            recent.withLock { $0[operation] = (values, result) }
            return result
        } catch {
            throw PhasmaError("Check the settings for “\(effect.descriptor.name)”.")
        }
    }

    // Fixed Rec. 709 definitions, independent of the document's media tags.
    static let working = ColorInfo.rec709.prismSignal.rgbEncoding()!
    static let linear = ColorInfo(transfer: .linear).prismSignal.rgbEncoding()!

    static func light(_ effect: FragmentEffect, _ values: EffectValues) throws -> PrimaryGrade {
        let balance = effect.descriptor.id == LumetriEffect.id
        let temperature = balance ? effect.bounded("temperature", values) / 100 : 0
        let tint = balance ? effect.bounded("tint", values) / 100 : 0
        return try PrimaryGrade(encoding: linear, exposureStops: effect.bounded("exposure", values),
                                contrastMode: .codeValues,
                                temperatureKelvin: temperature == 0 ? nil : 6504 * exp2(-temperature * 0.7),
                                tint: -15 * tint)
    }

    private init(_ operation: Operation, effect: FragmentEffect, values: EffectValues) throws {
        var emitter = MetalStageEmitter()
        var functions = ""
        func add(_ name: String, _ stage: TransformStage) throws {
            let code = try emitter.emit(stage)
            functions += """
                inline float4 \(name)(float3 rgb, device const float *curves) {
                    float4 v = float4(rgb, 0);
                    \(code)
                    return v;
                }

                """
        }
        func number(_ name: String) -> Double { effect.bounded(name, values) }
        func percent(_ name: String) -> Double { number(name) / 100 }
        func vector(_ name: String) -> SIMD3<Double> {
            let value = (values[name] ?? effect.descriptor.parameter(name)?.defaultValue)?.vec3 ?? .zero
            return SIMD3(value.x, value.y, value.z)
        }
        func levels(_ channels: [String]) throws -> TransformStage {
            var slope = SIMD3<Double>.one, offset = SIMD3<Double>.zero, power = SIMD3<Double>.one
            for (i, channel) in channels.enumerated() {
                let black = percent(channel + "InputBlack")
                slope[i] = 1 / max(0.00001, percent(channel + "InputWhite") - black)
                offset[i] = -black * slope[i]
                power[i] = 1 / number(channel + "Gamma")
            }
            return .cdl(try CDLParameters(slope: slope, offset: offset, power: power, style: .clamped))
        }

        let weights = ZoneMasks.rec709Luminance
        switch operation {
        case .brightness:
            try add("brightness", .primaryGrade(PrimaryGrade(encoding: Self.working,
                contrast: exp2(2 * percent("contrast")), contrastMode: .codeValues, pivot: 0.5,
                masterOffset: percent("brightness"))))
        case .levels:
            try add("channelLevels", levels(["r", "g", "b"]))
            try add("masterLevels", levels(["rgb", "rgb", "rgb"]))
        case .exposure:
            try add("lightGrade", .primaryGrade(Self.light(effect, values)))
            try add("gammaGrade", .liftGammaGain(LiftGammaGain(masterGamma: number("gamma"))))
        case .lumetri:
            try add("lightGrade", .primaryGrade(Self.light(effect, values)))
            try add("contrastGrade", .primaryGrade(PrimaryGrade(encoding: Self.working,
                contrast: exp2(percent("contrast")), contrastMode: .codeValues, pivot: 0.5)))
            let gamma = vector("gamma")
            try add("wheels", .liftGammaGain(LiftGammaGain(lift: vector("lift"),
                gamma: SIMD3(max(gamma.x, 0.05), max(gamma.y, 0.05), max(gamma.z, 0.05)), gain: vector("gain"))))
            try add("saturationGrade", .primaryGrade(PrimaryGrade(encoding: Self.working, contrastMode: .codeValues,
                saturation: percent("saturation"), luminanceWeights: weights)))
        case .key, .spill:
            let screen = effect.color("screen", in: values)
            let rgb = SIMD3(screen.red, screen.green, screen.blue)
            // A neutral screen defines no chroma direction. Bypass the key and spill in that case.
            let gamma = operation == .key ? exp2(2 * percent("balance") - 1) : 1
            if let key = try? ChromaKey(key: rgb, clipBlack: 0, clipWhite: 1, edge: .linear, gamma: gamma) {
                if operation == .key { try add("screenKey", .chromaKey(key)) }
                try add("removeSpill", .spillSuppress(SpillSuppression(key: rgb, luminanceWeights: weights,
                    strength: percent(operation == .key ? "despill" : "suppression"), luminanceRestore: 1)))
            } else {
                functions = """
                    inline float4 screenKey(float3 rgb, device const float *) { return float4(rgb, 1); }
                    inline float4 removeSpill(float3 rgb, device const float *) { return float4(rgb, 1); }

                    """
            }
        }
        source = FragmentEffect.common + "\n" + functions + effect.function
        coefficients = emitter.coefficients.isEmpty ? [0] : emitter.coefficients
    }
}
