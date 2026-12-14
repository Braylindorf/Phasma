// PHASMA_ENERGY_BENCH=/tmp/energy-bench.txt timeout 900 swift test -c release -Xswiftc -enable-testing -j 2 --filter 'TextBenchmarkEnergy/energyReleaseTimings'
// PHASMA_ENERGY_STAGES=1 adds Metal stage timestamps for one warm frame in each row.
import Foundation
import PhasmaCore
import PhasmaEval
import Testing
@testable import PhasmaEngine
@testable import PhasmaRender

@Suite(.serialized)
struct TextBenchmarkEnergy {
    private let effectID = "generate.energy"

    @Test func lineAndMaskSourcesUseTheLayerClock() async throws {
        let services = try EngineServices()
        let descriptor = try #require(EffectCatalog.descriptor(for: effectID))
        let size = PixelSize(width: 320, height: 192)
        var comp = Composition(name: "Energy sources", size: size, duration: MediaTime(seconds: 3))
        var layer = Layer.solid(color: .clear, size: PixelSize(width: 24, height: 20), in: comp)
        layer.transform = LayerTransform(anchor: .zero, position: Vec2(20, 80))
        let path = BezierPath(vertices: [PathVertex(x: 52, y: 9), PathVertex(x: 260, y: 9)], isClosed: false)
        layer.masks = [Mask(path: path, mode: .none)]
        var line = descriptor.makeInstance()
        line.params["coreSource"] = AnimatedProperty(.choice(2))
        line.params["startPoint"] = .vec2(52, 9)
        line.params["endPoint"] = .vec2(260, 9)
        var project = Project()

        func plans(for effect: EffectInstance) throws -> (FramePlan, FramePlan) {
            layer.effects = [effect]
            comp.layers = [layer]
            project.compositions = [comp]
            let evaluator = services.mediaPlanning(for: project).evaluator(for: project)
            let first = try #require(evaluator.plan(comp.id, RenderRequest(time: .zero)))
            let second = try #require(evaluator.plan(comp.id, RenderRequest(time: MediaTime(seconds: 0.7))))
            return (first, second)
        }

        let (linePlan, laterLinePlan) = try plans(for: line)
        #expect(linePlan.layers.first?.centerSample.effects.first?.params["contours"]?.path == path)
        let first = try await services.compositor.render(linePlan, sources: SourceFrames())
        let later = try await services.compositor.measuredRender(laterLinePlan, sources: SourceFrames())
        let x = 225, y = 89
        let core = try #require(PixelBuffers.pixel(in: first.pixelBuffer, x: x, y: y))
        #expect(core.a > 230)
        #expect(PixelBuffers.pixel(in: later.frame.pixelBuffer, x: x, y: y)?.a == core.a)
        #expect(linePlan.key == laterLinePlan.key)
        #expect(linePlan.layers.first?.centerSample.contentKey == laterLinePlan.layers.first?.centerSample.contentKey)
        #expect(later.counts.cacheHits > 0 && later.counts.effects == 0)

        var mask = line
        mask.params["coreSource"] = AnimatedProperty(.choice(1))
        mask.params["coreDistortion"] = .number(15)
        mask.params["coreNoiseSpeed"] = .number(1.5)
        let (maskPlan, laterMaskPlan) = try plans(for: mask)
        #expect(maskPlan.layers.first?.centerSample.effects.first?.params["contours"]?.path == path)
        #expect(maskPlan.key != laterMaskPlan.key)
        let start = try await services.compositor.render(maskPlan, sources: SourceFrames())
        let end = try await services.compositor.render(laterMaskPlan, sources: SourceFrames())
        #expect((70..<112).contains { row in
            PixelBuffers.pixel(in: start.pixelBuffer, x: x, y: row)?.a != PixelBuffers.pixel(in: end.pixelBuffer, x: x, y: row)?.a
        })
    }

    @Test func energyReleaseTimings() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["PHASMA_TEXT_BENCH"] == nil, let path = environment["PHASMA_ENERGY_BENCH"] else { return }
        let services = try EngineServices()
        try await services.compositor.warmUp()
        let device = try RenderDevice.shared()
        var rows: [String] = []
        try await energyRows(in: services, device: device) { row in
            rows.append(row)
            print(row)
            try rows.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

    func energyRows(in services: EngineServices, device: RenderDevice, report: (String) throws -> Void) async throws {
        let descriptor = try #require(EffectCatalog.descriptor(for: effectID))
        try report("Energy: 36 Helvetica Neue Bold glyphs, 300 timed frames after 12 warm frames, no shutter, cached vector source, uncached Energy output.")
        for (size, distorted) in [(PixelSize.hd1080, false), (.uhd4K, false), (.hd1080, true), (.uhd4K, true)] {
            let row = try await measure(size: size, distorted: distorted, descriptor: descriptor, services: services, device: device)
            try report(row)
        }
    }

    private func measure(size: PixelSize, distorted: Bool, descriptor: EffectDescriptor, services: EngineServices,
                         device: RenderDevice) async throws -> String {
        services.compositor.purgeCaches()
        let title = ["ORBITALBEAMS", "CHROMASIGNAL", "PHOTONSTREAK"]
        let fontName = "HelveticaNeue-Bold"
        let fontSize = 140.0 * Double(size.width) / 1920
        var comp = Composition(name: "Energy benchmark", size: size, frameRate: .fps30, duration: MediaTime(seconds: 12))
        let style = TextStyle(fontName: fontName, fontSize: fontSize, fillColor: .white)
        var layer = Layer.text(TextDocument(text: title.joined(separator: "\n"), style: style, justification: .center),
                               position: Vec2(Double(size.width) / 2, Double(size.height) * 0.36), in: comp)
        let multiplier = Double(size.width) / 1920
        var effect = descriptor.makeInstance()
        effect.params["coreSize"] = .number(3 * multiplier)
        effect.params["glowSpread"] = .number(48 * multiplier)
        if distorted {
            effect.params["coreDistortion"] = .number(9)
            effect.params["glowDistortion"] = .number(12)
            effect.params["coreNoiseType"] = AnimatedProperty(.choice(1))
            effect.params["flickerAmount"] = .number(28)
        } else {
            // Seed is unused at the default look. Change it solely to make the output
            // miss the layer cache without disturbing the warmed source or default pixels.
            effect.params["seed"] = AnimatedProperty(.number(1), keyframes: [
                Keyframe(time: .zero, value: .number(1)),
                Keyframe(time: comp.duration, value: .number(65535)),
            ])
        }
        layer.effects = [effect]
        comp.layers = [layer]
        var project = Project()
        project.compositions = [comp]
        let evaluator = services.mediaPlanning(for: project).evaluator(for: project)

        var plans: [Double] = [], encodes: [Double] = [], cpu: [Double] = [], gpu: [Double] = []
        var effects = 0, vectorDraws = 0, textureBaseline = 0, atlasBaseline = 0
        for i in 0..<312 {
            if i == 12 {
                textureBaseline = device.textures.allocations
                atlasBaseline = services.compositor.coverageAtlasPageAllocations
            }
            let request = RenderRequest(time: comp.frameRate.time(ofFrame: i), intent: .final, allowsMotionBlur: false)
            let start = DispatchTime.now().uptimeNanoseconds
            let plan = try #require(evaluator.plan(comp.id, request))
            if i == 0 {
                #expect((plan.layers.first?.centerSample.effects.first?.params["contours"]?.path?.contours.count ?? 0) >= 36)
            }
            let planning = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            let result = try await services.compositor.measuredRender(plan, sources: SourceFrames())
            guard i >= 12 else { continue }
            plans.append(planning)
            encodes.append(result.encodeMilliseconds)
            cpu.append(planning + result.encodeMilliseconds)
            gpu.append(result.gpuMilliseconds)
            effects += result.counts.effects
            vectorDraws += result.counts.vectors
        }
        #expect(effects == 300)
        #expect(vectorDraws == 0)
        let allocations = device.textures.allocations - textureBaseline
        #expect(allocations == 0)
        return "Energy \(size.width)x\(size.height) \(distorted ? "distorted" : "default") | " +
            "plan \(statistics(plans)), encode \(statistics(encodes)), plan + encode \(statistics(cpu)), GPU \(statistics(gpu)) | " +
            "effect passes \(effects), vector redraws \(vectorDraws), transient texture allocations \(allocations), " +
            "atlas pages \(services.compositor.coverageAtlasPageAllocations - atlasBaseline)"
    }

    private func statistics(_ values: [Double]) -> String {
        let sorted = values.sorted()
        return String(format: "median %.2f p95 %.2f ms", sorted[sorted.count / 2],
                      sorted[Int(ceil(0.95 * Double(sorted.count))) - 1])
    }
}
