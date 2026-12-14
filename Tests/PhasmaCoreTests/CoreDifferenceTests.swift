import Foundation
import Testing
@testable import PhasmaCore

private func t(_ seconds: Double) -> MediaTime { MediaTime(seconds: seconds) }

struct CoreDifferenceTests {
    @Test func localKeyDamageAndNestedStretchAreBounded() throws {
        var project = Project()
        var nested = Composition(duration: t(10))
        var child = Layer.solid(color: .white, in: nested)
        child.transform.opacity = AnimatedProperty(.number(0), keyframes: (1...5).map {
            Keyframe(time: t(Double($0)), value: .number(Double($0)))
        })
        nested.layers = [child]
        var outer = Composition(duration: t(20))
        var instance = Layer.precomp(nested, at: t(2), in: outer)
        instance.stretch = 150
        instance.outPoint = t(17)
        outer.layers = [instance]
        project.compositions = [outer, nested]
        var edited = project
        edited.compositions[1].layers[0].transform.opacity.keyframes[2].value = .number(90)
        let changes = ChangeSet(from: project, to: edited)
        let nestedChange = try #require(changes.compositions[nested.id])
        #expect(nestedChange.layerIDs == [child.id])
        #expect(nestedChange.properties == [.init(compositionID: nested.id, layerID: child.id, path: .opacity)])
        #expect(nestedChange.timeRanges == [TimeRange(start: t(2), end: t(4))])
        #expect(changes.mayAffect(outer.id, at: t(5)))
        #expect(changes.mayAffect(outer.id, at: t(7)))
        #expect(!changes.mayAffect(outer.id, at: t(4.9)))
        #expect(!changes.mayAffect(outer.id, at: t(8.1)))
        #expect(changes.compositions[outer.id]?.layerIDs == [instance.id])

        project.compositions[0].layers[0].isTimeRemapEnabled = true
        edited.compositions[0].layers[0].isTimeRemapEnabled = true
        let remapped = ChangeSet(from: project, to: edited)
        #expect(remapped.compositions[outer.id]?.timeRanges == nil)
        #expect(remapped.mayAffect(outer.id, at: t(15)))
    }

    @Test func arithmeticExpressionsKeepLocalDamage() throws {
        let composition = Composition()
        var layer = Layer.null(in: composition)
        layer.inPoint = t(2)
        layer.outPoint = t(4)
        var before = Project()
        before.compositions = [composition]
        before.compositions[0].layers = [layer]
        var after = before
        after.compositions[0].setExpression(ExpressionSource("value * 0.5 + time"), on: .opacity, layer: layer.id)
        let diff = ChangeSet(from: before, to: after)
        #expect(diff.compositions[composition.id]?.timeRanges == [layer.range])
        after.compositions[0].setExpression(ExpressionSource("valueAtTime(time - 1)"), on: .opacity, layer: layer.id)
        #expect(ChangeSet(from: before, to: after).compositions[composition.id]?.timeRanges == nil)
    }

    @Test func seededEditsCoverAllDifferingFrames() {
        var before = Project()
        var comp = Composition(duration: t(3))
        for i in 0..<4 {
            var layer = Layer.solid(color: .white, in: comp)
            layer.startTime = t(Double(i - 2) / 2)
            layer.transform.opacity = AnimatedProperty(.number(100), keyframes: (0...4).map {
                Keyframe(time: t(Double($0) / 2), value: .number(Double($0 * 10)))
            })
            comp.layers.append(layer)
        }
        before.compositions = [comp]
        var generator = Generator()
        for _ in 0..<100 {
            var after = before
            let index = generator.next(4)
            let layer = after.compositions[0].layers[index]
            let keys = layer.transform.opacity.keyframes
            let time = comp.frameRate.time(ofFrame: generator.next(110) - 10)
            switch generator.next(9) {
            case 0:
                after.compositions[0].setInPoint(time, of: [layer.id], trimming: true)
            case 1:
                after.compositions[0].setOutPoint(time, of: [layer.id], trimming: true)
            case 2:
                after.compositions[0].setValue(.number(Double(generator.next(100))), of: .opacity, layer: layer.id, at: time)
            case 3 where !keys.isEmpty:
                let key = keys[generator.next(keys.count)]
                after.compositions[0].removeKeyframes([.init(layerID: layer.id, path: .opacity, keyframeID: key.id)])
            case 4 where !keys.isEmpty:
                let key = keys[generator.next(keys.count)]
                after.compositions[0].moveKeyframes([.init(layerID: layer.id, path: .opacity, keyframeID: key.id)], by: time)
            case 5 where !keys.isEmpty:
                let key = keys[generator.next(keys.count)]
                after.compositions[0].applyEase(.easyEase, to: [.init(layerID: layer.id, path: .opacity, keyframeID: key.id)])
            case 6:
                after.compositions[0].shiftLayer(layer.id, by: time)
            case 7:
                after.compositions[0].bringToFront([layer.id])
            default:
                after.compositions[0].timeStretch([layer.id], factor: 1.5, holding: .currentTime(time))
            }
            #expect(!after.validate().contains { $0.severity == .error })
            let diff = ChangeSet(from: before, to: after)
            for frame in 0..<comp.frameCount {
                let time = comp.frameRate.time(ofFrame: frame)
                let lhs = activeSamples(before.compositions[0], at: time)
                let rhs = activeSamples(after.compositions[0], at: time)
                if lhs != rhs { #expect(diff.mayAffect(comp.id, at: time), "Frame \(frame)") }
            }
            before = after
        }
    }

    private struct LayerSample: Equatable {
        var id: UUID
        var properties: [PropertyPath: PropertyValue]
    }

    private func activeSamples(_ comp: Composition, at time: MediaTime) -> [LayerSample] {
        comp.layers.filter { $0.isActive(at: time) }.map { layer in
            var values: [PropertyPath: PropertyValue] = [:]
            let local = layer.layerTime(at: time)
            layer.visitStoredProperties { path, property in values[path] = property.value(at: local) }
            return LayerSample(id: layer.id, properties: values)
        }
    }

    private struct Generator {
        var state: UInt64 = 0x8342da33
        mutating func next(_ bound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 32) % UInt64(bound))
        }
    }
}
