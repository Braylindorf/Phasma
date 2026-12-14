// OWNER: Library workstream. Starting points for the Energy effect (`generate.energy`): each look is a
// complete set of the effect's style values (colours, core, glow, tapers, distortion, flicker), so
// choosing one after another leaves nothing of the first behind. It never touches where the core is
// drawn (the source, the line's ends, the start and end offsets) or the seed. Looks made of light
// alone (a neon tube, an arc, a flame) show the light without the layer's own fill, as a glow plugin
// does on a title: they set Composite to Transparent; Classic adds its glow over the layer.
// The values were tuned by eye on a 1080p title (docs/round5: workstream E2); sizes are layer pixels.
import Foundation

public struct EnergyLook: Hashable, Sendable, Identifiable {
    public var name: String
    /// One line saying what it is for.
    public var summary: String
    /// By parameter id: what differs from the effect's defaults.
    public var overrides: [String: PropertyValue]
    public var id: String { name }
}

public enum EnergyLooks {
    public static let effectID = "generate.energy"

    /// The parameters a look owns. A look's `values` names every one of them.
    public static let styleParameterIDs = [
        "coreColor", "glowColor", "coreSize", "glowIntensity", "glowSpread", "glowBias", "startTaper", "endTaper",
        "coreNoiseType", "coreDistortion", "coreNoiseScale", "coreNoiseSpeed",
        "glowNoiseType", "glowDistortion", "glowNoiseScale", "glowNoiseSpeed", "glowDistortionAngle",
        "flickerAmount", "flickerSpeed",
        "glow1Size", "glow2Size", "glow3Size", "glow4Size", "glow1Intensity", "glow2Intensity", "glow3Intensity", "glow4Intensity",
        "composite",
    ]

    private static func rgb(_ r: Double, _ g: Double, _ b: Double) -> PropertyValue { .color(RGBAColor(red: r, green: g, blue: b)) }

    public static let all: [EnergyLook] = [
        EnergyLook(name: "Classic", summary: "A crisp white core with a cool blue glow.", overrides: [:]),
        EnergyLook(name: "Neon", summary: "A sign tube: a steady hot-pink glow with a wide bloom.", overrides: [
            "composite": .choice(1),
            "coreSize": .number(5), "glowIntensity": .number(95), "glowSpread": .number(70), "glowBias": .number(0.85),
            "glow4Intensity": .number(135), "glowColor": rgb(1, 0.075, 0.44),
        ]),
        EnergyLook(name: "Electric", summary: "A thin crackling arc that flickers.", overrides: [
            "composite": .choice(1),
            "coreSize": .number(2.8), "coreNoiseType": .choice(1), "coreDistortion": .number(17), "coreNoiseScale": .number(32),
            "coreNoiseSpeed": .number(1.1), "glowDistortion": .number(6), "glowNoiseScale": .number(34), "glowNoiseSpeed": .number(0.9),
            "glowIntensity": .number(135), "glowSpread": .number(49), "glowBias": .number(1.1),
            "flickerAmount": .number(30), "flickerSpeed": .number(5), "glowColor": rgb(0.08, 0.53, 1),
        ]),
        EnergyLook(name: "Fire", summary: "A burning edge whose glow licks upward.", overrides: [
            "composite": .choice(1),
            "coreSize": .number(3), "coreNoiseType": .choice(2), "coreDistortion": .number(8), "coreNoiseScale": .number(26),
            "coreNoiseSpeed": .number(0.75), "glowNoiseType": .choice(2), "glowDistortion": .number(63), "glowNoiseScale": .number(54),
            "glowNoiseSpeed": .number(0.7), "glowDistortionAngle": .number(-90),
            "glowIntensity": .number(270), "glowSpread": .number(63), "glowBias": .number(1.4),
            "flickerAmount": .number(20), "flickerSpeed": .number(4),
            "coreColor": rgb(1, 0.85, 0.45), "glowColor": rgb(1, 0.29, 0.025),
        ]),
        EnergyLook(name: "Plasma", summary: "A fat violet core with a slow, wavering glow.", overrides: [
            "composite": .choice(1),
            "coreSize": .number(12), "coreDistortion": .number(8), "coreNoiseScale": .number(104), "coreNoiseSpeed": .number(0.45),
            "glowNoiseType": .choice(1), "glowDistortion": .number(42), "glowNoiseScale": .number(72), "glowNoiseSpeed": .number(0.55),
            "glowIntensity": .number(165), "glowSpread": .number(94), "glowBias": .number(0.65),
            "startTaper": .number(12), "endTaper": .number(20), "glowColor": rgb(0.51, 0.17, 1),
        ]),
        EnergyLook(name: "Laser", summary: "A thick, steady beam tapered at both ends. Best on the Line source.", overrides: [
            "composite": .choice(1),
            "coreSize": .number(16), "glowIntensity": .number(155), "glowSpread": .number(69), "glowBias": .number(1.05),
            "startTaper": .number(15), "endTaper": .number(26), "glowColor": rgb(0.08, 1, 0.38),
        ]),
        EnergyLook(name: "Portal", summary: "A ring of unstable light. Best on a closed shape path or mask.", overrides: [
            "composite": .choice(1),
            "coreSize": .number(4), "coreNoiseType": .choice(1), "coreDistortion": .number(9), "coreNoiseScale": .number(50),
            "coreNoiseSpeed": .number(0.7), "glowNoiseType": .choice(1), "glowDistortion": .number(76), "glowNoiseScale": .number(73),
            "glowNoiseSpeed": .number(0.65), "glowIntensity": .number(230), "glowSpread": .number(79), "glowBias": .number(0.78),
            "glow3Intensity": .number(135), "flickerAmount": .number(14),
            "coreColor": rgb(0.76, 0.94, 1), "glowColor": rgb(0.16, 0.64, 1),
        ]),
    ]

    /// The complete values a look writes: every style parameter the effect has, at the effect's
    /// default unless the look overrides it. Empty when the effect isn't registered.
    public static func values(for look: EnergyLook) -> [String: PropertyValue] {
        guard let descriptor = EffectCatalog.descriptor(for: effectID) else { return [:] }
        var values: [String: PropertyValue] = [:]
        for id in styleParameterIDs {
            guard let spec = descriptor.parameter(id) else { continue }
            values[id] = look.overrides[id] ?? spec.defaultValue
        }
        return values
    }
}
