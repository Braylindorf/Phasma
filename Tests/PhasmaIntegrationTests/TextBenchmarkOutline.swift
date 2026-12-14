import PhasmaCore
import Testing

enum TextBenchmarkOutline {
    static let paragraph = "Every frame is a decision: what to show, what to hold back, and when to let the type breathe. Keep the rhythm in view."

    static func layer(in comp: Composition, document: TextDocument, fillOpacity: Double, halo: Bool) throws -> Layer {
        var wrapped = document
        wrapped.boxSize = Vec2(1344, 320)
        wrapped.justification = .left
        let center = Vec2(Double(comp.size.width) / 2, Double(comp.size.height) / 2)
        var layer = Layer.text(wrapped, name: "Draw-on", position: center - Vec2(672, 160), in: comp)
        var data = try #require(layer.source.text)
        data.outline = TextOutlineAppearance(properties: [
            "end": AnimatedProperty(.number(0), keyframes: [
                Keyframe(time: .zero, value: .number(0)),
                Keyframe(time: comp.duration, value: .number(100)),
            ]),
            "widthEm": .number(0.03),
            "color": .color(RGBAColor(red: 0.38, green: 0.81, blue: 1)),
            "fillOpacity": .number(fillOpacity),
        ])
        layer.source = .text(data)
        if halo {
            var effect = try #require(EffectCatalog.descriptor(for: "stylize.energyHalo")).makeInstance()
            effect.params["radius"] = .number(40)
            effect.params["intensity"] = .number(360)
            effect.params["falloff"] = .number(0.6)
            layer.effects = [effect]
        }
        return layer
    }
}
