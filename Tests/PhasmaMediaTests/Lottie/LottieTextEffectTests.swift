import Foundation
import PhasmaCore
import PhasmaMedia
import Testing

@Suite struct LottieTextEffectTests {
    private func textProject(title: String = "Title", effects: [EffectInstance] = []) -> (project: Project, compID: UUID) {
        var comp = Composition(name: "Main", size: PixelSize(width: 640, height: 360), frameRate: .fps30, duration: MediaTime(seconds: 3))
        var layer = Layer.text(TextDocument(text: "Hello Phasma", style: TextStyle(fontName: "HelveticaNeue", fontSize: 64)),
                               name: title, in: comp)
        layer.effects = effects
        comp.layers = [layer]
        var project = Project(name: "LottieTextEffect")
        project.compositions = [comp]
        return (project, comp.id)
    }

    @Test func textEffectAndEnergyAreLeftOutWithNamedWarningsAndTitleExportsAtRest() throws {
        TextEffects.registerDescriptors()
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }

        let baselineRise = try #require(EffectCatalog.descriptor(for: "text.entrance.baselineRise")).makeInstance()
        let energy = EffectInstance(typeID: "generate.energy", name: "Energy")

        let (project, compID) = textProject(title: "Title", effects: [baselineRise, energy])
        let url = folder.url.appendingPathComponent("text-effect-and-energy.json")
        let warnings = try Lottie.export(compositionID: compID, project: project, to: url)

        #expect(warnings.count == 2, "Warnings: \(warnings)")
        #expect(warnings.contains("The text animation “Baseline Rise” on “Title” was left out of the Lottie file."))
        #expect(warnings.contains("The effect “Energy” on “Title” was left out of the Lottie file."))

        // Reopening the exported Lottie file succeeds and shows the title intact at rest.
        let reopened = try folder.load(url)
        let layer = try #require(reopened.compositions.first?.layers.first)
        let text = try #require(layer.source.text)
        #expect(text.sourceText.base.text?.text == "Hello Phasma")
        #expect(text.animators.isEmpty)
        #expect(layer.effects.isEmpty)
    }

    @Test func multipleTextEffectsEmitOneWarningEachWhileSupportedEffectStillExports() throws {
        TextEffects.registerDescriptors()
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }

        if EffectCatalog.descriptor(for: "color.tint") == nil {
            EffectCatalog.register([EffectDescriptor(id: "color.tint", name: "Tint", category: "Color Correction", parameters: [
                .color("mapBlack", "Map Black To", default: .black),
                .color("mapWhite", "Map White To", default: .white),
                .number("amount", "Amount to Tint", default: 100),
            ])])
        }
        var rise1 = try #require(EffectCatalog.descriptor(for: "text.entrance.baselineRise")).makeInstance()
        rise1.name = "Baseline Rise"
        var rise2 = rise1
        rise2.id = UUID()
        rise2.name = "Second Rise"
        var tint = try #require(EffectCatalog.descriptor(for: "color.tint")).makeInstance()
        tint.params["amount"] = .number(55)

        let (project, compID) = textProject(title: "Headline", effects: [rise1, tint, rise2])
        let url = folder.url.appendingPathComponent("mixed-effects.json")
        let warnings = try Lottie.export(compositionID: compID, project: project, to: url)

        #expect(warnings.count == 2, "Warnings: \(warnings)")
        #expect(warnings.contains("The text animation “Baseline Rise” on “Headline” was left out of the Lottie file."))
        #expect(warnings.contains("The text animation “Second Rise” on “Headline” was left out of the Lottie file."))

        let reopened = try folder.load(url)
        let layer = try #require(reopened.compositions.first?.layers.first)
        #expect(layer.source.text?.sourceText.base.text?.text == "Hello Phasma")
        #expect(layer.effects.count == 1)
        #expect(layer.effects[0].typeID == "color.tint")
        #expect(layer.effects[0].params["amount"]?.base.number == 55)
    }

    @Test func energyOnShapeLayerWarnsWithLayerAndEffectNameAndKeepsShape() throws {
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }

        var comp = Composition(name: "Main", size: PixelSize(width: 640, height: 360), frameRate: .fps30, duration: MediaTime(seconds: 2))
        var shapeLayer = Layer.shape(.simple(ShapeItem(type: .rectangle), fill: .white), name: "Badge", in: comp)
        shapeLayer.effects = [EffectInstance(typeID: "generate.energy", name: "Neon Edge")]
        comp.layers = [shapeLayer]
        var project = Project(name: "ShapeEnergy")
        project.compositions = [comp]

        let url = folder.url.appendingPathComponent("shape-energy.json")
        let warnings = try Lottie.export(compositionID: comp.id, project: project, to: url)

        #expect(warnings == ["The effect “Neon Edge” on “Badge” was left out of the Lottie file."])
        let reopened = try folder.load(url)
        #expect(reopened.compositions.first?.layers.count == 1)
        #expect(reopened.compositions.first?.layers.first?.effects.isEmpty == true)
    }
}
