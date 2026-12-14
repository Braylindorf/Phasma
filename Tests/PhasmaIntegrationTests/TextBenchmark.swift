// PHASMA_TEXT_BENCH=/tmp/text-bench.txt timeout 900 swift test -c release -Xswiftc -enable-testing -j 2 --filter TextBenchmark
// PHASMA_RENDER_BENCH=1 enables stage timings. It serializes coverage tessellation for attribution.
import Foundation
import Metal
import PhasmaCore
import PhasmaEval
import Testing
@testable import PhasmaEngine
@testable import PhasmaRender

@Suite(.serialized)
struct TextBenchmark {
    private let warmFrames = 12
    private let timedFrames = 300

    private struct Fixture {
        var name: String
        var text: String
        var fontSize: Double
        var sigma: Double = 0
        var shutter = 1
        var contour = false
        var outlineFillOpacity: Double? = nil
        var halo = false
        var scale: Double = 1
        var size = PixelSize.hd1080
    }

    @Test func textReleaseTimings() async throws {
        guard let path = ProcessInfo.processInfo.environment["PHASMA_TEXT_BENCH"] else { return }
        let paragraph = Array(repeating: "QUICK BROWN FOXES JUMP OVER LAZY DOG", count: 10).joined(separator: "\n")
        let control = Array(repeating: "QUICK BROWN FOXES JUMP OVER LAZY DOG", count: 3).joined(separator: "\n")
        let title = "MOTION\nGRAPHICS"
        let fixtures = [
            Fixture(name: "T1 90 x 72", text: control, fontSize: 72),
            Fixture(name: "T1 13 x 220", text: "PHASMA TITLING", fontSize: 220),
            Fixture(name: "T1/T2 300 x 48 sigma0 1x", text: paragraph, fontSize: 48),
            Fixture(name: "T2 300 x 48 sigma0 8x", text: paragraph, fontSize: 48, shutter: 8),
            Fixture(name: "T2 300 x 48 sigma8 1x", text: paragraph, fontSize: 48, sigma: 8),
            Fixture(name: "T2 300 x 48 sigma8 8x", text: paragraph, fontSize: 48, sigma: 8, shutter: 8),
            Fixture(name: "T2 90 x 72 sigma12 1x", text: control, fontSize: 72, sigma: 12),
            Fixture(name: "T3 1080p contour only", text: title, fontSize: 300, contour: true),
            Fixture(name: "T3 1080p contour plus halo", text: title, fontSize: 300, contour: true, halo: true),
            Fixture(name: "T3 UHD half", text: title, fontSize: 600, contour: true, halo: true, scale: 0.5, size: .uhd4K),
            Fixture(name: "T3 UHD full", text: title, fontSize: 600, contour: true, halo: true, size: .uhd4K),
        ] + [0.0, 100.0].flatMap { fillOpacity in
            [false, true].map { halo in
                Fixture(name: "Outline 95 glyphs fill \(Int(fillOpacity)) halo \(halo)",
                        text: TextBenchmarkOutline.paragraph, fontSize: 61,
                        outlineFillOpacity: fillOpacity, halo: halo)
            }
        }

        let services = try EngineServices()
        try await services.compositor.warmUp()
        let device = try RenderDevice.shared()
        var lines = ["Each row contains \(timedFrames) timed frames after \(warmFrames) warm frames. Allocation counters are totals after warm-up."]
        let packedOnly = ProcessInfo.processInfo.environment["PHASMA_TEXT_BENCH_PACKED_ONLY"] == "1"
        let outlineOnly = ProcessInfo.processInfo.environment["PHASMA_TEXT_BENCH_OUTLINE_ONLY"] == "1"
        for fixture in fixtures where !outlineOnly || fixture.outlineFillOpacity != nil {
            let modes = fixture.sigma > 0 && fixture.shutter == 1 && !packedOnly ? [false, true] : [true]
            for packed in modes {
                let line = try await FrameEncoder.$usesPackedBlur.withValue(packed) {
                    try await measure(fixture, in: services, device: device)
                }
                lines.append(line)
                print(line)
                try lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
            }
        }
        if outlineOnly { return }
        let isolated = try await measureHaloAlone(in: services, device: device)
        lines.append(isolated)
        print(isolated)
        try lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        try await TextBenchmarkEnergy().energyRows(in: services, device: device) { row in
            lines.append(row)
            print(row)
            try lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    private func measureHaloAlone(in services: EngineServices, device: RenderDevice) async throws -> String {
        services.compositor.purgeCaches()
        let size = PixelSize.hd1080
        var comp = Composition(name: "Full-frame contour source", size: size)
        let style = TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 300, fillColor: nil,
                              strokeColor: .white, strokeWidth: 10)
        comp.layers = [Layer.text(TextDocument(text: "MOTION\nGRAPHICS", style: style, justification: .center),
                                  name: "Title", position: Vec2(960, 400), in: comp)]
        var project = Project()
        project.compositions = [comp]
        let evaluator = services.mediaPlanning(for: project).evaluator(for: project)
        let plan = try #require(evaluator.plan(comp.id, RenderRequest(time: .zero, intent: .final)))
        let frame = try await services.compositor.render(plan, sources: SourceFrames(), options: .init(highPrecision: true))
        // The stroke is white, so its premultiplied samples are the same in linear and display.
        let input = try device.makeTexture(from: frame)
        let effect = EnergyHaloEffect()
        var gpu: [Double] = []
        var warm = 0
        for index in 0..<(warmFrames + timedFrames) {
            if index == warmFrames { warm = device.textures.allocations }
            let command = try #require(device.queue.makeCommandBuffer())
            let context = EffectContext(device: device, commandBuffer: command, frameSize: size, renderScale: 1, time: .zero)
            context.layerRect = Rect(x: 0, y: 0, width: Double(size.width), height: Double(size.height))
            context.usesLinearInput = true
            _ = try effect.render(input, params: ["radius": .number(96)], in: context)
            await context.commitAndWait()
            try #require(command.status == .completed)
            if index >= warmFrames { gpu.append((command.gpuEndTime - command.gpuStartTime) * 1e3) }
        }
        return "T3 1080p halo alone GPU \(stats(gpu)) | transient textures \(device.textures.allocations - warm)"
    }

    private func measure(_ fixture: Fixture, in services: EngineServices, device: RenderDevice) async throws -> String {
        services.compositor.purgeCaches()
        var comp = Composition(name: fixture.name, size: fixture.size, duration: MediaTime(seconds: 11))
        comp.motionBlur = MotionBlurSettings(samplesPerFrame: fixture.shutter)
        let middle = Double(fixture.size.width) / 2
        let contourColor = RGBAColor(red: 0.82, green: 0.92, blue: 1)
        // With no styled stroke, the unused width separates equivalent text sources in the
        // evaluator's shared bounds cache. Measure each blur mode and both halo states cold.
        let unusedWidth = FrameEncoder.usesPackedBlur && !(fixture.outlineFillOpacity != nil && fixture.halo) ? 0.0 : 1.0
        let style = TextStyle(fontName: fixture.outlineFillOpacity == nil ? "HelveticaNeue-Bold" : "Palatino-Roman",
                              fontSize: fixture.fontSize,
                              fillColor: fixture.contour ? nil : .white, strokeColor: fixture.contour ? contourColor : nil,
                              strokeWidth: fixture.contour ? fixture.fontSize * 0.035 : unusedWidth)
        let document = TextDocument(text: fixture.text, style: style, justification: .center)
        var layer = Layer.text(document, name: "Title", position: Vec2(middle, fixture.contour ? 400 * Double(fixture.size.height) / 1080 : fixture.fontSize + 90), in: comp)
        layer.switches.hasMotionBlur = fixture.shutter > 1

        if let fillOpacity = fixture.outlineFillOpacity {
            layer = try TextBenchmarkOutline.layer(in: comp, document: document, fillOpacity: fillOpacity, halo: fixture.halo)
        } else if fixture.contour {
            // Exercise a different placement each frame. The contour and halo are held so this
            // also measures the normal warm content cache's effect on this edit.
            layer.transform.position = AnimatedProperty(.vec2(Vec2(middle, 0)), keyframes: [
                Keyframe(time: .zero, value: .vec2(Vec2(middle - 11, 400 * Double(fixture.size.height) / 1080))),
                Keyframe(time: comp.duration, value: .vec2(Vec2(middle + 11, 400 * Double(fixture.size.height) / 1080))),
            ])
            if fixture.halo {
                let descriptor = try #require(EffectCatalog.descriptor(for: "stylize.energyHalo"))
                var effect = descriptor.makeInstance()
                effect.params["radius"] = .number(96)
                // Re-run the halo every frame while holding the title shape and padded raster size.
                effect.params["intensity"] = AnimatedProperty(.number(100), keyframes: [
                    Keyframe(time: .zero, value: .number(100)),
                    Keyframe(time: comp.duration, value: .number(180)),
                ])
                layer.effects = [effect]
            }
        } else if case .text(var data) = layer.source {
            var selector = TextRangeSelector(unit: .charactersExcludingSpaces, shape: .rampUp)
            selector.properties["amount"] = AnimatedProperty(.number(12), keyframes: [
                Keyframe(time: .zero, value: .number(12)),
                Keyframe(time: comp.duration, value: .number(96)),
            ])
            var pose = TextAnimator(selectors: [selector])
            pose.properties["position"] = AnimatedProperty(.vec2(Vec2(6, 40)))
            pose.properties["rotation"] = AnimatedProperty(.number(28))
            pose.properties["scale"] = AnimatedProperty(.vec2(Vec2(120, 116)))
            pose.properties["opacity"] = AnimatedProperty(.number(30))
            data.animators = [pose]
            if fixture.sigma > 0 {
                var blur = TextAnimator(selectors: [])
                blur.properties["blur"] = .vec2(fixture.sigma, fixture.sigma)
                data.animators.append(blur)
            }
            layer.source = .text(data)
        }
        comp.layers = [layer]
        var project = Project(name: fixture.name)
        project.compositions = [comp]
        if let issue = project.validate().first { throw PhasmaError(issue.message) }
        let evaluator = services.mediaPlanning(for: project).evaluator(for: project)

        var cpu: [Double] = [], gpu: [Double] = [], planTimes: [Double] = [], encodeTimes: [Double] = []
        var hash: [Double] = [], flatten: [Double] = [], sweep: [Double] = [], upload: [Double] = [], rasterEncode: [Double] = []
        var atlasPasses = 0, directFillPasses = 0, isolatedGroups = 0, spans = 0
        var lists = 0, misses = 0, blurPasses = 0
        var texturesAtWarm = 0, pagesAtWarm = 0
        var lastAllocations = 0
        var allocationFrames: [Int] = []
        var lastKey: ContentKey?
        for index in 0..<(warmFrames + timedFrames) {
            if index == warmFrames {
                texturesAtWarm = device.textures.allocations
                lastAllocations = texturesAtWarm
                pagesAtWarm = services.compositor.coverageAtlasPageAllocations
            }
            let time = comp.frameRate.time(ofFrame: index + 1)
            let start = benchmarkNow()
            let plan = try #require(evaluator.plan(comp.id, RenderRequest(time: time, scale: fixture.scale, intent: .final)))
            let planning = elapsed(since: start)
            #expect(plan.shutter.count == fixture.shutter)
            if let lastKey { #expect(lastKey != plan.key) }
            lastKey = plan.key

            // Text fixtures have no media requests. Call the compositor directly to bypass finished frames.
            let frame = try await services.compositor.measuredRender(plan, sources: SourceFrames())
            guard index >= warmFrames else { continue }
            cpu.append(planning + frame.encodeMilliseconds)
            planTimes.append(planning)
            encodeTimes.append(frame.encodeMilliseconds)
            gpu.append(frame.gpuMilliseconds)
            lists += frame.counts.vectors
            misses += frame.atlasMisses
            blurPasses += frame.counts.glyphBlurPasses
            if fixture.outlineFillOpacity != nil {
                let allocated = device.textures.allocations
                if allocated > lastAllocations { allocationFrames.append(index + 1) }
                lastAllocations = allocated
            }
            if RasterTimings.enabled {
                hash.append(Double(frame.raster.hashAndNormalize) / 1e6)
                flatten.append(Double(frame.raster.flatten) / 1e6)
                sweep.append(Double(frame.raster.sweep) / 1e6)
                upload.append(Double(frame.raster.upload) / 1e6)
                rasterEncode.append(Double(frame.raster.encode - min(frame.raster.upload, frame.raster.encode)) / 1e6)
                atlasPasses += frame.raster.atlasPasses
                directFillPasses += frame.raster.directFillPasses
                isolatedGroups += frame.raster.isolatedGroups
                spans += frame.raster.spans
            }
        }
        let mode = FrameEncoder.usesPackedBlur ? "packed" : "isolated"
        let raster = flatten.isEmpty ? "" :
            " | raster hash/normalize \(stats(hash)), flatten \(stats(flatten)), sweep \(stats(sweep)), upload \(stats(upload)), encode \(stats(rasterEncode))" +
            " | atlas passes \(atlasPasses), direct fill passes \(directFillPasses), isolated groups \(isolatedGroups), spans \(spans)"
        return "\(fixture.name) [\(mode)] CPU \(stats(cpu)) GPU \(stats(gpu)) | " +
            "plan \(stats(planTimes)), encode \(stats(encodeTimes)) | draw-list requests \(lists), atlas misses \(misses), glyph blur passes \(blurPasses), " +
            "transient textures \(device.textures.allocations - texturesAtWarm), " +
            "atlas pages \(services.compositor.coverageAtlasPageAllocations - pagesAtWarm)" +
            (allocationFrames.isEmpty ? "" : " (texture allocation frames \(allocationFrames))") + raster
    }

    private func stats(_ values: [Double]) -> String {
        let sorted = values.sorted()
        let p95 = Int(ceil(0.95 * Double(sorted.count))) - 1
        return String(format: "median %.2f p95 %.2f ms", sorted[sorted.count / 2], sorted[p95])
    }
}
