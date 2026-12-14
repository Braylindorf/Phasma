// OWNER: Library workstream (T1). The built-in text animations as effects: values and pure builders, no
// other logic. `TextEffects` (the lead's contract, Model/TextEffects.swift) reads `all`.
// One file per family in this folder (shorthand in `TextEffectAuthoring.swift`); `docs/round5/library.md`
// describes each definition.
import Foundation

enum TextEffectLibrary {
    /// Every built-in text effect with its motion kind, in the browser's order: by family
    /// (`TextEffectFamily.all`), then as listed in each family's file.
    static let entries: [TextEffectEntry] = EntranceEffects.all + ExitEffects.all + EmphasisEffects.all + LoopEffects.all
        + FocusEffects.all + MechanicalEffects.all + GlitchEffects.all

    static let all: [TextEffectDefinition] = entries.map(\.definition)

    private static let byID: [String: TextEffectEntry] = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

    /// The library's own record of a built-in effect (its motion kind), or nil for an id it doesn't ship.
    static func entry(_ id: String) -> TextEffectEntry? { byID[id] }
}
