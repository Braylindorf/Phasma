import Foundation
import PhasmaCore
import Testing
@testable import PhasmaVector

@Suite struct TextSelectorTests {
    @Test func sequenceSpreadAndOrderOnLogicalUnits() {
        let characters = SelectorUnits(TextLayout(TextDocument(text: "אבג")))
        let expected: [(String, [Double])] = [
            (TextSequenceOrder.forward, [1, 0.5, 0]),
            (TextSequenceOrder.reverse, [0, 0.5, 1]),
            (TextSequenceOrder.seeded, [0.5, 0, 1]),
        ]
        for (order, values) in expected {
            var selector = sequence(progress: 0.5, order: order, spread: 60)
            let weights = characters.weights([selector])
            #expect(zip(weights, values).allSatisfy { abs($0 - $1) < 1e-12 })
            selector.values["spread"] = .number(0)
            #expect(characters.weights([selector]) == [0.5, 0.5, 0.5])
            selector.values["spread"] = .number(100)
            selector.progress = 0
            #expect(characters.weights([selector]) == [0, 0, 0])
            selector.progress = 1
            #expect(characters.weights([selector]) == [1, 1, 1])
            selector.progress = 0.25
            #expect(characters.weights([selector]) == values.map { $0 == 1 ? 1 : 0 })
        }
        var single = sequence(progress: 0.3, order: TextSequenceOrder.reverse, spread: 100)
        single.unit = .words
        #expect(SelectorUnits(TextLayout(TextDocument(text: "Solo"))).weights([single]) == Array(repeating: 0.3, count: 4))
        #expect(SelectorUnits(TextLayout(TextDocument(text: " "))).weights([single]) == [0])
        #expect(SelectorUnits(TextLayout(TextDocument())).weights([single]).isEmpty)
    }

    @Test func springOvershootsTheGlyphRestPositionAndReturns() throws {
        let document = TextDocument(text: "H")
        let rest = VectorContents.drawList(text: SampledText(document: document)).bounds.y
        var selector = sequence(progress: 0, order: TextSequenceOrder.forward, spread: 0)
        selector.responseID = TextSequenceResponse.spring
        selector.polarityID = TextSequencePolarity.reveal
        selector.values["dampingRatio"] = .number(0.2)
        selector.values["cycles"] = .number(2)

        func y(_ progress: Double, polarity: String) -> Double {
            var sampled = selector
            sampled.progress = progress
            sampled.polarityID = polarity
            let animator = SampledTextAnimator(selectors: [sampled], values: ["position": .vec2(Vec2(0, 40))])
            return VectorContents.drawList(text: SampledText(document: document, animators: [animator])).bounds.y
        }
        #expect(y(0, polarity: TextSequencePolarity.reveal) == rest + 40)
        #expect(y(0.255, polarity: TextSequencePolarity.reveal) < rest - 15)
        #expect(y(1, polarity: TextSequencePolarity.reveal) == rest)
        #expect(y(0, polarity: TextSequencePolarity.apply) == rest)
        #expect(y(0.255, polarity: TextSequencePolarity.apply) > rest + 55)
        #expect(y(1, polarity: TextSequencePolarity.apply) == rest + 40)
    }

    @Test func wordSelectorsCountPunctuationAndHyphensInLogicalOrder() {
        let layout = TextLayout(TextDocument(text: "dawn,\u{00a0}—\tpre-dawn\nאב!"))
        let units = SelectorUnits(layout)
        #expect(units.words == [0, 0, 0, 0, 0, -1, 1, -1, 2, 2, 2, 2, 2, 2, 2, 2, -1, 3, 3, 3])
        #expect(units.wordCount == 4)

        var step = range(unit: .words, amount: 100)
        step.values["end"] = .number(50)
        #expect(units.weights([step]) == units.words.map { (0..<2).contains($0) ? 1 : 0 })

        var reverse = sequence(progress: 0.2, order: TextSequenceOrder.reverse, spread: 100)
        reverse.unit = .words
        #expect(units.weights([reverse]) == units.words.map { $0 == 3 ? 1 : 0 })

        var wiggle = range(unit: .words, amount: 100)
        wiggle.kindID = TextSelectorKind.wiggly
        let weights = units.weights([wiggle])
        #expect(weights[0] == weights[4] && weights[8] == weights[11] && weights[17] == weights[19])
        #expect(weights[5] == 0 && weights[7] == 0 && weights[16] == 0)
        #expect(weights[6] != 0)
    }

