import Foundation
import Testing
@testable import PhasmaCore

private func t(_ seconds: Double) -> MediaTime { MediaTime(seconds: seconds) }

struct CoreEditingTests {
    @Test func parentAndRemovePreserveAnimatedWorldMatrices() throws {
        var comp = Composition(duration: t(8))
        var parent = Layer.null(in: comp)
        parent.transform.scale = .vec2(200, 200)
        parent.transform.rotation = .number(40)
        parent.startTime = t(-1)
        parent.transform.position.setAnimated(true, at: t(1))
        parent.transform.position.setValue(.vec2(Vec2(5, 8)), at: t(4))
        var child = Layer.solid(color: .white, in: comp)
        child.transform.rotation = .number(17)
        child.startTime = t(1)
        child.transform.position.setAnimated(true, at: .zero)
        child.transform.position.setValue(.vec2(Vec2(102, 76)), at: t(4))
        comp.layers = [child, parent]
        let time = t(3)
        let before = comp.worldMatrix(of: child.id, at: time)
        let editResult1 = comp.setParent(parent.id, of: [child.id], at: time)
        #expect(editResult1)
        expectMatrix(comp.worldMatrix(of: child.id, at: time), equals: before)
        let editResult2 = comp.setParent(child.id, of: [parent.id], at: time)
        #expect(!editResult2)
        comp.removeLayers([parent.id], at: time)
        expectMatrix(comp.worldMatrix(of: child.id, at: time), equals: before)
        #expect(comp.layer(child.id)?.parentID == nil)
    }

    @Test func parentingThreeDimensionsAndSingularParent() {
        var comp = Composition()
        var parent = Layer.null(in: comp), child = Layer.null(in: comp)
        parent.setThreeD(true)
        child.setThreeD(true)
        parent.transform.orientation = .vec3(-45, 23, 8)
        parent.transform.scale = .vec3(20, 20, 20)
        child.transform.orientation = .vec3(30, 90, 15)
        child.transform.scale = .vec3(-10, 120, 100)
        comp.layers = [child, parent]
        let before = comp.worldMatrix(of: child.id, at: .zero)
        let editResult3 = comp.setParent(parent.id, of: [child.id], at: .zero)
        #expect(editResult3)
        expectMatrix(comp.worldMatrix(of: child.id, at: .zero), equals: before)
        let editResult4 = comp.setParent(nil, of: [child.id], at: .zero)
        #expect(editResult4)
        expectMatrix(comp.worldMatrix(of: child.id, at: .zero), equals: before)
        comp.layers[1].transform.scale = .vec3(100, 0, 100)
        let unchanged = comp
        let editResult5 = comp.setParent(parent.id, of: [child.id], at: .zero)
        #expect(!editResult5)
        #expect(comp == unchanged)
    }

    @Test func splitShiftTrimStretchSequenceAndFreeze() throws {
        var comp = Composition(duration: t(8))
        var layer = Layer.solid(color: .white, in: comp)
        let first = Keyframe(time: t(1), value: .number(25), interpolationOut: .bezier, easeOut: [TemporalEase(speed: 12)])
        let last = Keyframe(time: t(2), value: .number(50))
        layer.transform.opacity = AnimatedProperty(.number(25), keyframes: [first, last])
        comp.layers = [layer]
        let split = comp.splitLayers([layer.id], at: t(3.01))
        let upper = try #require(split.first)
        #expect(comp.layers.map(\.range) == [TimeRange(start: t(3), end: t(8)), TimeRange(start: .zero, end: t(3))])
        #expect(comp.layers[0].transform.opacity.keyframes.map(\.value) == [first.value, last.value])
        #expect(comp.layers[0].transform.opacity.keyframes[0].id != first.id)
        comp.setInPoint(t(4), of: [upper], trimming: false)
        #expect(comp.layer(upper)?.startTime == t(1))
        comp.setOutPoint(t(6), of: [upper], trimming: true)
        #expect(comp.layer(upper)?.startTime == t(1))
        comp.timeStretch([upper], factor: 2, holding: .inPoint)
        let stretched = try #require(comp.layer(upper))
        #expect(stretched.range == TimeRange(start: t(4), end: t(8)))
        #expect(stretched.startTime == t(-2))
        #expect(stretched.transform.opacity.keyframes.map(\.time) == [t(2), t(4)])
        #expect(stretched.transform.opacity.keyframes[0].easeOut.first?.speed == 6)
        #expect(stretched.sourceTime(at: t(6)) == t(4))
        comp.sequenceLayers([layer.id, upper, layer.id], overlap: t(1))
        #expect(comp.layer(upper)?.inPoint == t(2))
        let before = try #require(comp.layer(upper))
        comp.enableTimeRemap(true, of: upper)
        let enabled = try #require(comp.layer(upper))
        #expect(enabled.timeRemap.value(at: enabled.layerTime(at: t(3))).number == before.sourceTime(at: t(3)).seconds)
        comp.freezeFrame(upper, at: t(3))
        #expect(comp.layer(upper)?.timeRemap.value(at: t(8)).number == before.sourceTime(at: t(3)).seconds)
        comp.enableTimeRemap(false, of: upper)
        #expect(comp.layer(upper)?.isTimeRemapEnabled == false)
        comp.reverseLayers([upper])
        let reversed = try #require(comp.layer(upper))
        let final = t(6) - comp.frameRate.frameDuration
        let reversedValue = reversed.timeRemap.value(at: reversed.layerTime(at: reversed.inPoint)).number
        #expect(abs((reversedValue ?? .infinity) - before.sourceTime(at: final).seconds) < 1e-10)
    }

