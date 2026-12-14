import Darwin
import Dispatch
import Foundation
import PhasmaCore
@testable import PhasmaEval
import Testing

@Suite struct PlanningBenchmark {
    @Test func roundThreePlansAndProjection() throws {
        guard ProcessInfo.processInfo.environment["PHASMA_B4_BENCH"] == "1" else { return }
        var (project, id) = fixture(expressions: false)
        let time = FrameRate.fps30.frameDuration
        // M1 has one full-frame still slot. Use a 24 fps movie in that slot so
        // the comparison measures planning actual mixed frames at 30 fps.
        project.assets[0].kind = .video
        project.assets[0].info.duration = project.compositions[0].duration
        project.assets[0].info.video?.frameRate = .fps24
        let before = Evaluator(project: project)
        #expect(before.plan(id, RenderRequest(time: time))?.mediaRequests.count == 1)
        try measure(project: project, id: id, label: "B4 M1 movie, blending off")
        for index in project.compositions[0].layers.indices {
            if case .footage = project.compositions[0].layers[index].source {
                project.compositions[0].layers[index].switches.blendsFrames = true
            }
        }
        #expect(Evaluator(project: project).plan(id, RenderRequest(time: time))?.mediaRequests.count == 2)
        try measure(project: project, id: id, label: "B4 M1 movie, blending on")

        ExpressionControls.registerDescriptors()
        var comp = Composition(name: "Controller benchmark")
        var controller = Layer.null(name: "Benchmark Controller", in: comp)
        var slider = ExpressionControls.slider.makeInstance()
        slider.params["slider"] = AnimatedProperty(.number(10), keyframes: [
            Keyframe(time: .zero, value: .number(10)),
            Keyframe(time: comp.duration, value: .number(90))
        ])
        controller.effects = [slider]
        let read = #"thisComp.layer("Benchmark Controller").effect("Slider Control")("Slider")"#
        comp.layers = (0..<200).map { i in
            var layer = Layer.solid(color: .white, size: PixelSize(width: 64, height: 64), in: comp)
            layer.switches.is3D = true
            layer.transform.position = .vec3(40 + Double(i % 20) * 90, 40 + Double(i / 20) * 95, Double(i))
            layer.transform.rotation.expression = ExpressionSource("\(read) + \(i) / 4")
            return layer
        }
        let layers = comp.layers.map(\.id)
        comp.layers.append(controller)
        var rig = Project()
        rig.compositions = [comp]
        func executions(_ rig: Project) throws -> (ContentKey, Int) {
            let evaluation = Evaluation(Evaluator(project: rig))
            let indexed = try #require(evaluation.index.compositions[comp.id])
            return (evaluation.frame(indexed, RenderRequest(time: time)).key, evaluation.interpretedExpressions)
        }
        let initial = try executions(rig)
        #expect(initial.1 == 200)
        rig.compositions[0].layers[200].comment = "Unrelated controller note"
        let after = try executions(rig)
        #expect(after.0 == initial.0 && after.1 == 0)
        print("B4 control expressions interpreted at the same time before / after unrelated edit: \(initial.1) / \(after.1)")
        try measure(project: rig, id: comp.id, label: "B4 200 driven properties")

        let evaluator = Evaluator(project: rig)
        var elapsed: [UInt64] = []
        elapsed.reserveCapacity(300)
        for frame in 0..<300 {
            let time = comp.frameRate.time(ofFrame: frame)
            let start = DispatchTime.now().uptimeNanoseconds
            let projected = evaluator.projections(of: layers, in: comp.id, at: time)
            elapsed.append(DispatchTime.now().uptimeNanoseconds - start)
            try #require(projected.count == 200)
        }
        elapsed.sort()
        print("B4 200 projected layers p50=\(Double(elapsed[149]) / 1e6) ms p95=\(Double(elapsed[284]) / 1e6) ms")
    }

    @Test(arguments: [false, true])
    func motionTypography(expressions: Bool) throws {
        guard ProcessInfo.processInfo.environment["PHASMA_EVAL_BENCH"] == "1" else { return }
        let (project, id) = fixture(expressions: expressions)
        try measure(project: project, id: id, label: "Round 1 M1 expressions=\(expressions)")
    }

    @Test(arguments: [false, true])
    func cameraAndInterpretedFootage(interpretFootage: Bool) throws {
        guard ProcessInfo.processInfo.environment["PHASMA_A3_BENCH"] == "1" else { return }
        var (project, id) = fixture(expressions: false)
        var comp = project.compositions[0]
        for i in 0..<12 {
            comp.layers[i].switches.is3D = true
            let transform = comp.layers[i].transform
            let z = Double(i) * 15
            comp.layers[i].transform.position = AnimatedProperty(.vec3(Vec3(0, 0, z)), keyframes: transform.position.keyframes.map { key in
                var key = key
                let point = key.value.vec2 ?? .zero
                key.value = .vec3(Vec3(point.x, point.y, z))
                return key
            })
        }
        comp.layers.insert(.camera(in: comp), at: 0)
        if interpretFootage {
            // The still slot holds a synthetic 24 fps plate conformed to 30 fps and repeated twice.
            project.assets[0].kind = .video
            project.assets[0].info.duration = comp.duration
            project.assets[0].info.video?.frameRate = .fps24
            project.assets[0].interpretation = MediaInterpretation(alpha: .straight, frameRate: .fps30, loopCount: 2)
        }
        project.compositions[0] = comp
        try measure(project: project, id: id, label: "A3 M1 camera + 12 3D layers interpreted=\(interpretFootage)")
    }

