// OWNER: lead (contract). These pin what Round 5's text animation contracts mean. Don't edit; if one
// is wrong, say so in your report.
import Foundation
import Testing
@testable import PhasmaCore

private func close(_ a: Double, _ b: Double, _ tolerance: Double = 1e-9) -> Bool { abs(a - b) <= tolerance }
private func seconds(_ value: Double) -> MediaTime { MediaTime(seconds: value) }

@Suite struct TextSequenceContract {
    private let reveal = TextSequencePolarity.reveal, apply = TextSequencePolarity.apply

    private func progress(_ anchor: String, duration: Double = 1, offset: Double = 0, at time: Double, polarity: String = TextSequencePolarity.reveal,
                          inPoint: Double = 2, lastFrame: Double = 6, manual: Double = 0) -> Double {
        TextSequenceMath.progress(TextSequenceTiming(anchorID: anchor, duration: seconds(duration), offset: seconds(offset)),
                                  polarityID: polarity, layerTime: seconds(time), inPoint: seconds(inPoint), lastFrame: seconds(lastFrame),
                                  manualProgress: manual)
    }

    @Test func anInAnchorStartsAtTheInPointAndFollowsATrim() {
        #expect(progress(TextSequenceAnchor.layerIn, at: 1) == 0)
        #expect(progress(TextSequenceAnchor.layerIn, at: 2) == 0)
        #expect(close(progress(TextSequenceAnchor.layerIn, at: 2.25), 0.25))
        #expect(progress(TextSequenceAnchor.layerIn, at: 3) == 1)
        #expect(progress(TextSequenceAnchor.layerIn, at: 5) == 1)
        // Trimming the in point later moves the whole gesture with it.
        #expect(close(progress(TextSequenceAnchor.layerIn, at: 3.5, inPoint: 3), 0.5))
        // A positive offset delays it.
        #expect(close(progress(TextSequenceAnchor.layerIn, offset: 0.5, at: 3), 0.5))
    }

    @Test func anOutAnchorEndsOnTheLastVisibleFrame() {
        #expect(progress(TextSequenceAnchor.layerOut, at: 4.9, polarity: apply) == 0)
        #expect(close(progress(TextSequenceAnchor.layerOut, at: 5.5, polarity: apply), 0.5))
        #expect(progress(TextSequenceAnchor.layerOut, at: 6, polarity: apply) == 1)
        // Inside the last frame (a shutter sample) it stays at the end pose.
        #expect(progress(TextSequenceAnchor.layerOut, at: 6.02, polarity: apply) == 1)
        #expect(close(progress(TextSequenceAnchor.layerOut, at: 4.5, polarity: apply, lastFrame: 5), 0.5))
    }

    @Test func aShortLayerShortensTheGestureAndAOneFrameLayerRests() {
        // Half a second visible: a one-second gesture runs in that half second.
        #expect(close(progress(TextSequenceAnchor.layerIn, at: 2.25, lastFrame: 2.5), 0.5))
        #expect(progress(TextSequenceAnchor.layerIn, at: 2.5, lastFrame: 2.5) == 1)
        // One frame: readable text. Reveal rests at 1 (weight 0), apply at 0 (weight 0).
        #expect(progress(TextSequenceAnchor.layerIn, at: 2, lastFrame: 2) == 1)
        #expect(progress(TextSequenceAnchor.layerOut, at: 2, polarity: apply, lastFrame: 2) == 0)
    }

    @Test func layerTimeRepeatAndManual() {
        #expect(close(progress(TextSequenceAnchor.layerTime, offset: 1, at: 1.5), 0.5))
        #expect(progress(TextSequenceAnchor.layerTime, offset: 1, at: 0) == 0)
        // Repeat: forwards then backwards, period 2 × duration, also before its start.
        #expect(close(progress(TextSequenceAnchor.repeat, at: 0.25), 0.25))
        #expect(close(progress(TextSequenceAnchor.repeat, at: 1), 1))
        #expect(close(progress(TextSequenceAnchor.repeat, at: 1.75), 0.25))
        #expect(close(progress(TextSequenceAnchor.repeat, at: 2.25), 0.25))
        #expect(close(progress(TextSequenceAnchor.repeat, at: -0.25), 0.25))
        #expect(close(progress(TextSequenceAnchor.manual, at: 99, manual: 0.4), 0.4))
        #expect(progress(TextSequenceAnchor.manual, at: 0, manual: 7) == 1)
        // An anchor from a newer version behaves as manual.
        #expect(close(progress("beat", at: 3, manual: 0.3), 0.3))
    }

