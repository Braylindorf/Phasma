// OWNER: Timeline workstream. The Core operations the timeline adopted until W1's land (Adoption.swift):
// exact results, and the curve-preserving promises (turning a linear side Bézier, scaling keys in time).
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
@Suite struct TimelineAdoptionTests {
    private func composition() -> (Composition, UUID) {
        var c = Composition(duration: MediaTime(seconds: 10))
        var layer = Layer.null(name: "N", in: c)
        layer.startTime = c.frameRate.time(ofFrame: 30)
        layer.transform.rotation = AnimatedProperty(.number(0), keyframes: [
            Keyframe(time: .zero, value: .number(0)), Keyframe(time: c.frameRate.time(ofFrame: 30), value: .number(90)),
            Keyframe(time: c.frameRate.time(ofFrame: 60), value: .number(45)), Keyframe(time: c.frameRate.time(ofFrame: 120), value: .number(360)),
        ])
        c.layers = [layer]
        return (c, layer.id)
    }

    private func locators(_ c: Composition, _ id: UUID, _ indices: [Int]) -> [KeyframeLocator] {
        let keys = c.layer(id)!.transform.rotation.keyframes
        return indices.map { KeyframeLocator(layerID: id, path: .rotation, keyframeID: keys[$0].id) }
    }

    @Test func moveScaleAndReverseKeys() {
        var (c, id) = composition()
        let rate = c.frameRate
        c.moveKeyframes(locators(c, id, [1]), by: rate.time(ofFrame: 30))
        var keys = c.layer(id)!.transform.rotation.keyframes
        // Key 1 landed on key 2's time and replaced it.
        #expect(keys.map(\.value) == [.number(0), .number(90), .number(360)] && keys[1].time == rate.time(ofFrame: 60))

        (c, id) = composition()
        let all = locators(c, id, [0, 1, 2, 3])
        // Pivot at the layer's start (composition time of key 0): times double, speeds halve.
        c.setEase(all, easeIn: [TemporalEase(influence: 0.3, speed: 10)], easeOut: [TemporalEase(influence: 0.3, speed: 10)])
        c.scaleKeyframes(all, about: rate.time(ofFrame: 30), factor: 2)
        keys = c.layer(id)!.transform.rotation.keyframes
        #expect(keys.map(\.time) == [0, 60, 120, 240].map { rate.time(ofFrame: $0) })
        #expect(keys.allSatisfy { $0.easeOut[0].speed == 5 && $0.easeOut[0].influence == 0.3 })

        (c, id) = composition()
        let before = c.layer(id)!.transform.rotation
        c.timeReverseKeyframes(locators(c, id, [0, 1, 2, 3]))
        let after = c.layer(id)!.transform.rotation
        #expect(after.keyframes.map(\.value) == before.keyframes.reversed().map(\.value))
        // A reversed curve is the original read backwards.
        for frame in 0...120 {
            let t = rate.time(ofFrame: frame), mirrored = rate.time(ofFrame: 120 - frame)
            #expect(abs(after.value(at: t).number! - before.value(at: mirrored).number!) < 1e-6)
        }
    }

    @Test func linearToBezierKeepsTheCurve() {
        var (c, id) = composition()
        let before = c.layer(id)!.transform.rotation
        c.setInterpolation(locators(c, id, [1, 2]), in: .bezier, out: .bezier)
        let after = c.layer(id)!.transform.rotation
        #expect(after.keyframes[1].interpolationIn == .bezier && after.keyframes[2].interpolationOut == .bezier)
        for frame in 0...120 {
            let t = c.frameRate.time(ofFrame: frame)
            #expect(abs(after.value(at: t).number! - before.value(at: t).number!) < 1e-6, "frame \(frame)")
        }
    }

    @Test func easesSetWhatAfterEffectsSets() {
        var (c, id) = composition()
        c.applyEase(.easyEase, to: locators(c, id, [1]))
        var key = c.layer(id)!.transform.rotation.keyframes[1]
        #expect(key.interpolationIn == .bezier && key.interpolationOut == .bezier && key.easeIn == [.easy] && key.easeOut == [.easy])
        // The value is momentarily at rest at an Easy Ease key.
        #expect(abs(c.layer(id)!.transform.rotation.velocity(at: key.time)[0]) < 1)
        c.applyEase(.hold, to: locators(c, id, [1]))
        key = c.layer(id)!.transform.rotation.keyframes[1]
        #expect(key.interpolationOut == .hold && key.interpolationIn == .bezier)
        c.applyEase(.autoBezier, to: locators(c, id, [2]))
        key = c.layer(id)!.transform.rotation.keyframes[2]
        // Auto-Bézier (Core's rule): one slope for both sides, and a key that is a peak or a valley
        // comes to rest. Key 2 (45°) is a valley between 90° and 360°. It draws as a circle until an
        // ease is set by hand.
        #expect(key.easeOut[0].speed == 0 && key.easeIn == key.easeOut && key.isAutoBezier && KeyIcon(key).left == .circle)
        c.applyEase(.easyEase, to: locators(c, id, [2]))
        #expect(KeyIcon(c.layer(id)!.transform.rotation.keyframes[2]).left == .hourglass)
    }

