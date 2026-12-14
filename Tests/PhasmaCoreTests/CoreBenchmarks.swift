import Darwin
import Foundation
import Testing
@testable import PhasmaCore

struct CoreBenchmarks {
    @Test func releaseCoreBenchmark() throws {
        guard ProcessInfo.processInfo.environment["PHASMA_W1_BENCH"] == "1" else { return }
        let rate = FrameRate.fps30
        let linear = (0..<200).map { Keyframe(time: rate.time(ofFrame: $0 * 10), value: .number(Double($0 % 7))) }
        let eased = linear.map { old in
            var key = old
            key.interpolationIn = .bezier
            key.interpolationOut = .bezier
            key.easeIn = [TemporalEase(influence: 0.42, speed: 5)]
            key.easeOut = [TemporalEase(influence: 0.21, speed: 9)]
            return key
        }
        let spatial = linear.enumerated().map { i, old in
            Keyframe(time: old.time, value: .vec2(Vec2(Double(i) * 24, Double(i % 3) * 70)),
                     spatialIn: Vec3(-20, 45, 0), spatialOut: Vec3(15, -25, 0))
        }
        let times = (0..<100_000).map { i in
            MediaTime(ticks: 1 + Int64(i * 15937 % 198_999) * (rate.frameDuration.ticks / 100))
        }
        for (name, property) in [
            ("linear", AnimatedProperty(.number(0), keyframes: linear)),
            ("bezier", AnimatedProperty(.number(0), keyframes: eased)),
            ("spatial", AnimatedProperty(.vec2(.zero), keyframes: spatial, isSpatial: true)),
        ] {
            var timings: [Double] = []
            var checksum = 0.0
            for _ in 0..<5 {
                let start = DispatchTime.now().uptimeNanoseconds
                for time in times {
                    let value = property.value(at: time)
                    checksum += value.number ?? value.vec2?.x ?? 0
                }
                timings.append(elapsed(start))
            }
            print("W1 BENCH \(name) 100000 calls median \(median(timings)) ms, checksum \(checksum)")
            #expect(checksum.isFinite && checksum > 0)
        }

        var project = Project()
        var comp = Composition()
        for _ in 0..<1000 {
            var layer = Layer.solid(color: .white, in: comp)
            layer.transform.opacity = AnimatedProperty(.number(100), keyframes: (0..<20).map {
                Keyframe(time: rate.time(ofFrame: $0 * 10), value: .number(Double($0)))
            })
            comp.layers.append(layer)
        }
        project.compositions = [comp]
        let subject = comp.layers[500].id
        var editTimes: [Double] = []
        for _ in 0..<30 {
            var after = project
            let start = DispatchTime.now().uptimeNanoseconds
            let changed = after.compositions[0].setValue(.number(82), of: .opacity, layer: subject, at: rate.time(ofFrame: 100))
            let issues = after.validate()
            let changes = ChangeSet(from: project, to: after)
            editTimes.append(elapsed(start))
            #expect(changed && issues.isEmpty)
            #expect(changes.compositions[comp.id]?.layerIDs == [subject])
        }
        print("W1 BENCH edit+validate+diff median \(median(editTimes)) ms, p95 \(editTimes.sorted()[28]) ms")

        var encodeTimes: [Double] = [], decodeTimes: [Double] = []
        var bytes = 0
        for _ in 0..<3 {
            let encode = DispatchTime.now().uptimeNanoseconds
            let data = try JSONEncoder().encode(project)
            encodeTimes.append(elapsed(encode))
            bytes = data.count
            let decode = DispatchTime.now().uptimeNanoseconds
            let decoded = try JSONDecoder().decode(Project.self, from: data)
            decodeTimes.append(elapsed(decode))
            #expect(decoded == project)
        }
        print("W1 BENCH JSON \(bytes) bytes, encode median \(median(encodeTimes)) ms, decode median \(median(decodeTimes)) ms")

        var history = History(project)
        let before = footprint()
        let start = DispatchTime.now().uptimeNanoseconds
        for i in 0..<205 {
            var edited = history.current
            edited.compositions[0].layers[500].transform.opacity.keyframes[0].value = .number(Double(i + 1))
            history.commit("Opacity", edited)
        }
        let historyTime = elapsed(start)
        let delta = (footprint() - before) / 1_048_576
        print("W1 BENCH history \(history.undoStack.count) of 205 commits, \(historyTime) ms, footprint delta \(delta) MiB")
        #expect(history.undoStack.count == 200)
        for _ in 0..<200 {
            let undone = history.undo()
            #expect(undone)
        }
        let extraUndo = history.undo()
        #expect(!extraUndo)
        #expect(history.current.compositions[0].layers[500].transform.opacity.keyframes[0].value == .number(5))
    }

    private func elapsed(_ start: UInt64) -> Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000 }
    private func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

    private func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) : .nan
    }
}