    @Test func progressIsExactAtFractionalFrameRates() {
        let rate = FrameRate.fps29_97
        let timing = TextSequenceTiming(anchorID: TextSequenceAnchor.layerIn, duration: rate.time(ofFrame: 10))
        let value = TextSequenceMath.progress(timing, polarityID: reveal, layerTime: rate.time(ofFrame: 37), inPoint: rate.time(ofFrame: 30),
                                              lastFrame: rate.time(ofFrame: 300), manualProgress: 0)
        #expect(value == 0.7)
    }

    @Test func unitsFollowOneAnotherBySpread() {
        // No spread: all together.
        #expect(TextSequenceMath.unitPhase(progress: 0.3, rank: 4, count: 5, spread: 0) == 0.3)
        // Spread 0.6 over 5 units: each window is 0.4 long; rank r starts at 0.15 r.
        #expect(close(TextSequenceMath.unitPhase(progress: 0.3, rank: 0, count: 5, spread: 0.6), 0.75))
        #expect(close(TextSequenceMath.unitPhase(progress: 0.3, rank: 1, count: 5, spread: 0.6), 0.375))
        #expect(TextSequenceMath.unitPhase(progress: 0.3, rank: 2, count: 5, spread: 0.6) == 0)
        #expect(TextSequenceMath.unitPhase(progress: 1, rank: 4, count: 5, spread: 0.6) == 1)
        #expect(TextSequenceMath.unitPhase(progress: 0.6, rank: 4, count: 5, spread: 0.6) == 0)
        // Full spread: hard steps. Nothing at 0, everything at 1, the first unit as soon as it starts.
        #expect(TextSequenceMath.unitPhase(progress: 0, rank: 0, count: 4, spread: 1) == 0)
        #expect(TextSequenceMath.unitPhase(progress: 0.01, rank: 0, count: 4, spread: 1) == 1)
        #expect(TextSequenceMath.unitPhase(progress: 0.5, rank: 1, count: 4, spread: 1) == 1)
        #expect(TextSequenceMath.unitPhase(progress: 0.5, rank: 2, count: 4, spread: 1) == 0)
        #expect(TextSequenceMath.unitPhase(progress: 1, rank: 3, count: 4, spread: 1) == 1)
        // One unit ignores spread.
        #expect(TextSequenceMath.unitPhase(progress: 0.5, rank: 0, count: 1, spread: 0.9) == 0.5)
    }

    @Test func responsesStartAtZeroEndAtOneAndTheSpringOvershoots() {
        for id in TextSequenceResponse.all + ["later"] {
            #expect(TextSequenceMath.response(id, phase: 0) == 0)
            #expect(TextSequenceMath.response(id, phase: 1) == 1)
            #expect(TextSequenceMath.response(id, phase: -3) == 0)
            #expect(TextSequenceMath.response(id, phase: 3) == 1)
        }
        #expect(TextSequenceMath.response(TextSequenceResponse.linear, phase: 0.3) == 0.3)
        #expect(close(TextSequenceMath.response(TextSequenceResponse.ease, phase: 0.25), 0.15625))
        // ζ = 0.55, 1.5 cycles: ω = 3π, b = ω√(1 − ζ²). At u = 0.4 the closed form, unblended.
        let omega = 3 * Double.pi, zeta = 0.55, b = omega * (1 - zeta * zeta).squareRoot(), u = 0.4
        let expected = 1 - exp(-zeta * omega * u) * (cos(b * u) + zeta * omega / b * sin(b * u))
        #expect(close(TextSequenceMath.response(TextSequenceResponse.spring, phase: u), expected))
        #expect(expected > 1) // It overshoots, and nothing clamps it.
        let peak = stride(from: 0.0, through: 1.0, by: 0.01).map { TextSequenceMath.response(TextSequenceResponse.spring, phase: $0) }.max() ?? 0
        #expect(peak > 1.05 && peak < 1.3)
        // Critically damped: no overshoot.
        let damped = stride(from: 0.0, through: 1.0, by: 0.01).map { TextSequenceMath.response(TextSequenceResponse.spring, phase: $0, dampingRatio: 1) }
        #expect((damped.max() ?? 2) <= 1)
        // The last fifth blends to the end pose without a step.
        let near = TextSequenceMath.response(TextSequenceResponse.spring, phase: 0.999)
        #expect(abs(near - 1) < 1e-4)
    }