    @Test func selectedKeysKeepIdentityUntilCopyOrPaste() throws {
        var comp = Composition()
        var layer = Layer.null(in: comp)
        layer.startTime = t(2)
        comp.layers = [layer]
        let oneResult = comp.addKeyframe(at: t(3), to: .opacity, layer: layer.id)
        let one = try #require(oneResult)
        let twoResult = comp.addKeyframe(at: t(4), to: .opacity, layer: layer.id)
        let two = try #require(twoResult)
        let a = KeyframeLocator(layerID: layer.id, path: .opacity, keyframeID: one)
        let b = KeyframeLocator(layerID: layer.id, path: .opacity, keyframeID: two)
        comp.setValue(.number(20), of: .opacity, layer: layer.id, at: t(3))
        comp.setValue(.number(60), of: .opacity, layer: layer.id, at: t(4))
        comp.applyEase(.easyEaseOut, to: [a])
        comp.setEase([b], easeIn: [.easy], easeOut: nil)
        #expect(comp.property(.opacity, of: layer.id)?.keyframe(id: one)?.easeOut == [.easy])
        comp.timeReverseKeyframes([a, b])
        #expect(comp.property(.opacity, of: layer.id)?.keyframe(id: one)?.time == t(2))
        #expect(comp.property(.opacity, of: layer.id)?.keyframe(id: one)?.interpolationIn == .bezier)
        comp.scaleKeyframes([a, b], about: t(3), factor: 2)
        #expect(comp.keyframeTimes(of: layer.id, visibleOnly: [.opacity]) == [t(3), t(5)])
        let copied = comp.copyKeyframes([a, b])
        let pasted = comp.pasteKeyframes(copied, at: t(6), onto: [layer.id])
        #expect(pasted.count == 2 && pasted.allSatisfy { $0.keyframeID != one && $0.keyframeID != two })
        let editResult6 = comp.moveKeyframes([a], by: t(-2))
        #expect(editResult6 == [a])
        #expect(comp.property(.opacity, of: layer.id)?.keyframe(id: two) == nil)
        comp.setInterpolation([a], in: .linear, out: .hold)
        #expect(comp.property(.opacity, of: layer.id)?.keyframe(id: one)?.interpolationOut == .hold)
        comp.setExpression(ExpressionSource("value / 2"), on: .opacity, layer: layer.id)
        #expect(comp.property(.opacity, of: layer.id)?.hasExpression == true)
        comp.removeKeyframes([a] + pasted)
        #expect(comp.property(.opacity, of: layer.id)?.base == .number(20))
        #expect(comp.property(.opacity, of: layer.id)?.keyframes.isEmpty == true)
    }

