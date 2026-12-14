// OWNER: Render workstream (S2). The lead's Round 5 baseline: what animated text cost before the round.
// Run: PHASMA_TEXT_PROBE=<file> swift test -c release -Xswiftc -enable-testing --filter TextBaselineProbe
import Foundation
import PhasmaCore
import PhasmaEval
import PhasmaTestSupport
import Testing
@testable import PhasmaEngine
@testable import PhasmaRender

@Suite(.serialized)
struct TextBaselineProbe {
    @Test func animatedTextCost() async throws {
        guard let output = ProcessInfo.processInfo.environment["PHASMA_TEXT_PROBE"] else { return }
        let services = try EngineServices()
        try await services.compositor.warmUp()
        var lines: [String] = []
        let paragraph = "THE QUICK BROWN FOX JUMPS OVER\nA LAZY DOG AND KEEPS RUNNING ON\nUNTIL THE LAST FRAME IS DRAWN"
        let long = (0..<10).map { _ in "THE QUICK BROWN FOX JUMPS OVER LAZY" }.joined(separator: "\n")
        let cases: [(String, String, Double, Vec2, Bool)] = [
            ("animated 48px 300 glyphs", long, 48, .zero, true),
            ("animated 48px 300 glyphs + blur", long, 48, Vec2(8, 8), true),
            ("static 72px 90 glyphs", paragraph, 72, .zero, false),
            ("animated 72px 90 glyphs", paragraph, 72, .zero, true),
            ("animated 72px 90 glyphs + blur", paragraph, 72, Vec2(12, 12), true),
            ("animated 220px 13 glyphs", "PHASMA MOTION", 220, .zero, true),
            ("animated 220px 13 glyphs + blur", "PHASMA MOTION", 220, Vec2(12, 12), true),
        ]
        for (name, string, size, blur, animated) in cases {
            var comp = Composition(name: name, size: .hd1080, duration: MediaTime(seconds: 4))
            var layer = Layer.text(TextDocument(text: string, style: TextStyle(fontName: "Helvetica-Bold", fontSize: size)),
                                   name: "Title", position: Vec2(80, size > 100 ? 400 : 120), in: comp)
            if animated, case .text(var data) = layer.source {
                var selector = TextRangeSelector(shape: .rampUp)
                selector.properties["offset"] = AnimatedProperty(.number(-100), keyframes: [
                    Keyframe(time: .zero, value: .number(-100)),
                    Keyframe(time: MediaTime(seconds: 4), value: .number(100)),
                ])
                var animator = TextAnimator(selectors: [selector])
                animator.properties["position"] = AnimatedProperty(.vec2(Vec2(0, 60)))
                animator.properties["rotation"] = AnimatedProperty(.number(45))
                animator.properties["scale"] = AnimatedProperty(.vec2(Vec2(150, 150)))
                animator.properties["opacity"] = AnimatedProperty(.number(0))
                if blur != .zero { animator.properties["blur"] = AnimatedProperty(.vec2(blur)) }
                data.animators = [animator]
                layer.source = .text(data)
            }
            comp.layers = [layer]
            var project = Project(name: name)
            project.compositions = [comp]
            if let issue = project.validate().first { throw PhasmaError(issue.message) }
            let evaluator = services.mediaPlanning(for: project).evaluator(for: project)
            var plans: [Double] = [], encodes: [Double] = [], gpus: [Double] = []
            for index in -1..<120 {
                let time = comp.frameRate.time(ofFrame: max(index, 0))
                let start = benchmarkNow()
                let plan = try #require(evaluator.plan(comp.id, RenderRequest(time: time, scale: 1)))
                let planned = benchmarkNow()
                let sources = try await services.gather(plan, project: project, access: .exact, originals: true)
                let draw = try await services.compositor.measuredRender(plan, sources: sources.sources)
                guard index >= 0 else { continue }
                plans.append(elapsed(since: start, until: planned))
                encodes.append(draw.encodeMilliseconds)
                gpus.append(draw.gpuMilliseconds)
            }
            func stats(_ v: [Double]) -> String {
                let s = v.sorted()
                return String(format: "median %.2f p95 %.2f max %.2f", s[s.count / 2], s[Int(ceil(0.95 * Double(s.count))) - 1], s[s.count - 1])
            }
            lines.append("\(name): plan ms \(stats(plans)) | encode ms \(stats(encodes)) | gpu ms \(stats(gpus))")
            services.compositor.purgeCaches()
        }
        try lines.joined(separator: "\n").write(toFile: output, atomically: true, encoding: .utf8)
    }
}
