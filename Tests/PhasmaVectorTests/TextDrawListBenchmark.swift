import Dispatch
import Foundation
import PhasmaCore
import PhasmaVector
import Testing

@Suite struct TextDrawListBenchmark {
    @Test func warmPlacementsFor300Glyphs() {
        guard ProcessInfo.processInfo.environment["PHASMA_S1_TEXT_BENCH"] == "1" else { return }
        let lines = ["PACK MY BOX WITH FIVE DOZEN LIQUOR JUGS", "SPHINX OF BLACK QUARTZ JUDGE MY VOW"]
        let letters = String(repeating: lines.joined().filter { !$0.isWhitespace }, count: 5)
        let characters = Array(letters.prefix(300))
        let paragraphs = stride(from: 0, to: characters.count, by: 30).map {
            String(characters[$0..<min($0 + 30, characters.count)])
        }
        let document = TextDocument(text: paragraphs.joined(separator: "\n"), style: TextStyle(fontSize: 48))
        var sequence = SampledTextAnimator.Selector(unit: .charactersExcludingSpaces, shape: .square, randomizeOrder: false,
                                                   values: ["spread": .number(60), "dampingRatio": .number(0.35)])
        sequence.kindID = TextSelectorKind.sequence
        sequence.responseID = TextSequenceResponse.spring
        var wiggly = SampledTextAnimator.Selector(unit: .charactersExcludingSpaces, shape: .square, randomizeOrder: false,
                                                 values: ["wigglesPerSecond": .number(5), "randomSeed": .number(7)])
        wiggly.kindID = TextSelectorKind.wiggly
        var text = SampledText(document: document, animators: [
            SampledTextAnimator(selectors: [sequence], values: [
                "positionEm": .vec2(Vec2(0, 0.8)), "rotation": .number(20), "scale": .vec2(Vec2(88, 110)),
            ]),
            SampledTextAnimator(selectors: [wiggly], values: ["position": .vec2(Vec2(9, 11)), "rotation": .number(8)]),
        ])
        let warmup = VectorContents.drawList(text: text)
        #expect(warmup.nodes.count == 300)
        // The runner selects only this test. These process-wide counters then attribute any
        // additional shaping to the 2,700 warm lists built by this test.
        let warm = ActivityCounters.snapshot()
        for sampleCount in [1, 8] {
            var elapsed: [Double] = []
            elapsed.reserveCapacity(300)
            var checksum = 0.0
            for frame in 0..<300 {
                let start = DispatchTime.now().uptimeNanoseconds
                for sample in 0..<sampleCount {
                    let subframe = (Double(sample) + 0.5) / Double(sampleCount)
                    let time = (Double(frame) + subframe) / 30
                    text.animators[0].selectors[0].progress = time.truncatingRemainder(dividingBy: 1.25) / 1.25
                    text.animators[1].selectors[0].time = time
                    let list = VectorContents.drawList(text: text)
                    checksum += list.bounds.x + Double(list.nodes.count)
                }
                elapsed.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            }
            elapsed.sort()
            let median = (elapsed[149] + elapsed[150]) * 0.5
            print(String(format: "S1 warm text, %d sample(s) per frame × 300: median %.3f ms, p95 %.3f ms, checksum %.2f",
                         sampleCount, median, elapsed[284], checksum))
            #expect(checksum.isFinite && checksum > 0)
        }
        #expect(ActivityCounters.snapshot().since(warm)[.textShaping] == 0)
    }
}