    @Test func compositionSettingsMarkersAndLayout() throws {
        var comp = Composition(size: PixelSize(width: 200, height: 100))
        let a = Layer.solid(color: .white, size: PixelSize(width: 20, height: 10), in: comp)
        let b = Layer.solid(color: .white, in: comp)
        let c = Layer.solid(color: .white, in: comp)
        comp.layers = [a, b, c]
        comp.resize(to: PixelSize(width: 300, height: 200), anchor: .center)
        #expect(comp.layer(a.id)?.transform.position.base == .vec2(Vec2(150, 100)))
        comp.setFrameRate(.fps23_976)
        #expect(comp.layers.allSatisfy { comp.frameRate.round($0.outPoint) == $0.outPoint })
        let frame = comp.frameRate.frameDuration
        comp.setWorkArea(inPoint: frame, outPoint: t(5))
        let marker = Marker(time: frame + frame, comment: "Cue")
        comp.setMarker(marker, on: a.id)
        #expect(comp.snapTargets(excluding: []).contains(marker.time))
        comp.removeMarkers([marker.id], from: a.id)
        #expect(comp.layer(a.id)?.markers.isEmpty == true)
        comp.sendToBack([a.id])
        comp.bringForward([a.id])
        #expect(comp.layers.map(\.id) == [b.id, a.id, c.id])
        comp.sendBackward([a.id])
        comp.bringToFront([a.id])
        #expect(comp.layers.map(\.id) == [a.id, b.id, c.id])
        comp.fit(layer: a.id, to: comp.size)
        #expect(comp.layer(a.id)?.transform.scale.base == .vec2(Vec2(1500, 1500)))
        let x = Rect(x: 0, y: 0, width: 10, height: 10)
        let y = Rect(x: 20, y: 0, width: 10, height: 10)
        let z = Rect(x: 100, y: 5, width: 10, height: 10)
        comp.distributeLayers(.left, bounds: [a.id: x, b.id: y, c.id: z])
        #expect(comp.layer(b.id)?.transform.position.base == .vec2(Vec2(180, 100)))
        comp.alignLayers(.top, bounds: [a.id: x, c.id: z], to: x)
        #expect(comp.layer(c.id)?.transform.position.base == .vec2(Vec2(150, 95)))
        comp.trimToWorkArea()
        #expect(comp.workArea.start == .zero && comp.layer(a.id)?.startTime == -frame)
        comp.setDuration(t(2))
        #expect(comp.duration == comp.frameRate.round(t(2)))
    }

    @Test func reversingHoldSegmentsPreservesEachFrameInReverse() throws {
        var comp = Composition(duration: t(2))
        var layer = Layer.null(in: comp)
        let first = Keyframe(time: .zero, value: .number(2), interpolationOut: .hold)
        let last = Keyframe(time: t(1), value: .number(5))
        layer.transform.opacity = AnimatedProperty(first.value, keyframes: [first, last])
        comp.layers = [layer]
        let keys = [first, last].map { KeyframeLocator(layerID: layer.id, path: .opacity, keyframeID: $0.id) }
        comp.timeReverseKeyframes(keys)
        let property = try #require(comp.property(.opacity, of: layer.id))
        for frame in 0...30 {
            let forward = layer.transform.opacity.value(at: comp.frameRate.time(ofFrame: 30 - frame))
            #expect(property.value(at: comp.frameRate.time(ofFrame: frame)) == forward)
        }
    }

    @Test func clipboardTargetsMatchingEffectsAndPreservesLayerCopies() throws {
        var comp = Composition()
        var original = Layer.null(in: comp), destination = Layer.null(in: comp)
        let key = Keyframe(time: .zero, value: .number(25))
        let source = EffectInstance(typeID: "test.copyRadius", params: [
            "radius": AnimatedProperty(.number(0), keyframes: [key])
        ])
        let target = EffectInstance(typeID: source.typeID, params: ["radius": .number(0)])
        original.effects = [source]
        destination.effects = [target]
        comp.layers = [original, destination]
        let path = PropertyPath(["effects"]).appending(source.id).appending("radius")
        let targetPath = PropertyPath(["effects"]).appending(target.id).appending("radius")
        let clipboard = comp.copyKeyframes([.init(layerID: original.id, path: path, keyframeID: key.id)])
        let encoded = try JSONEncoder().encode(clipboard)
        let decoded = try JSONDecoder().decode(KeyframeClipboard.self, from: encoded)
        let before = comp
        let pasted = comp.pasteKeyframes(decoded, at: t(2), onto: [destination.id])
        #expect(pasted.map(\.path) == [targetPath])
        #expect(comp.property(targetPath, of: destination.id)?.value(at: t(2)) == .number(25))
        #expect(before.property(targetPath, of: destination.id)?.value(at: t(2)) == .number(0))
        #expect(before.layers[0] == comp.layers[0])
    }

    private func expectMatrix(_ actual: Matrix4, equals expected: Matrix4) {
        for col in 0..<4 {
            for row in 0..<4 { #expect(abs(actual.simd[col][row] - expected.simd[col][row]) <= 1e-9) }
        }
    }
}