    @Test func modesFoldPerCharacterWithUncountedSpaces() {
        let units = SelectorUnits(TextLayout(TextDocument(text: "A B")))
        var a = range(unit: .characters, amount: 75)
        a.modeID = TextSelectorMode.subtract // The first supported selector still seeds at +0.75.
        a.values["smoothness"] = .number(0)
        var b = range(unit: .charactersExcludingSpaces, amount: -50)
        b.values["smoothness"] = .number(0)
        var unknown = a
        unknown.modeID = "future"
        let cases: [(String, [Double])] = [
            (TextSelectorMode.add, [0.25, 0.75, 0.25]),
            (TextSelectorMode.subtract, [1.25, 0.75, 1.25]),
            (TextSelectorMode.intersect, [-0.375, 0, -0.375]),
            (TextSelectorMode.min, [-0.5, 0, -0.5]),
            (TextSelectorMode.max, [0.75, 0.75, 0.75]),
            (TextSelectorMode.difference, [1.25, 0.75, 1.25]),
        ]
        for (mode, expected) in cases {
            b.modeID = mode
            #expect(units.weights([unknown, a, b]) == expected)
        }
        #expect(units.weights([]) == [1, 1, 1])
        #expect(units.weights([unknown]) == [0, 0, 0])
        var empty = range(unit: .words, amount: 100)
        empty.modeID = TextSelectorMode.intersect
        let whitespace = SelectorUnits(TextLayout(TextDocument(text: " ")))
        #expect(whitespace.weights([a, empty]) == [0])
    }

    @Test func wigglyMatchesKnotsAndLoopsAcrossNegativeTime() {
        let units = SelectorUnits(TextLayout(TextDocument(text: "ABC")))
        var wiggle = range(unit: .characters, amount: 50)
        wiggle.kindID = TextSelectorKind.wiggly
        wiggle.values["randomSeed"] = .number(7)
        wiggle.values["correlation"] = .number(25)
        wiggle.values["temporalPhase"] = .number(90)
        wiggle.values["loopKnots"] = .number(3)
        wiggle.values["minAmount"] = .number(10)
        wiggle.values["maxAmount"] = .number(80)
        wiggle.time = -0.25 // q = -0.25, so interpolate knots 2 and 0 by smoothstep(0.75).
        func knot(_ j: Int64, _ k: UInt64) -> Double {
            var random = StableRandom(seed: 7 ^ (UInt64(bitPattern: j) &* 0x9e3779b97f4a7c15) ^ (k &* 0xbf58476d1ce4e5b9))
            return random.signedUnit()
        }
        func channel(_ j: Int64) -> Double { knot(j, 2) * 0.15625 + knot(j, 0) * 0.84375 }
        let expected = (0..<3).map { j in (10 + 35 * (1 + 0.75 * channel(Int64(j)) + 0.25 * channel(-1))) / 200 }
        let negative = units.weights([wiggle])
        #expect(zip(negative, expected).allSatisfy { abs($0 - $1) < 1e-12 })
        #expect(Set(negative).count == 3)
        wiggle.time += 1.5
        #expect(units.weights([wiggle]) == negative)
        wiggle.time = -0.125 // exactly at a seam, with phase included
        let seam = units.weights([wiggle])
        wiggle.time += 1.5
        #expect(units.weights([wiggle]) == seam)
        wiggle.values["correlation"] = .number(100)
        #expect(Set(units.weights([wiggle])).count == 1)
        wiggle.values["wigglesPerSecond"] = .number(0)
        let frozen = units.weights([wiggle])
        wiggle.time = 11.25
        #expect(units.weights([wiggle]) == frozen)
    }

    @Test func combiningMarksAndEmojiCountAsOneUnitEach() {
        let layout = TextLayout(TextDocument(text: "e\u{301}👩‍🚀Z"))
        let units = SelectorUnits(layout)
        #expect(units.graphemes == [0..<2, 2..<7, 7..<8])
        let selector = sequence(progress: 0.5, order: TextSequenceOrder.forward, spread: 60)
        let weights = units.weights([selector])
        #expect(zip(weights, [1, 0.5, 0]).allSatisfy { abs($0 - $1) < 1e-12 })
        #expect(layout.glyphs.allSatisfy { units.interval(for: $0.range).count == 1 })
    }

