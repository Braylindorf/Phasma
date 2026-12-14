import Foundation
import PhasmaCore
import PhasmaExpressions

struct LiteralReadAddress: Hashable {
    let composition: UUID
    let read: LiteralControlRead
}

struct ControlSampleAddress: Hashable {
    let property: PropertyAddress
    let time: MediaTime
}

extension Evaluation {
    func controlKey(_ inputs: ControlExpressionInputs, source: String, context: ExpressionContext) -> ContentKey? {
        // These are the only result types of the arithmetic subset that can use
        // this cache, including Boolean results on a checkbox control itself.
        switch context.value {
        case .number, .vec2, .vec3, .color, .bool: break
        default: return nil
        }
        let comp = context.address.compositionID
        let time = MediaTime(seconds: context.time)
        var key = ContentHasher()
        key.combine(source)
        key.combine(context.value)
        key.combine(context.address.path == .position) // Position accepts a dropped z.
        if case .bool = context.value { key.combine(isCheckboxControl(context.address)) }
        if inputs.usesTime { key.combine(context.time) }
        for read in inputs.reads {
            guard let address = resolveControl(read, in: comp),
                  let value = controlValue(at: ControlSampleAddress(property: address, time: time)) else { return nil }
            key.combine(value)
        }
        return key.finalize()
    }

    private func resolveControl(_ read: LiteralControlRead, in compositionID: UUID) -> PropertyAddress? {
        let key = LiteralReadAddress(composition: compositionID, read: read)
        if let cached = literalReads[key] { return cached }
        let layer = switch read.layer {
        case .named(let name): self.layer(in: compositionID, named: name)
        case .index(let index): self.layer(in: compositionID, index: index)
        }
        let address = layer.flatMap { property(of: $0, steps: ["effects", read.effect, read.parameter]) }
        let control = address.flatMap { address -> PropertyAddress? in
            guard let comp = index.compositions[compositionID], let model = index.layer(address.layerID, in: comp),
                  address.path.components.count == 3,
                  let effect = model.effects.first(where: { $0.id.uuidString == address.path.components[1] }),
                  EffectCatalog.descriptor(for: effect.typeID)?.kind == .control else { return nil }
            return address
        }
        literalReads[key] = .some(control)
        return control
    }

    private func controlValue(at key: ControlSampleAddress) -> PropertyValue? {
        if let cached = controlValues[key] { return cached }
        guard let (layer, property) = property(key.property), property.expression?.isEnabled != true else { return nil }
        var value = property.value(at: layer.layerTime(at: key.time))
        switch value {
        case .number, .vec2, .vec3, .color:
            break
        case .bool(let state) where isCheckboxControl(key.property):
            value = .number(state ? 1 : 0)
        default:
            return nil
        }
        controlValues[key] = value
        return value
    }
}