    @Test func polarityTurnsAResponseIntoAWeight() {
        #expect(TextSequenceMath.weight(polarityID: reveal, response: 0, amount: 1) == 1)
        #expect(TextSequenceMath.weight(polarityID: reveal, response: 1, amount: 1) == 0)
        #expect(close(TextSequenceMath.weight(polarityID: reveal, response: 1.2, amount: 1), -0.2)) // overshoot passes rest
        #expect(TextSequenceMath.weight(polarityID: apply, response: 0, amount: 1) == 0)
        #expect(TextSequenceMath.weight(polarityID: apply, response: 1, amount: 0.5) == 0.5)
    }

    @Test func modesCombineWithoutClamping() {
        #expect(TextSelectorMode.combine(TextSelectorMode.add, 0.75, 0.75) == 1.5)
        #expect(TextSelectorMode.combine(TextSelectorMode.subtract, 0.25, 0.75) == -0.5)
        #expect(TextSelectorMode.combine(TextSelectorMode.intersect, 0.5, -0.5) == -0.25)
        #expect(TextSelectorMode.combine(TextSelectorMode.min, 0.2, 0.7) == 0.2)
        #expect(TextSelectorMode.combine(TextSelectorMode.max, 0.2, 0.7) == 0.7)
        #expect(close(TextSelectorMode.combine(TextSelectorMode.difference, 0.2, 0.7), 0.5))
    }

    @Test func blurSupportCoversThreeSigmaAndTheReducedFilter() {
        #expect(GaussianSupport.expansion(sigma: 0) == 0)
        #expect(GaussianSupport.expansion(sigma: 2) == 6)
        #expect(GaussianSupport.expansion(sigma: 6) == 18)
        #expect(GaussianSupport.expansion(sigma: 12) == 48)
        #expect(GaussianSupport.expansion(sigma: 60) == 240)
    }
}

@Suite struct TextAnimationStorageContract {
    private func roundTrip<T: Codable>(_ value: T) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func aRoundOneFileOpensAsRangeSelectors() throws {
        let json = #"{"id":"11111111-1111-1111-1111-111111111111","name":"Animator 1","isEnabled":true,"selectors":[{"id":"22222222-2222-2222-2222-222222222222","name":"Range Selector 1","unit":"words","shape":"rampUp","randomizeOrder":false,"properties":{}}],"properties":{}}"#
        let animator = try JSONDecoder().decode(TextAnimator.self, from: Data(json.utf8))
        #expect(animator.selectors.count == 1)
        #expect(animator.selectors[0].kindID == TextSelectorKind.range)
        #expect(animator.selectors[0].modeID == TextSelectorMode.add)
        #expect(animator.selectors[0].unit == .words && animator.selectors[0].shape == .rampUp)
        #expect(animator.groupingID == TextAnimatorGrouping.character && animator.clipID == TextAnimatorClip.none)
        #expect(animator.selectors[0].isSupported && !animator.hasOnlyUnsupportedSelectors)
        // And a plain range selector is still written the way Round 1 wrote it.
        let written = try object(JSONEncoder().encode(animator.selectors[0]))
        #expect(Set(written.keys) == ["id", "name", "unit", "shape", "randomizeOrder", "properties"])
    }

    @Test func aSequenceSelectorRoundTrips() throws {
        var selector = TextRangeSelector.sequence(unit: .words, timing: TextSequenceTiming(anchorID: TextSequenceAnchor.layerOut, duration: seconds(0.75), offset: seconds(-0.1)),
                                                 orderID: TextSequenceOrder.seeded, responseID: TextSequenceResponse.spring)
        selector.properties["spread"] = .number(35)
        #expect(selector.polarityID == TextSequencePolarity.apply) // the out anchor's default
        let animator = TextAnimator(selectors: [selector, .wiggly(modeID: TextSelectorMode.intersect)], groupingID: TextAnimatorGrouping.word,
                                    clipID: TextAnimatorClip.originalLine, properties: ["positionEm": .vec2(0, 0.8)])
        #expect(try roundTrip(animator) == animator)
        var data = TextLayerData(TextDocument(text: "Hi"), animators: [animator])
        data.outline = TextOutlineAppearance(properties: ["end": .number(40), "widthEm": .number(0.02)])
        #expect(try roundTrip(data) == data)
    }

