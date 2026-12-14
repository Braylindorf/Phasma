// OWNER: Library workstream (O1). What each built-in text animation costs on the real engine at 1080p:
// every frame of its preview on the headline and on the wrapped paragraph, planned (CPU) and drawn
// (encode CPU, GPU), p95 and worst frame per recipe.
// Run: PHASMA_LIBRARY_COST=<file> [PHASMA_LIBRARY_ONLY=<id prefix>,…] \
//      timeout 1500 swift test -c release -Xswiftc -enable-testing -j 2 --filter TextRecipeLibraryCost
// The text effects (Round 5B), the same way: PHASMA_LIBRARY_EFFECT_COST=<file> [PHASMA_LIBRARY_ONLY=…] …
// (every frame of the effect's layer: the gesture and a second at rest, or two periods of a loop).
import Foundation
@testable import PhasmaCore
import PhasmaEval
import PhasmaTestSupport
import Testing
@testable import PhasmaRender

@Suite(.serialized)
struct TextRecipeLibraryCost {
    @Test func everyRecipeAt1080p() async throws {
        guard let output = ProcessInfo.processInfo.environment["PHASMA_LIBRARY_COST"] else { return }
        let only = ProcessInfo.processInfo.environment["PHASMA_LIBRARY_ONLY"].map { $0.split(separator: ",").map(String.init) }
        LayerEffects.registerDescriptors()
        let compositor = try Compositor()
        try await compositor.warmUp()
        let samples = TextRecipeLibraryPictures.samples(1.6, ink: .white)
        var lines = ["recipe | text | plan ms p95/max | encode ms p95/max | gpu ms p95/max"]
        func stats(_ values: [Double]) -> String {
            let sorted = values.sorted()
            return String(format: "%.2f/%.2f", sorted[min(sorted.count - 1, Int(ceil(0.95 * Double(sorted.count))) - 1)], sorted.last ?? 0)
        }
        for recipe in TextRecipeCatalog.all {
            if let only, !only.contains(where: { recipe.id.hasPrefix($0) }) { continue }
            let frames = max(Int((Double(recipe.previewDuration.ticks) / Double(FrameRate.fps30.frameDuration.ticks)).rounded()), 1)
            for sample in [samples[1], samples[2]] {
                let (project, id) = try TextRecipeLibraryPictures.project(sample, recipe: recipe, canvas: .hd1080, duration: recipe.previewDuration)
                let evaluator = Evaluator(project: project)
                var plans: [Double] = [], encodes: [Double] = [], gpus: [Double] = []
                for index in -1..<frames {
                    let time = FrameRate.fps30.time(ofFrame: max(index, 0))
                    let start = DispatchTime.now().uptimeNanoseconds
                    let plan = try #require(evaluator.plan(id, RenderRequest(time: time, scale: 1, allowsMotionBlur: false)))
                    let planned = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
                    let drawn = try await compositor.measuredRender(plan, sources: SourceFrames())
                    guard index >= 0 else { continue }
                    plans.append(planned)
                    encodes.append(drawn.encodeMilliseconds)
                    gpus.append(drawn.gpuMilliseconds)
                }
                lines.append("\(recipe.id) | \(sample.name) | \(stats(plans)) | \(stats(encodes)) | \(stats(gpus))")
                compositor.purgeCaches()
            }
        }
        try lines.joined(separator: "\n").write(toFile: output, atomically: true, encoding: .utf8)
    }

    @Test func everyEffectAt1080p() async throws {
        guard let output = ProcessInfo.processInfo.environment["PHASMA_LIBRARY_EFFECT_COST"] else { return }
        let only = ProcessInfo.processInfo.environment["PHASMA_LIBRARY_ONLY"].map { $0.split(separator: ",").map(String.init) }
        TextEffects.registerDescriptors()
        LayerEffects.registerDescriptors()
        let compositor = try Compositor()
        try await compositor.warmUp()
        let samples = TextRecipeLibraryPictures.samples(1.6, ink: .white)
        var lines = ["effect | text | plan ms p95/max | encode ms p95/max | gpu ms p95/max | plan+encode p95"]
        func p95(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            return sorted[min(sorted.count - 1, Int(ceil(0.95 * Double(sorted.count))) - 1)]
        }
        func stats(_ values: [Double]) -> String { String(format: "%.2f/%.2f", p95(values), values.max() ?? 0) }
        for entry in TextEffectLibrary.entries {
            if let only, !only.contains(where: { entry.id.hasPrefix($0) }) { continue }
            let values = TextRecipeLibraryEffectPictures.defaults(entry)
            let duration = TextRecipeLibraryEffectPictures.length(entry, values)
            let frames = TextRecipeLibraryEffectPictures.frames(duration)
            for sample in [samples[1], samples[2]] {
                let (project, id) = try TextRecipeLibraryEffectPictures.project(sample, effect: TextRecipeLibraryEffectPictures.effect(entry, values),
                                                                                canvas: .hd1080, duration: duration)
                let evaluator = Evaluator(project: project)
                var plans: [Double] = [], encodes: [Double] = [], gpus: [Double] = [], totals: [Double] = []
                for index in -1..<frames {
                    let time = FrameRate.fps30.time(ofFrame: max(index, 0))
                    let start = DispatchTime.now().uptimeNanoseconds
                    let plan = try #require(evaluator.plan(id, RenderRequest(time: time, scale: 1, allowsMotionBlur: false)))
                    let planned = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
                    let drawn = try await compositor.measuredRender(plan, sources: SourceFrames())
                    guard index >= 0 else { continue }
                    plans.append(planned)
                    encodes.append(drawn.encodeMilliseconds)
                    gpus.append(drawn.gpuMilliseconds)
                    totals.append(planned + drawn.encodeMilliseconds)
                }
                lines.append("\(entry.id) | \(sample.name) | \(stats(plans)) | \(stats(encodes)) | \(stats(gpus)) | \(String(format: "%.2f", p95(totals)))")
                compositor.purgeCaches()
            }
        }
        try lines.joined(separator: "\n").write(toFile: output, atomically: true, encoding: .utf8)
    }
}
