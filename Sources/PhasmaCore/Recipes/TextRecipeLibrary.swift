// OWNER: Library workstream (O1). The built-in text animations: values only, no logic.
// `TextRecipeCatalog` (the lead's contract, Model/TextRecipe.swift) reads `families` and `recipes`.
// One file per family in this folder; `docs/round5/library.md` describes each recipe.
import Foundation

enum TextRecipeLibrary {
    static let families: [TextRecipeFamily] = [
        TextRecipeFamily(id: "entrance", name: "Editorial Entrances", summary: "Calm arrivals for titles and captions."),
        TextRecipeFamily(id: "mechanical", name: "Mechanical", summary: "Hinges, stamps and hard stops."),
        TextRecipeFamily(id: "focus", name: "Focus & Depth", summary: "Blur that travels through the type."),
        TextRecipeFamily(id: "exit", name: "Exits & Transitions", summary: "Ways for text to leave on the layer's last frames."),
        TextRecipeFamily(id: "organic", name: "Organic & Rhythm", summary: "Tremor, flicker, breath and loops."),
        TextRecipeFamily(id: "light", name: "Contour & Light", summary: "Outlines that draw on and glow."),
    ]

    static let recipes: [TextRecipe] = EntranceRecipes.all + MechanicalRecipes.all + FocusRecipes.all + ExitRecipes.all
        + OrganicRecipes.all + LightRecipes.all
}