    @Test func legacyRangesProduceTheSameListIncludingLigaturesAndRandomOrder() throws {
        let document = TextDocument(text: "office pig\nfix up", style: TextStyle(fontName: "HelveticaNeue", fontSize: 58))
        let layout = TextLayout(document)
        #expect(layout.glyphs.contains { document.text.utf16.count > $0.range.count && $0.range.count > 1 })
        let groups: [TextSelectorUnit: [Int]] = [
            .characters: Array(0..<17),
            .charactersExcludingSpaces: [0, 1, 2, 3, 4, 5, -1, 6, 7, 8, -1, 9, 10, 11, -1, 12, 13],
            .words: [0, 0, 0, 0, 0, 0, -1, 1, 1, 1, -1, 2, 2, 2, -1, 3, 3],
            .lines: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, -1, 1, 1, 1, 1, 1, 1],
        ]
        for unit in TextSelectorUnit.allCases {
            let indices = try #require(groups[unit])
            let count = (indices.max() ?? -1) + 1
            var order = Array(0..<count)
            var random = StableRandom(seed: 7)
            for i in (1..<count).reversed() { order.swapAt(i, Int(random.next() % UInt64(i + 1))) }
            let square = range(unit: unit, amount: 75)
            let ramp = SampledTextAnimator.Selector(unit: unit, shape: .rampUp, randomizeOrder: true,
                                                  values: ["randomSeed": .number(7), "amount": .number(75)])
            // The pre-Round-5 list paints each shaped glyph, translates it by the mean of
            // the two additive range weights, and unions the translated cached ink bounds.
            var expected = DrawList.empty
            for glyph in layout.glyphs where !glyph.outline.isEmpty {
                let weights = glyph.range.map { character in
                    let i = indices[character]
                    guard i >= 0 else { return 0.0 }
                    let center = (Double(i) + 0.5) / Double(count)
                    let half = 1 / (2 * Double(count))
                    let full = min(max((min(center + half, 1) - max(center - half, 0)) / (2 * half), 0), 1) * 0.75
                    return full + (Double(order[i]) + 0.5) / Double(count) * 0.75
                }
                let shift = Vec2(0, 40 * (weights.reduce(0, +) / Double(weights.count)))
                expected.nodes.append(.fill(DrawFill(path: glyph.outline.translated(by: shift), paint: .solid(.white))))
                expected.bounds = expected.bounds.union(glyph.inkBounds.translated(by: shift))
            }
            let animation = SampledTextAnimator(selectors: [square, ramp], values: ["position": .vec2(Vec2(0, 40))])
            let actual = VectorContents.drawList(text: SampledText(document: document, animators: [animation]))
            #expect(actual == expected, "Legacy range unit: \(unit)")

            let overlapped = SampledTextAnimator(selectors: [square, square], values: ["position": .vec2(Vec2(0, 40))])
            #expect(abs(VectorContents.drawList(text: SampledText(document: document, animators: [overlapped])).bounds.y
                        - VectorContents.drawList(text: SampledText(document: document)).bounds.y - 60) < 1e-10)
        }
    }
}

private extension SelectorUnits {
    func weights(_ selectors: [SampledTextAnimator.Selector]) -> [Double] {
        var result: [Double] = [], scratch: [Double] = []
        weights(for: selectors, into: &result, unitWeights: &scratch)
        return result
    }
}

private func range(unit: TextSelectorUnit, amount: Double) -> SampledTextAnimator.Selector {
    SampledTextAnimator.Selector(unit: unit, shape: .square, randomizeOrder: false, values: ["amount": .number(amount)])
}

private func sequence(progress: Double, order: String, spread: Double) -> SampledTextAnimator.Selector {
    var selector = range(unit: .characters, amount: 100)
    selector.kindID = TextSelectorKind.sequence
    selector.orderID = order
    selector.responseID = TextSequenceResponse.linear
    selector.polarityID = TextSequencePolarity.apply
    selector.progress = progress
    selector.values["randomSeed"] = .number(7)
    selector.values["spread"] = .number(spread)
    return selector
}