    @Test func whatANewerVersionWroteIsKeptAndNotDrawn() throws {
        let json = #"""
        {"sourceText":{"base":{"text":{"text":"Hi"}}},"futureField":{"a":[1,2]},
         "animators":[{"id":"11111111-1111-1111-1111-111111111111","name":"A","isEnabled":true,"futureFlag":true,
           "properties":{"position":{"base":{"vec2":[0,10]}},"warp":{"base":{"future":1}}},
           "selectors":[
             {"id":"22222222-2222-2222-2222-222222222222","name":"S","kindID":"physics","unit":"characters","shape":"square","randomizeOrder":false,"gravity":9.8,"properties":{"mass":{"base":{"future":2}}}},
             {"id":"33333333-3333-3333-3333-333333333333","name":"T","unit":"sentences","shape":"square","randomizeOrder":false,"properties":{}},
             "not a selector"
           ]}]}
        """#
        let data = try JSONDecoder().decode(TextLayerData.self, from: Data(json.utf8))
        #expect(data.animators.count == 1)
        let animator = data.animators[0]
        #expect(animator.selectors.count == 2)
        #expect(animator.selectors[0].kindID == "physics" && !animator.selectors[0].isSupported)
        #expect(animator.selectors[0].specs.isEmpty)
        #expect(!animator.selectors[1].isSupported) // a unit this version doesn't know
        // Selectors were authored and none can be drawn: the animator must not affect the whole text.
        #expect(animator.hasOnlyUnsupportedSelectors)
        #expect(TextAnimator(selectors: []).hasOnlyUnsupportedSelectors == false)

        let written = try object(JSONEncoder().encode(data))
        #expect(written["futureField"] != nil)
        let animators = try #require(written["animators"] as? [[String: Any]])
        #expect(animators[0]["futureFlag"] as? Bool == true)
        let properties = try #require(animators[0]["properties"] as? [String: Any])
        #expect(properties["warp"] != nil && properties["position"] != nil)
        let selectors = try #require(animators[0]["selectors"] as? [Any])
        #expect(selectors.count == 3)
        let first = try #require(selectors[0] as? [String: Any])
        #expect(first["kindID"] as? String == "physics" && first["gravity"] as? Double == 9.8)
        #expect((first["properties"] as? [String: Any])?["mass"] != nil)
        #expect((selectors[1] as? [String: Any])?["unit"] as? String == "sentences")
        #expect(selectors[2] as? String == "not a selector")
    }

    @Test func everyNewPropertyIsReachableByPath() throws {
        var comp = Composition(name: "C", size: .hd1080, duration: seconds(5))
        var layer = Layer.text(TextDocument(text: "Two words"), in: comp)
        let sequence = TextRangeSelector.sequence(), wiggly = TextRangeSelector.wiggly()
        let animator = TextAnimator(selectors: [sequence, wiggly], properties: ["positionEm": .vec2(0, 1)])
        var data = try #require(layer.source.text)
        data.animators = [animator]
        data.outline = TextOutlineAppearance()
        layer.source = .text(data)
        comp.layers = [layer]

        let base = PropertyPath(["text", "animators"]).appending(animator.id)
        #expect(layer.property(at: base.appending("positionEm"))?.base == .vec2(Vec2(0, 1)))
        let sequencePath = base.appending("selectors").appending(sequence.id)
        #expect(layer.property(at: sequencePath.appending("spread"))?.base == .number(60))
        #expect(layer.property(at: sequencePath.appending("start")) == nil) // a range property
        #expect(layer.property(at: base.appending("selectors").appending(wiggly.id).appending("wigglesPerSecond"))?.base == .number(2))
        #expect(layer.property(at: PropertyPath(["text", "outline", "widthEm"]))?.base == .number(0))
        let setEnd = layer.setProperty(.number(55), at: PropertyPath(["text", "outline", "end"]))
        #expect(setEnd)
        #expect(layer.property(at: PropertyPath(["text", "outline", "end"]))?.base == .number(55))
        let setSpread = layer.setProperty(.number(20), at: sequencePath.appending("spread"))
        #expect(setSpread)

        func names(_ nodes: [PropertyNode]) -> [String] { nodes.flatMap { [$0.path.description] + names($0.children) } }
        let tree = names(layer.propertyTree())
        #expect(tree.contains(sequencePath.appending("progress").description))
        #expect(tree.contains(PropertyPath(["text", "outline", "color"]).description))
        #expect(!tree.contains(sequencePath.appending("start").description))

        // Without an outline there is nothing to set.
        var plain = Layer.text(TextDocument(text: "x"), in: comp)
        let setMissing = plain.setProperty(.number(1), at: PropertyPath(["text", "outline", "end"]))
        #expect(!setMissing)
    }

    @Test func timeStretchScalesASequenceClock() throws {
        var comp = Composition(name: "C", size: .hd1080, duration: seconds(10))
        var layer = Layer.text(TextDocument(text: "x"), in: comp)
        var data = try #require(layer.source.text)
        data.animators = [TextAnimator(selectors: [
            .sequence(timing: TextSequenceTiming(anchorID: TextSequenceAnchor.layerIn, duration: seconds(1), offset: seconds(0.5))),
            .sequence(timing: TextSequenceTiming(anchorID: TextSequenceAnchor.layerTime, duration: seconds(1), offset: seconds(2))),
        ])]
        layer.source = .text(data)
        comp.layers = [layer]
        comp.timeStretch([layer.id], factor: 2, holding: .inPoint)
        let selectors = try #require(comp.layers[0].source.text).animators[0].selectors
        #expect(selectors[0].timing == TextSequenceTiming(anchorID: TextSequenceAnchor.layerIn, duration: seconds(2), offset: seconds(1)))
        #expect(selectors[1].timing == TextSequenceTiming(anchorID: TextSequenceAnchor.layerTime, duration: seconds(2), offset: seconds(4)))
    }
}

@Suite struct TextSequenceConversionContract {
    /// Converting must not change the motion: the progress read from the keys equals the clock's.
    @Test func convertingKeepsTheMotionAtEveryTime() throws {
        let rate = FrameRate.fps29_97
        for anchor in [TextSequenceAnchor.layerIn, TextSequenceAnchor.layerOut, TextSequenceAnchor.layerTime, TextSequenceAnchor.repeat] {
            var comp = Composition(name: "C", size: .hd1080, frameRate: rate, duration: seconds(10))
            var layer = Layer.text(TextDocument(text: "x"), in: comp)
            layer.startTime = rate.time(ofFrame: -10)
            layer.inPoint = rate.time(ofFrame: 20)
            layer.outPoint = rate.time(ofFrame: 140)
            let timing = TextSequenceTiming(anchorID: anchor, duration: seconds(0.7), offset: seconds(0.2))
            let selector = TextRangeSelector.sequence(timing: timing)
            let animator = TextAnimator(selectors: [selector])
            var data = try #require(layer.source.text)
            data.animators = [animator]
            layer.source = .text(data)
            comp.layers = [layer]
            let before = comp
            try comp.convertSequenceTimingToProgressKeys(selector: selector.id, animator: animator.id, layer: layer.id)
            let converted = try #require(comp.layers[0].source.text).animators[0].selectors[0]
            #expect(converted.timing?.anchorID == TextSequenceAnchor.manual)
            #expect(converted.polarityID == selector.polarityID && converted.orderID == selector.orderID)
            let progress = try #require(converted.properties["progress"])
            let inPoint = layer.inPoint - layer.startTime, lastFrame = layer.outPoint - rate.frameDuration - layer.startTime
            // Whole frames and shutter times between them, over the layer's visible range.
            for step in 0..<480 {
                let a = inPoint + MediaTime(ticks: rate.frameDuration.ticks * Int64(step) / 4)
                guard a <= lastFrame else { break }
                let clock = TextSequenceMath.progress(timing, polarityID: selector.polarityID, layerTime: a, inPoint: inPoint, lastFrame: lastFrame, manualProgress: 0)
                let keyed = TextSequenceMath.progress(try #require(converted.timing), polarityID: converted.polarityID, layerTime: a, inPoint: inPoint,
                                                      lastFrame: lastFrame, manualProgress: (progress.value(at: a).number ?? -1) / 100)
                #expect(abs(clock - keyed) < 1e-9, "\(anchor) at step \(step): \(clock) vs \(keyed)")
            }
            // Converting twice, or converting a range selector, is refused and changes nothing.
            let again = comp
            #expect(throws: PhasmaError.self) { try comp.convertSequenceTimingToProgressKeys(selector: selector.id, animator: animator.id, layer: layer.id) }
            #expect(comp == again && before != comp)
        }
    }

    @Test func aOneFrameLayerConvertsToRest() throws {
        var comp = Composition(name: "C", size: .hd1080, duration: seconds(10))
        var layer = Layer.text(TextDocument(text: "x"), in: comp)
        layer.outPoint = layer.inPoint + comp.frameRate.frameDuration
        let selector = TextRangeSelector.sequence()
        let animator = TextAnimator(selectors: [selector])
        var data = try #require(layer.source.text)
        data.animators = [animator]
        layer.source = .text(data)
        comp.layers = [layer]
        try comp.convertSequenceTimingToProgressKeys(selector: selector.id, animator: animator.id, layer: layer.id)
        let progress = try #require(comp.layers[0].source.text?.animators[0].selectors[0].properties["progress"])
        #expect(progress.keyframes.isEmpty && progress.base == .number(100))
    }
}

@Suite struct TextRecipeContract {
    private func recipe(placement: String = TextRecipeKeyPlacement.layerIn) -> TextRecipe {
        var selector = TextRangeSelector(shape: .rampUp)
        selector.properties["offset"] = AnimatedProperty(.number(-100), keyframes: [
            Keyframe(time: .zero, value: .number(-100)), Keyframe(time: seconds(1), value: .number(100)),
        ])
        return TextRecipe(id: "test.sample", name: "Sample", familyID: "entrance", brief: "A test.",
                          animators: [TextAnimator(name: "Sample", selectors: [selector, .sequence()], properties: ["positionEm": .vec2(0, 1)])],
                          outline: ["end": AnimatedProperty(.number(0), keyframes: [
                              Keyframe(time: .zero, value: .number(0)), Keyframe(time: seconds(2), value: .number(100)),
                          ])],
                          effects: [EffectInstance(typeID: "stylize.energyHalo", name: "Energy Halo")], keyPlacementID: placement)
    }

    private func composition(layerIn: Double = 1, layerOut: Double = 6) -> (Composition, UUID) {
        var comp = Composition(name: "C", size: .hd1080, duration: seconds(10))
        var layer = Layer.text(TextDocument(text: "Two words", runs: [TextStyleRun(location: 0, length: 3, style: TextStyle(fontSize: 40))]), in: comp)
        layer.startTime = seconds(0.5)
        layer.inPoint = seconds(layerIn)
        layer.outPoint = seconds(layerOut)
        if case .text(var data) = layer.source {
            data.animators = [TextAnimator(name: "Mine")]
            layer.source = .text(data)
        }
        comp.layers = [layer]
        return (comp, layer.id)
    }

    @Test func applyingCopiesEverythingWithNewIDsAndKeepsWhatWasThere() throws {
        var (comp, id) = composition()
        let before = try #require(comp.layers[0].source.text)
        let sample = recipe()
        try comp.applyTextRecipe(sample, to: id, at: seconds(3))
        try comp.applyTextRecipe(sample, to: id, at: seconds(3))
        let data = try #require(comp.layers[0].source.text)
        #expect(data.sourceText == before.sourceText)
        #expect(data.animators.count == 3 && data.animators[0] == before.animators[0])
        let ids = data.animators.map(\.id) + data.animators.flatMap { $0.selectors.map(\.id) }
        #expect(Set(ids).count == ids.count)
        #expect(!ids.contains(sample.animators[0].id) && !ids.contains(sample.animators[0].selectors[0].id))
        let keys = data.animators.flatMap { $0.selectors.flatMap { $0.properties.values.flatMap(\.keyframes) } }.map(\.id)
        #expect(Set(keys).count == keys.count && keys.count == 4)
        #expect(comp.layers[0].effects.count == 2 && comp.layers[0].effects[0].id != comp.layers[0].effects[1].id)
        #expect(comp.layers[0].effects.allSatisfy { $0.typeID == "stylize.energyHalo" })
        #expect(data.outline != nil)
        var project = Project(name: "P")
        project.compositions = [comp]
        // (The halo effect isn't registered in Core's tests: that report is expected and nothing else is.)
        let issues = project.validate().map(\.message).filter { !$0.contains("Energy Halo") && !$0.contains("stylize.energyHalo") }
        #expect(issues.isEmpty, "\(issues)")
    }

    @Test func keysArePlacedInLayerTimeByThePlacementRule() throws {
        // The layer starts at 0.5 s and is visible from 1 s to 6 s at 30 fps: in point at layer time
        // 0.5 s, last visible frame at layer time 5.5 s − 1/30 s.
        let frame = FrameRate.fps30.frameDuration
        func ends(_ placement: String, playhead: Double = 3) throws -> (MediaTime, MediaTime) {
            var (comp, id) = composition()
            try comp.applyTextRecipe(recipe(placement: placement), to: id, at: seconds(playhead))
            let keys = try #require(comp.layers[0].source.text?.outline?.properties["end"]?.keyframes)
            return (keys[0].time, keys[1].time)
        }
        #expect(try ends(TextRecipeKeyPlacement.layerIn) == (seconds(0.5), seconds(2.5)))
        #expect(try ends(TextRecipeKeyPlacement.layerOut) == (seconds(5.5) - frame - seconds(2), seconds(5.5) - frame))
        #expect(try ends(TextRecipeKeyPlacement.playhead) == (seconds(2.5), seconds(4.5)))
    }

    @Test func aShortLayerCompressesAndAOneFrameLayerSettles() throws {
        // Visible for one second less a frame; the recipe's keys span two seconds.
        var (comp, id) = composition(layerIn: 1, layerOut: 2)
        try comp.applyTextRecipe(recipe(), to: id, at: .zero)
        let keys = try #require(comp.layers[0].source.text?.outline?.properties["end"]?.keyframes)
        let last = seconds(1.5) - FrameRate.fps30.frameDuration
        #expect(keys.first?.time == seconds(0.5))
        #expect(abs((keys.last?.time ?? .zero).ticks - last.ticks) <= 1)

        var comp2 = Composition(name: "C", size: .hd1080, duration: seconds(10))
        var layer = Layer.text(TextDocument(text: "x"), in: comp2)
        layer.outPoint = layer.inPoint + comp2.frameRate.frameDuration
        comp2.layers = [layer]
        try comp2.applyTextRecipe(recipe(), to: layer.id, at: .zero)
        let end = try #require(comp2.layers[0].source.text?.outline?.properties["end"])
        #expect(end.keyframes.isEmpty && end.base == .number(100))
    }

    @Test func onlyTextLayersTakeARecipe() {
        var comp = Composition(name: "C", size: .hd1080, duration: seconds(10))
        let solid = Layer.solid(name: "S", color: .white, size: .hd1080, in: comp)
        comp.layers = [solid]
        #expect(throws: PhasmaError.self) { try comp.applyTextRecipe(recipe(), to: solid.id, at: .zero) }
        #expect(throws: PhasmaError.self) { try comp.applyTextRecipe(recipe(), to: UUID(), at: .zero) }
    }

    @Test func theCatalogIsWellFormed() {
        let recipes = TextRecipeCatalog.all
        #expect(!recipes.isEmpty)
        #expect(Set(recipes.map(\.id)).count == recipes.count)
        let families = Set(TextRecipeCatalog.families.map(\.id))
        #expect(families.count == TextRecipeCatalog.families.count)
        for recipe in recipes {
            #expect(families.contains(recipe.familyID), "\(recipe.id) names a family that doesn't exist")
            #expect(!recipe.name.isEmpty && !recipe.brief.isEmpty)
            #expect(recipe.previewDuration > .zero && (0...1).contains(recipe.posterPhase))
            #expect(!recipe.animators.isEmpty || recipe.outline != nil || !recipe.effects.isEmpty)
            for animator in recipe.animators {
                #expect(TextAnimatorGrouping.all.contains(animator.groupingID) && TextAnimatorClip.all.contains(animator.clipID))
                #expect(animator.properties.keys.allSatisfy { id in TextAnimator.specs.contains { $0.id == id } }, "\(recipe.id)")
                for selector in animator.selectors {
                    #expect(selector.isSupported, "\(recipe.id)")
                    #expect(selector.properties.keys.allSatisfy { id in selector.specs.contains { $0.id == id } }, "\(recipe.id)")
                    #expect(selector.properties.values.allSatisfy { $0.expression == nil }, "\(recipe.id): recipes carry no expressions")
                }
            }
            #expect(recipe.outline?.keys.allSatisfy { id in TextOutlineAppearance.specs.contains { $0.id == id } } ?? true, "\(recipe.id)")
            #expect(TextRecipeCatalog.recipe(recipe.id) == recipe)
        }
    }
}
