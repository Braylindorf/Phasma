import PhasmaCore

// https://lottiefiles.github.io/lottie-docs/effects/
private struct LottieEffect {
    struct Parameter {
        let id: String?
        let name: String
        let type: Int
        let neutral: Double
        let scale: Double
        let offset: Double

        init(_ id: String?, _ name: String, _ type: Int = 0, neutral: Double = 0, scale: Double = 1, offset: Double = 0) {
            self.id = id
            self.name = name
            self.type = type
            self.neutral = neutral
            self.scale = scale
            self.offset = offset
        }

        func decode(_ value: Any, kind: ValueKind) -> PropertyValue? {
            switch kind {
            case .number:
                guard let raw = lottieNumbers(value)?.first else { return nil }
                let number = raw * scale + offset
                return number.isFinite ? .number(number) : nil
            case .choice:
                guard let raw = lottieNumbers(value)?.first, let index = Int(exactly: raw + offset) else { return nil }
                return .choice(index)
            default: return LottiePropertyReader.decode(value, kind: kind)
            }
        }
    }

    let type: Int
    let id: String
    let matchName: String
    let parameters: [Parameter]

    static let definitions: [Self] = [
        .init(type: 20, id: "color.tint", matchName: "ADBE Tint", parameters: [
            .init("mapBlack", "Map Black To", 2), .init("mapWhite", "Map White To", 2), .init("amount", "Amount to Tint")
        ]),
        .init(type: 21, id: "generate.fill", matchName: "ADBE Fill", parameters: [
            .init(nil, "Fill Mask", 10), .init(nil, "All Masks", 7), .init("color", "Color", 2),
            .init(nil, "Invert", 7), .init(nil, "Horizontal Feather"), .init(nil, "Vertical Feather"),
            .init("opacity", "Opacity", scale: 100)
        ]),
        .init(type: 22, id: "generate.stroke", matchName: "ADBE Stroke", parameters: [
            .init(nil, "Path", 7, neutral: 1), .init(nil, "All Masks", 4, neutral: 1),
            .init(nil, "Stroke Sequentially", 4), .init("color", "Color", 2), .init("width", "Brush Size"),
            .init(nil, "Brush Hardness", neutral: 100), .init("opacity", "Opacity", scale: 100),
            .init(nil, "Start"), .init(nil, "End", neutral: 100), .init(nil, "Spacing", neutral: 15),
            .init("mode", "Paint Style", 7, offset: -1)
        ]),
        .init(type: 23, id: "color.tritone", matchName: "ADBE Tritone", parameters: [
            .init("highlights", "Highlights", 2), .init("midtones", "Midtones", 2),
            .init("shadows", "Shadows", 2), .init(nil, "Blend With Original")
        ]),
        .init(type: 25, id: "perspective.dropShadow", matchName: "ADBE Drop Shadow", parameters: [
            .init("color", "Shadow Color", 2), .init("opacity", "Opacity", scale: 100.0 / 255),
            .init("direction", "Direction", 1), .init("distance", "Distance"), .init("softness", "Softness"),
            .init("shadowOnly", "Shadow Only", 4)
        ]),
        .init(type: 29, id: "blur.gaussian", matchName: "ADBE Gaussian Blur 2", parameters: [
            .init("radius", "Blurriness"), .init("axis", "Blur Dimensions", 7, offset: -1), .init("repeatEdge", "Repeat Edge Pixels", 4)
        ])
    ]
}

extension LottiePropertyReader {
    func effects(_ objects: [LottieObject]) -> [EffectInstance] {
        objects.compactMap { object in
            let name = object.string("nm") ?? object.string("mn") ?? "Unknown Effect"
            guard let mapping = LottieEffect.definitions.first(where: {
                object.integer("ty") == $0.type || object.string("mn") == $0.matchName
            }), let descriptor = EffectCatalog.descriptor(for: mapping.id) else {
                warn("The effect “\(name)” was left out because it is unavailable.")
                return nil
            }
            var effect = descriptor.makeInstance()
            effect.name = object.string("nm") ?? descriptor.name
            effect.isEnabled = object["en"] == nil || object.flag("en")
            let parameters = object.objects("ef")
            for (index, parameter) in mapping.parameters.enumerated() where parameters.indices.contains(index) {
                let raw = parameters[index]["v"]
                if let id = parameter.id, let spec = descriptor.parameter(id) {
                    effect.params[id] = read(raw, default: spec.makeProperty()) { parameter.decode($0, kind: spec.kind) }
                } else if let value = raw as? LottieObject,
                          value.flag("a") || value["x"] != nil || lottieNumbers(value["k"])?.first != parameter.neutral {
                    warn("The “\(parameter.name)” setting on “\(name)” was left out.")
                }
            }
            return effect
        }
    }
}

extension LottiePropertyWriter {
    func effects(_ instances: [EffectInstance], layerName: String = "",
                 emitDirectWarning: LottieWarning? = nil) -> [LottieObject] {
        var output: [LottieObject] = []
        output.reserveCapacity(instances.count)
        for effect in instances {
            let descriptor = EffectCatalog.descriptor(for: effect.typeID)
            let displayName = effect.name.isEmpty
                ? (descriptor?.name ?? TextEffects.definition(for: effect.typeID)?.descriptor.name ?? effect.typeID)
                : effect.name
            let isTextEffect = descriptor?.kind == .text
                || TextEffects.definition(for: effect.typeID) != nil
                || effect.typeID.hasPrefix("text.")
            if isTextEffect {
                let message = "The text animation “\(displayName)” on “\(layerName)” was left out of the Lottie file."
                if let emitDirectWarning { emitDirectWarning(message) } else { warn(message) }
                continue
            }
            if effect.typeID == "generate.energy" {
                let message = "The effect “\(displayName)” on “\(layerName)” was left out of the Lottie file."
                if let emitDirectWarning { emitDirectWarning(message) } else { warn(message) }
                continue
            }
            guard let mapping = LottieEffect.definitions.first(where: { $0.id == effect.typeID }) else {
                warn("The effect “\(displayName)” was left out.")
                continue
            }
            let parameters: [LottieObject] = mapping.parameters.enumerated().map { index, parameter in
                let matchName = mapping.matchName + "-" + String(("000" + String(index + 1)).suffix(4))
                var object: LottieObject = ["ty": parameter.type, "nm": parameter.name, "mn": matchName, "ix": index + 1]
                let property = parameter.id.flatMap { effect.params[$0] ?? descriptor?.parameter($0)?.makeProperty() }
                if let property, parameter.scale != 1 || parameter.offset != 0 {
                    object["v"] = write(property) { value in
                        if let index = value.choice { return Double(index) - parameter.offset }
                        return ((value.number ?? 0) - parameter.offset) / parameter.scale
                    }
                } else if let property {
                    object["v"] = write(property)
                } else {
                    object["v"] = ["a": 0, "k": parameter.neutral]
                }
                return object
            }
            output.append(["ty": mapping.type, "nm": effect.name, "mn": mapping.matchName, "ix": output.count + 1,
                           "en": effect.isEnabled ? 1 : 0, "np": parameters.count, "ef": parameters])
        }
        return output
    }
}
