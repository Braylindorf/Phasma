import Foundation
import PhasmaCore
import PhasmaMedia
import Testing

@Suite struct LottieTextAnimationTests {
    private func textProject(title: String = "Title", animators: [TextAnimator] = [],
                             outline: TextOutlineAppearance? = nil) -> (project: Project, compID: UUID) {
        var comp = Composition(name: "Main", size: PixelSize(width: 640, height: 360), frameRate: .fps30, duration: MediaTime(seconds: 3))
        var layer = Layer.text(TextDocument(text: "Hello World", style: TextStyle(fontName: "HelveticaNeue", fontSize: 64)),
                               name: title, in: comp)
        if case .text(var data) = layer.source {
            data.animators = animators
            data.outline = outline
            layer.source = .text(data)
        }
        comp.layers = [layer]
        var project = Project(name: "LottieText")
        project.compositions = [comp]
        return (project, comp.id)
    }

    @Test func eachRound5FeatureEmitsOneNamedWarningPerCauseAndOmitsUnsupportedAnimators() throws {
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }

        // Build a title with two sequence animators, two wiggly animators, non-add mode,
        // line clip, group pivot, positionEm, and outline: each cause must warn ONCE.
        let seqAnimator1 = TextAnimator(
            name: "Seq 1",
            selectors: [.sequence(unit: .words)],
            groupingID: TextAnimatorGrouping.word,
            clipID: TextAnimatorClip.originalLine,
            properties: ["positionEm": .vec2(0, 0.8), "position": .vec2(0, 120)]
        )
        let seqAnimator2 = TextAnimator(
            name: "Seq 2",
            selectors: [.sequence(unit: .characters)],
            groupingID: TextAnimatorGrouping.line,
            clipID: TextAnimatorClip.originalLine,
            properties: ["positionEm": .vec2(0, 1.0)]
        )
        let wigglyAnimator1 = TextAnimator(
            name: "Wiggly 1",
            selectors: [.wiggly()],
            properties: ["position": .vec2(20, 40)]
        )
        let wigglyAnimator2 = TextAnimator(
            name: "Wiggly 2",
            selectors: [.wiggly()],
            properties: ["rotation": .number(30)]
        )
        var subtractSelector = TextRangeSelector()
        subtractSelector.modeID = TextSelectorMode.subtract
        let nonAddAnimator = TextAnimator(
            name: "Subtract",
            selectors: [subtractSelector],
            properties: ["opacity": .number(0)]
        )
        let outline = TextOutlineAppearance(properties: ["end": .number(80), "widthEm": .number(0.03)])

        let (project, compID) = textProject(
            title: "Title",
            animators: [seqAnimator1, seqAnimator2, wigglyAnimator1, wigglyAnimator2, nonAddAnimator],
            outline: outline
        )
        let url = folder.url.appendingPathComponent("round5.json")
        let warnings = try Lottie.export(compositionID: compID, project: project, to: url)

        // Exactly 7 distinct named warnings: outline, line clip, group pivot, positionEm,
        // sequence selector, wiggly selector, non-additive selector mode — each once!
        let expectedFragments = [
            "text outline",
            "line clip",
            "group pivot",
            "positionEm",
            "sequence selector",
            "wiggly selector",
            "non-additive selector mode",
        ]
        #expect(warnings.count == expectedFragments.count, "Warnings: \(warnings)")
        for fragment in expectedFragments {
            let matches = warnings.filter { $0.contains("Title") && $0.localizedCaseInsensitiveContains(fragment) }
            #expect(matches.count == 1, "Expected exactly 1 warning naming “Title” and “\(fragment)”, got \(warnings)")
        }

        // Reopening the exported file succeeds and shows the title at rest (all unsupported animators left out as units).
        let reopened = try folder.load(url)
        let reopenedLayer = try #require(reopened.compositions.first?.layers.first)
        let reopenedText = try #require(reopenedLayer.source.text)
        #expect(reopenedText.sourceText.base.text?.text == "Hello World")
        #expect(reopenedText.animators.isEmpty, "Animators determined by unsupported selectors must be omitted as a unit.")
        #expect(reopenedText.outline == nil)
    }

    @Test func catalogRecipeExportsCleanlyAtRestWithWarningsAndRangeAnimatorStillExportsNormally() throws {
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }

        let recipe = try #require(TextRecipeCatalog.all.first)
        var (project, compID) = textProject(title: "Headline")
        let layerID = project.compositions[0].layers[0].id
        try project.compositions[0].applyTextRecipe(recipe, to: layerID, at: .zero)

        // Also add a standard Round 1 additive range selector animator alongside the recipe.
        var range = TextRangeSelector(name: "Range Selector 1", unit: .characters, shape: .rampUp)
        range.properties["start"] = .number(10)
        range.properties["end"] = .number(90)
        let plainAnimator = TextAnimator(name: "Plain Fade", selectors: [range], properties: ["opacity": .number(0)])
        if case .text(var data) = project.compositions[0].layers[0].source {
            data.animators.append(plainAnimator)
            project.compositions[0].layers[0].source = .text(data)
        }

        let url = folder.url.appendingPathComponent("mixed.json")
        let warnings = try Lottie.export(compositionID: compID, project: project, to: url)
        #expect(warnings.contains { $0.contains("Headline") && $0.localizedCaseInsensitiveContains("sequence selector") })

        // Reopened file preserves the plain range-selector animator and leaves out the recipe's sequence animator.
        let reopened = try folder.load(url)
        let reopenedText = try #require(reopened.compositions[0].layers[0].source.text)
        #expect(reopenedText.sourceText.base.text?.text == "Hello World")
        #expect(reopenedText.animators.count == 1)
        #expect(reopenedText.animators[0].name == "Plain Fade")
        #expect(reopenedText.animators[0].selectors.count == 1)
        #expect(reopenedText.animators[0].selectors[0].kindID == TextSelectorKind.range)
        #expect(reopenedText.animators[0].properties["opacity"]?.base == .number(0))
    }

    @Test func unknownLottieSelectorTypesKeepTheirCurrentImportRefusal() throws {
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }

        // Expression selector (t: 1) and non-additive mode (m: 2) on import remain refused with warning.
        let imported = try folder.importJSON(lottieFixture("""
            {"ty":5,"ind":1,"nm":"Title","t":{
              "d":{"k":[{"t":0,"s":{"t":"Keep","f":"HelveticaNeue","s":48,"fc":[1,1,1]}}]},
              "a":[
                {"nm":"ExprSel","s":{"t":1,"b":1,"sh":1,"r":1},"a":{"p":{"k":[0,50]}}},
                {"nm":"SubSel","s":{"t":0,"b":1,"sh":1,"r":1,"m":2},"a":{"p":{"k":[0,50]}}}
              ]}}
            """))
        let text = try #require(imported.compositions[0].layers[0].source.text)
        #expect(text.sourceText.base.text?.text == "Keep")
        #expect(text.animators.isEmpty)
        #expect(imported.warnings.count == 1)
        #expect(imported.warnings[0].contains("expression, index, or non-additive selection"))
    }
}
