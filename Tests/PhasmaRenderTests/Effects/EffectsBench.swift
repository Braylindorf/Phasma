import Foundation
import Metal
import PhasmaCore
import Testing
@testable import PhasmaRender

@Suite struct EffectsBench {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PHASMA_EFFECT_BENCH"] == "1"))
    func warmed1080pGPU() async throws {
        typealias F = EffectFixtures
        let device = try RenderDevice.shared()
        let start = ContinuousClock.now
        let count = try LayerEffects.warmUp(on:device)
        let warmup = start.duration(to:.now)
        print("W5 warm-up: \(count) pipelines in \(warmup); GPU: \(device.device.name)")
        let rect = Rect(x:0,y:0,width:1920,height:1080)
        let picture = try F.Picture(device:device,rect:rect) { x,y in F.sample(x:x/6,y:y/4.5) }
        let map = try F.Picture(device:device,rect:rect) { x,_ in
            let f = Float(x/1920)
            return SIMD4(f,f,f,1)
        }
        let time = MediaTime(seconds:0.375)
        var rows = ["effect\tGPU median ms\tGPU p95 ms"]
        let requested = ProcessInfo.processInfo.environment["PHASMA_EFFECT_BENCH_FILTER"]?.split(separator: ",") ?? []
        let warmupFrames = requested.isEmpty ? 3 : 8
        let sampleCount = requested.isEmpty ? 9 : 120
        for effect in LayerEffects.all where requested.isEmpty || requested.contains(Substring(effect.descriptor.id)) {
            let id = effect.descriptor.id
            let params = F.active(id,benchmark:true)
            var variants = [(id, effect)]
            if let lumetri = effect as? LumetriEffect, !requested.isEmpty {
                variants.insert((id + " (Round 2 shader)", lumetri.general), at: 0)
            }
            var timings = [[Double]](repeating: [], count: variants.count)
            for i in 0..<(warmupFrames + sampleCount) {
                for offset in variants.indices {
                    let index = (i + offset) % variants.count
                    let (label, variant) = variants[index]
                    let command = try #require(device.queue.makeCommandBuffer())
                    let ctx = EffectContext(device:device,commandBuffer:command,frameSize:picture.size,renderScale:1,time:time)
                    let result = try F.encode(variant,input:picture,map:map,params:params,time:time,in:ctx)
                    #expect(result !== picture.texture, "\(label) benchmark exercises the effect")
                    await ctx.commitAndWait()
                    #expect(command.status == .completed, "\(label) \(String(describing:command.error))")
                    let milliseconds = (command.gpuEndTime-command.gpuStartTime)*1000
                    #expect(milliseconds > 0, "\(label) GPU timestamp")
                    if i >= warmupFrames { timings[index].append(milliseconds) }
                }
            }
            for ((label, _), timings) in zip(variants, timings) {
                let samples = timings.sorted()
                let median = samples[samples.count / 2]
                let p95 = samples[Int(ceil(Double(samples.count) * 0.95)) - 1]
                rows.append("\(label)\t\(String(format:"%.3f", median))\t\(String(format:"%.3f", p95))")
            }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Phasma-W5",isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        let url = directory.appendingPathComponent("effects-gpu-1080p.tsv")
        let report = rows.joined(separator:"\n")
        try report.write(to:url,atomically:true,encoding:.utf8)
        print(report)
        print("W5 benchmarks: \(url.path)")
    }
}
