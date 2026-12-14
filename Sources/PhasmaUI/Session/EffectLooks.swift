// OWNER: Interface workstream (U1, Round 5B). A look: a named set of starting values for an effect's
// parameters, written in one edit, after which every value is the person's (ROUND5B: Energy's looks
// are not a parameter). Effect Controls shows a Look row at the top of an effect's section when the
// effect has looks, and says "Custom" once a value differs from every look.
import Foundation
import PhasmaCore

struct EffectLook: Hashable, Sendable, Identifiable {
    var name: String
    /// By parameter id; parameters not named keep their values.
    var values: [String: PropertyValue]
    /// One line saying what it looks like (the help on its menu item).
    var summary: String? = nil
    var id: String { name }
}

enum EffectLooks {
    /// The looks offered for an effect type: Energy's are Core's `EnergyLooks` (`Recipes/EnergyLooks.swift`),
    /// each writing every style parameter (Composite too: a look made of light alone shows the light
    /// without the layer's fill). Other effects have none, and no Look row. Tests set their own.
    static var provider: (String) -> [EffectLook] = { typeID in
        guard typeID == EnergyLooks.effectID else { return [] }
        return EnergyLooks.all.map { EffectLook(name: $0.name, values: EnergyLooks.values(for: $0), summary: $0.summary) }
    }

    static func looks(for typeID: String) -> [EffectLook] { provider(typeID) }

    /// The look the effect's stored values match (every value it names, constant and equal), or nil
    /// when a value differs from every look ("Custom").
    static func current(of effect: EffectInstance, among looks: [EffectLook]) -> EffectLook? {
        let descriptor = EffectCatalog.descriptor(for: effect.typeID)
        return looks.first { look in
            look.values.allSatisfy { id, value in
                let spec = descriptor?.parameter(id)
                let property = effect.params[id] ?? spec?.makeProperty()
                guard let property, property.keyframes.isEmpty, property.expression?.isEnabled != true else { return false }
                return property.base == value.clamped(to: spec)
            }
        }
    }
}
