import Foundation
import PhasmaCore
import PhasmaEval
import Testing

private func seconds(_ value: Double) -> MediaTime { MediaTime(seconds: value) }

@Suite struct TextEdgeCaseExpressionTests {
    /// Reads every new Round 5 text animation property (`positionEm`, sequence selector properties,
    /// wiggly selector properties, and `text/outline/*`) from another layer's expression through
    /// the real `PhasmaEval` expression host, using both AE `.animator(...).selector(...).property(...)`
    /// lookups and direct path-component lookups.
    @Test func otherLayerExpressionsReadAllNewTextAnimationPropertiesThroughRealHost() throws {
        var comp = Composition(name: "Expr", size: .hd1080, frameRate: .fps30, duration: seconds(5))

        let seq = TextRangeSelector.sequence(
            name: "Sequence Selector 1",
            unit: .words,
            timing: TextSequenceTiming(anchorID: TextSequenceAnchor.manual, duration: seconds(1)),
            properties: [
                "progress": .number(37.5),
                "spread": .number(72),
                "amount": .number(90),
                "randomSeed": .number(14),
                "dampingRatio": .number(0.42),
                "cycles": .number(2.5),
            ]
        )
        let wig = TextRangeSelector.wiggly(
            name: "Wiggly Selector 1",
            unit: .characters,
            properties: [
                "minAmount": .number(-60),
                "maxAmount": .number(80),
                "amount": .number(75),
                "wigglesPerSecond": .number(4.5),
                "correlation": .number(35),
                "temporalPhase": .number(90),
                "randomSeed": .number(22),
                "loopKnots": .number(6),
            ]
        )
        let animator = TextAnimator(
            name: "Animator 1",
            selectors: [seq, wig],
            properties: [
                "positionEm": .vec2(0.3, 1.25),
                "opacity": .number(20),
            ]
        )
        var title = Layer.text(TextDocument(text: "Hello World"), name: "Title", in: comp)
        var data = try #require(title.source.text)
        data.animators = [animator]
        data.outline = TextOutlineAppearance(properties: [
            "start": .number(12),
            "end": .number(88),
            "widthEm": .number(0.05),
            "color": .color(RGBAColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1)),
            "fillOpacity": .number(45),
        ])
        title.source = .text(data)