    @Test func copyAndPasteKeepRelativeTimes() {
        var (c, id) = composition()
        let clipboard = c.copyKeyframes(locators(c, id, [1, 3]))
        #expect(clipboard.items.count == 2 && clipboard.items.map(\.keyframe.time).sorted() == [.zero, c.frameRate.time(ofFrame: 90)])
        var other = Layer.null(name: "M", in: c)
        other.startTime = .zero
        c.layers.append(other)
        let pasted = c.pasteKeyframes(clipboard, at: c.frameRate.time(ofFrame: 10), onto: [other.id])
        let keys = c.layer(other.id)!.transform.rotation.keyframes
        #expect(pasted.count == 2 && keys.map(\.time) == [10, 100].map { c.frameRate.time(ofFrame: $0) })
        #expect(Set(keys.map(\.id)).isDisjoint(with: c.layer(id)!.transform.rotation.keyframes.map(\.id)))
    }

    @Test func parentingKeepsTheWorldMatrix() {
        var c = Composition(duration: MediaTime(seconds: 10))
        var parent = Layer.null(name: "P", in: c)
        parent.transform.position = .vec2(300, 200, spatial: true)
        parent.transform.rotation = .number(30)
        parent.transform.scale = .vec2(200, 200)
        var child = Layer.solid(color: .white, size: PixelSize(width: 100, height: 50), in: c)
        child.transform.rotation = .number(-10)
        c.layers = [child, parent]
        let time = MediaTime(seconds: 1)
        let before = c.worldMatrix(of: child.id, at: time)
        let parented = c.setParent(parent.id, of: [child.id], at: time)
        #expect(parented)
        let after = c.worldMatrix(of: child.id, at: time)
        for (a, b) in zip([before.columns.0, before.columns.1, before.columns.3], [after.columns.0, after.columns.1, after.columns.3]) {
            for i in 0..<4 { #expect(abs(a[i] - b[i]) < 1e-9) }
        }
        // A loop is refused and changes nothing.
        let snapshot = c
        let looped = c.setParent(child.id, of: [parent.id], at: time)
        #expect(!looped && c == snapshot)
        // Unparenting puts it back in composition space, still in place.
        let unparentedOK = c.setParent(nil, of: [child.id], at: time)
        #expect(unparentedOK)
        let unparented = c.worldMatrix(of: child.id, at: time)
        for i in 0..<4 { #expect(abs(unparented.columns.3[i] - before.columns.3[i]) < 1e-9) }
    }

    @Test func layerEdgesAndSnapTargets() {
        var (c, id) = composition()
        let rate = c.frameRate
        c.updateLayer(id) { $0.inPoint = rate.time(ofFrame: 30); $0.outPoint = rate.time(ofFrame: 90) }
        // Core's out point is the end of the last frame (the panel adds a frame to the playhead).
        c.setOutPoint(rate.time(ofFrame: 51), of: [id], trimming: true)
        #expect(c.layer(id)!.outPoint == rate.time(ofFrame: 51))
        c.setInPoint(rate.time(ofFrame: 51), of: [id], trimming: true)
        // One frame is the least a layer keeps.
        #expect(c.layer(id)!.inPoint == rate.time(ofFrame: 50))
        c.setInPoint(rate.time(ofFrame: 0), of: [id], trimming: false)
        #expect(c.layer(id)!.inPoint == .zero && c.layer(id)!.outPoint == rate.time(ofFrame: 1) && c.layer(id)!.startTime == rate.time(ofFrame: -20))
        let targets = c.snapTargets(excluding: [])
        #expect(targets.contains(rate.time(ofFrame: 1)) && targets == targets.sorted() && Set(targets).count == targets.count)
        #expect(!c.snapTargets(excluding: [id]).contains(rate.time(ofFrame: 1)))
    }

    @Test func valuesFormatAndParseInTheirUnits() {
        let rotation = PropertySpec.number("rotation", "Rotation", default: 0, unit: .degrees)
        #expect(ValueFormat.format(390, spec: rotation, rate: .fps30) == "1x+30.0°")
        #expect(ValueFormat.format(-30, spec: rotation, rate: .fps30) == "0x-30.0°")
        #expect(ValueFormat.parse("1x+30.0°", spec: rotation, rate: .fps30) == 390)
        #expect(ValueFormat.parse("-1x30", spec: rotation, rate: .fps30) == -390)
        let opacity = PropertySpec.number("opacity", "Opacity", default: 100, min: 0, max: 100, unit: .percent)
        #expect(ValueFormat.format(50, spec: opacity, rate: .fps30) == "50.0%" && ValueFormat.parse("50%", spec: opacity, rate: .fps30) == 50)
        #expect(ValueFormat.clamp(150, spec: opacity) == 100 && ValueFormat.parse("abc", spec: opacity, rate: .fps30) == nil)
        #expect(ValueFormat.format(-0.01, spec: .number("x", "X", default: 0, unit: .pixels), rate: .fps30) == "0.0")
        let remap = PropertySpec.number("timeRemap", "Time Remap", default: 0, unit: .seconds)
        #expect(ValueFormat.parse("0:00:01:15", spec: remap, rate: .fps30) == 1.5)
    }
}