    private func measure(project: Project, id: UUID, label: String) throws {
        try #require(project.validate().isEmpty)
        let evaluator = Evaluator(project: project)
        let requests = (0..<300).map { RenderRequest(time: FrameRate.fps30.time(ofFrame: $0)) }
        for request in requests.prefix(16) { _ = evaluator.plan(id, request) }
        var elapsed: [UInt64] = []
        elapsed.reserveCapacity(requests.count)
        var checksum: UInt64 = 0
        let before = footprint()
        let start = DispatchTime.now().uptimeNanoseconds
        for request in requests {
            let then = DispatchTime.now().uptimeNanoseconds
            let plan = try #require(evaluator.plan(id, request))
            elapsed.append(DispatchTime.now().uptimeNanoseconds - then)
            checksum ^= plan.key.low
        }
        let total = DispatchTime.now().uptimeNanoseconds - start
        elapsed.sort()
        print("\(label) p50=\(Double(elapsed[149]) / 1e6) ms p95=\(Double(elapsed[284]) / 1e6) ms 300=\(Double(total) / 1e6) ms checksum=\(checksum)")
        if let before, let after = footprint() {
            print("\(label) footprint change after 300 plans=\(after - before) bytes")
        }
        #expect(checksum != 0)
    }

    private func fixture(expressions: Bool) -> (Project, UUID) {
        let size = PixelSize(width: 96, height: 72)
        var comp = Composition(name: "M1")
        var nested = Composition(name: "Paths", size: size)
        var path = ShapeItem(type: .ellipse)
        path.properties["size"] = .vec2(32, 24)
        var group = ShapeLayerData.simple(path, fill: .white)
        for _ in 1..<6 {
            var another = path
            another.id = UUID()
            group.contents += ShapeLayerData.simple(another, fill: .white).contents
        }
        nested.layers = [.shape(group, in: nested)]
        func moving(_ layer: Layer, _ index: Int) -> Layer {
            var layer = layer
            let origin = Vec2(Double(index % 8) * 200 + 100, Double(index / 8) * 140 + 80)
            layer.transform.position = AnimatedProperty(.vec2(origin), keyframes: [
                Keyframe(time: .zero, value: .vec2(origin)),
                Keyframe(time: MediaTime(seconds: 10), value: .vec2(origin + Vec2(70, 40))),
            ], isSpatial: true)
            if expressions, index < 20 {
                layer.transform.rotation.expression = ExpressionSource("value + time * 2")
            }
            return layer
        }
        let titles = (0..<12).map { i in
            let title = Layer.text(TextDocument(text: "Motion Typography \(i + 1)"), in: comp)
            return i < 4 ? moving(title, i + 24) : title
        }
        comp.layers = (0..<24).map { i in
            var shape = moving(.shape(.simple(path, fill: .white), in: comp), i)
            if i < 4 { shape.matte = TrackMatte(layerID: titles[0].id) }
            return shape
        }
        comp.layers += titles
        comp.layers += (0..<8).map { moving(.solid(color: .black, size: size, in: comp), $0 + 36) }
        comp.layers += [.precomp(nested, in: comp), .precomp(nested, in: comp)]
        let blur = EffectDescriptor(id: "bench.blur", name: "Blur", category: "Bench",
                                    parameters: [.number("sigma", "Sigma", default: 8, unit: .pixels)])
        EffectCatalog.register([blur])
        var adjustment = Layer.adjustment(in: comp)
        adjustment.effects = [blur.makeInstance()]
        comp.layers.append(adjustment)
        let still = MediaAsset(name: "Still", url: URL(fileURLWithPath: "/tmp/phasma-eval-bench-still.png"),
                               kind: .image, info: MediaInfo(duration: .zero, video: VideoStreamInfo(
                                encodedSize: comp.size, displaySize: comp.size, frameRate: .fps30)))
        comp.layers.append(.footage(still, in: comp))
        let audio = MediaAsset(name: "Guide", url: URL(fileURLWithPath: "/tmp/phasma-eval-bench-guide.wav"),
                               kind: .audio, info: MediaInfo(duration: comp.duration, audio: AudioStreamInfo(sampleRate: 48_000, channelCount: 2, codec: "lpcm")))
        comp.layers.append(.footage(audio, in: comp))
        var project = Project()
        project.assets = [still, audio]
        project.compositions = [comp, nested]
        return (project, comp.id)
    }
}

private func footprint() -> Int64? {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { words in
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), words, &count)
        }
    }
    return result == KERN_SUCCESS ? Int64(info.phys_footprint) : nil
}