        // Probe layers whose expressions read every new property on "Title".
        let checks: [(label: String, expression: String, expected: PropertyValue)] = [
            // Animator positionEm (AE .property(...), direct, index, UUID path).
            ("positionEm direct", #"thisComp.layer("Title").text.animator("Animator 1").positionEm"#, .vec2(Vec2(0.3, 1.25))),
            ("positionEm property name", #"thisComp.layer("Title").text.animator("Animator 1").property("Position (em)")"#, .vec2(Vec2(0.3, 1.25))),
            ("positionEm property id", #"thisComp.layer("Title").text.animator(1).property.positionEm"#, .vec2(Vec2(0.3, 1.25))),
            ("positionEm property index", #"thisComp.layer("Title").text.animator(1).property(1)"#, .vec2(Vec2(0.3, 1.25))),
            ("positionEm uuid", #"thisComp.layer("Title").text.animators("\#(animator.id.uuidString)").positionEm"#, .vec2(Vec2(0.3, 1.25))),

            // Sequence selector properties.
            ("seq progress", #"thisComp.layer("Title").text.animator("Animator 1").selector("Sequence Selector 1").property("Progress")"#, .number(37.5)),
            ("seq spread", #"thisComp.layer("Title").text.animator("Animator 1").selector("Sequence Selector 1").spread"#, .number(72)),
            ("seq amount", #"thisComp.layer("Title").text.animator("Animator 1").selector(1).property("Amount")"#, .number(90)),
            ("seq randomSeed", #"thisComp.layer("Title").text.animator("Animator 1").selector(1).randomSeed"#, .number(14)),
            ("seq dampingRatio", #"thisComp.layer("Title").text.animator("Animator 1").selector("Sequence Selector 1").dampingRatio"#, .number(0.42)),
            ("seq damping name", #"thisComp.layer("Title").text.animator("Animator 1").selector("Sequence Selector 1").property("Damping")"#, .number(0.42)),
            ("seq cycles", #"thisComp.layer("Title").text.animator("Animator 1").selector("Sequence Selector 1").cycles"#, .number(2.5)),
            ("seq bounces name", #"thisComp.layer("Title").text.animator("Animator 1").selector("Sequence Selector 1").property("Bounces")"#, .number(2.5)),
            ("seq uuid path", #"thisComp.layer("Title").text.animators("\#(animator.id.uuidString)").selectors("\#(seq.id.uuidString)").progress"#, .number(37.5)),

            // Wiggly selector properties.
            ("wig minAmount", #"thisComp.layer("Title").text.animator("Animator 1").selector("Wiggly Selector 1").minAmount"#, .number(-60)),
            ("wig maxAmount", #"thisComp.layer("Title").text.animator("Animator 1").selector("Wiggly Selector 1").property("Max Amount")"#, .number(80)),
            ("wig amount", #"thisComp.layer("Title").text.animator("Animator 1").selector(2).amount"#, .number(75)),
            ("wig wigglesPerSecond", #"thisComp.layer("Title").text.animator("Animator 1").selector("Wiggly Selector 1").wigglesPerSecond"#, .number(4.5)),
            ("wig wigglesSecond AE alias", #"thisComp.layer("Title").text.animator("Animator 1").selector("Wiggly Selector 1").wigglesSecond"#, .number(4.5)),
            ("wig Wiggles/Second display", #"thisComp.layer("Title").text.animator("Animator 1").selector("Wiggly Selector 1").property("Wiggles/Second")"#, .number(4.5)),
            ("wig correlation", #"thisComp.layer("Title").text.animator("Animator 1").selector("Wiggly Selector 1").correlation"#, .number(35)),
            ("wig temporalPhase", #"thisComp.layer("Title").text.animator("Animator 1").selector("Wiggly Selector 1").temporalPhase"#, .number(90)),
            ("wig randomSeed", #"thisComp.layer("Title").text.animator("Animator 1").selector("Wiggly Selector 1").randomSeed"#, .number(22)),
            ("wig loopKnots", #"thisComp.layer("Title").text.animator("Animator 1").selector("Wiggly Selector 1").loopKnots"#, .number(6)),
            ("wig loopEvery alias", #"thisComp.layer("Title").text.animator("Animator 1").selector("Wiggly Selector 1").loopEvery"#, .number(6)),
            ("wig Loop Every display", #"thisComp.layer("Title").text.animator("Animator 1").selector("Wiggly Selector 1").property("Loop Every (wiggles)")"#, .number(6)),

            // Text outline properties.
            ("outline start", #"thisComp.layer("Title").text.outline.start"#, .number(12)),
            ("outline end", #"thisComp.layer("Title").text.outline.property("End")"#, .number(88)),
            ("outline widthEm", #"thisComp.layer("Title").text.outline.widthEm"#, .number(0.05)),
            ("outline Width (em)", #"thisComp.layer("Title").text.outline.property("Width (em)")"#, .number(0.05)),
            ("outline fillOpacity", #"thisComp.layer("Title").text.outline.fillOpacity"#, .number(45)),
            ("outline color red", #"thisComp.layer("Title").text.outline.color[0]"#, .number(0.2)),
        ]

        var probes: [(label: String, layerID: UUID, path: PropertyPath, expected: PropertyValue)] = []
        var layers: [Layer] = [title]
        for (idx, check) in checks.enumerated() {
            var probe = Layer.null(name: "Probe \(idx)", in: comp)
            let path: PropertyPath
            if check.expected.kind == .vec2 {
                probe.transform.position.expression = ExpressionSource(check.expression)
                path = .position
            } else {
                probe.transform.rotation.expression = ExpressionSource(check.expression)
                path = .rotation
            }
            layers.append(probe)
            probes.append((check.label, probe.id, path, check.expected))
        }
        comp.layers = layers
        var project = Project(name: "ExprHostText")
        project.compositions = [comp]
        let evaluator = Evaluator(project: project)

        for probe in probes {
            let address = PropertyAddress(compositionID: comp.id, layerID: probe.layerID, path: probe.path)
            let err = evaluator.expressionError(for: address, at: .zero)
            #expect(err == nil, "Expression for \(probe.label) failed: \(err?.description ?? "")")
            let actual = evaluator.value(of: address, at: .zero)
            #expect(actual == probe.expected, "\(probe.label): expected \(probe.expected), got \(String(describing: actual))")
        }
    }

    /// Drives a manual-anchor sequence selector's `progress` with an expression and verifies
    /// both the evaluated property value AND the resulting `FramePlan` content key follow the
    /// expression's output (matching a layer whose `progress` is statically set to the same value,
    /// and saturating past 100%).
    @Test func drivingSequenceProgressWithAnExpressionUpdatesSampledSelectorProgress() throws {
        let rate = FrameRate.fps30
        var comp = Composition(name: "DriveProgress", size: .hd1080, frameRate: rate, duration: seconds(4))

        // Driven layer: manual sequence selector whose `progress` is `time * 50` (0% at 0s, 50% at 1s, 100% at 2s, 150% at 3s).
        let drivenSeq = TextRangeSelector.sequence(
            name: "Sequence Selector 1",
            unit: .characters,
            timing: TextSequenceTiming(anchorID: TextSequenceAnchor.manual, duration: seconds(1)),
            properties: [
                "progress": AnimatedProperty(.number(0), expression: ExpressionSource("time * 50")),
                "spread": .number(50),
            ]
        )
        let drivenAnim = TextAnimator(name: "Drive", selectors: [drivenSeq], properties: ["opacity": .number(0)])
        var drivenLayer = Layer.text(TextDocument(text: "Drive"), name: "Driven", in: comp)
        var drivenData = try #require(drivenLayer.source.text)
        drivenData.animators = [drivenAnim]
        drivenLayer.source = .text(drivenData)

        // Follower layer reading Driven's expression-evaluated progress.
        var follower = Layer.null(name: "Follower", in: comp)
        follower.transform.rotation.expression = ExpressionSource(
            #"thisComp.layer("Driven").text.animator("Drive").selector("Sequence Selector 1").property("Progress")"#
        )

        comp.layers = [drivenLayer, follower]
        var project = Project(name: "DriveProgressProject")
        project.compositions = [comp]
        let evaluator = Evaluator(project: project)

        let progressPath = PropertyPath(["text", "animators"]).appending(drivenAnim.id)
            .appending("selectors").appending(drivenSeq.id).appending("progress")
        let progressAddr = PropertyAddress(compositionID: comp.id, layerID: drivenLayer.id, path: progressPath)
        let followerAddr = PropertyAddress(compositionID: comp.id, layerID: follower.id, path: .rotation)

        // Check evaluated property values at 0s, 1s, 2s, 3s.
        for (t, expected) in [(0.0, 0.0), (1.0, 50.0), (2.0, 100.0), (3.0, 150.0)] {
            let at = seconds(t)
            #expect(evaluator.expressionError(for: progressAddr, at: at) == nil)
            #expect(evaluator.value(of: progressAddr, at: at) == .number(expected))
            #expect(evaluator.value(of: followerAddr, at: at) == .number(expected))
        }

        // Compare FramePlan content keys against a reference project with constant `progress = 50` (no expression).
        func textContentKey(in proj: Project, compID: UUID, at time: MediaTime) throws -> ContentKey {
            let plan = try #require(Evaluator(project: proj).plan(compID, RenderRequest(time: time, scale: 1)))
            #expect(plan.diagnostics.isEmpty)
            let layerPlan = try #require(plan.layers.first { $0.layerID == proj.compositions[0].layers[0].id })
            return try #require(layerPlan.samples.first).contentKey
        }

        func constantProgressProject(_ value: Double) throws -> (Project, UUID) {
            var c = Composition(name: "Ref", size: .hd1080, frameRate: rate, duration: seconds(4))
            let s = TextRangeSelector.sequence(
                name: "Sequence Selector 1", unit: .characters,
                timing: TextSequenceTiming(anchorID: TextSequenceAnchor.manual, duration: seconds(1)),
                properties: ["progress": .number(value), "spread": .number(50)]
            )
            var l = Layer.text(TextDocument(text: "Drive"), name: "Driven", in: c)
            var d = try #require(l.source.text)
            d.animators = [TextAnimator(name: "Drive", selectors: [s], properties: ["opacity": .number(0)])]
            l.source = .text(d)
            c.layers = [l]
            var p = Project(name: "Ref")
            p.compositions = [c]
            return (p, c.id)
        }

        let keyAt0 = try textContentKey(in: project, compID: comp.id, at: seconds(0))
        let keyAt1 = try textContentKey(in: project, compID: comp.id, at: seconds(1))
        let keyAt2 = try textContentKey(in: project, compID: comp.id, at: seconds(2))
        let keyAt3 = try textContentKey(in: project, compID: comp.id, at: seconds(3))

        let (ref50, ref50ID) = try constantProgressProject(50)
        let refKey50 = try textContentKey(in: ref50, compID: ref50ID, at: .zero)
        let (ref100, ref100ID) = try constantProgressProject(100)
        let refKey100 = try textContentKey(in: ref100, compID: ref100ID, at: .zero)

        // At 1s, expression evaluates to 50 -> exact same sampled selector progress (0.5) and contentKey as constant 50!
        #expect(keyAt0 != keyAt1)
        #expect(keyAt1 == refKey50)
        #expect(keyAt2 == refKey100)
        // Past 100%, TextSequenceMath.progress saturates to 1.0, so 2s (100%) and 3s (150%) share identical keys.
        #expect(keyAt3 == keyAt2)
    }
}
