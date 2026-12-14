import Foundation
import PhasmaCore
import PhasmaMedia
import simd
import Testing

struct LottieEasingTests {
    @Test func scalarAndPerAxisCurvesMatchLottieAtTwoHundredSamples() throws {
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }
        let json = lottieFixture("""
            {"ty":3,"ind":1,"nm":"Clocked","st":15,"ip":18,"op":110,"sr":1.25,"ks":{
              "r":{"a":1,"k":[{"t":15,"s":[7],"o":{"x":0.23,"y":-0.2},"i":{"x":0.75,"y":1.3}},
                             {"t":45,"s":[-19],"h":1},{"t":75,"s":[3]}]},
              "s":{"a":1,"k":[{"t":15,"s":[30,40],"o":{"x":[0.15,0.4],"y":[0.1,-0.2]},
                               "i":{"x":[0.8,0.55],"y":[0.7,1.2]}},{"t":45,"s":[150,10]}]}}}
            """, rate: "29.97003", start: "10", end: "130")
        let result = try folder.importJSON(json)
        let comp = try #require(result.compositions.first)
        let layer = try #require(comp.layers.first)
        let rate = FrameRate.fps29_97
        #expect(comp.frameRate == rate)
        #expect(comp.duration == rate.time(ofFrame: 120))
        #expect(comp.workArea == TimeRange(start: .zero, duration: comp.duration))
        #expect(layer.startTime == rate.time(ofFrame: 5))
        #expect(layer.inPoint == rate.time(ofFrame: 8))
        #expect(layer.stretch == 125)
        let rotation = layer.transform.rotation
        let scale = layer.transform.scale
        let span = rate.time(ofFrame: 30)
        #expect(rotation.keyframes.map(\.time) == [.zero, span, rate.time(ofFrame: 60)])
        #expect(rotation.keyframes[1].interpolationOut == .hold)
        #expect(rotation.keyframes[1].easeIn[0].influence == 0.25)
        #expect(abs(rotation.keyframes[0].easeOut[0].speed - (-0.2 / 0.23) * (-26 / span.seconds)) < 1e-12)
        for index in 0..<200 {
            let unit = Double(index) / 200
            let time = span.scaled(by: unit)
            let t = time.seconds / span.seconds
            let r = try #require(rotation.value(at: time).number)
            let v = try #require(scale.value(at: time).vec2)
            #expect(abs(r - (7 - 26 * progress(t, x1: 0.23, y1: -0.2, x2: 0.75, y2: 1.3))) < 1e-6)
            #expect(abs(v.x - (30 + 120 * progress(t, x1: 0.15, y1: 0.1, x2: 0.8, y2: 0.7))) < 1e-6)
            #expect(abs(v.y - (40 - 30 * progress(t, x1: 0.4, y1: -0.2, x2: 0.55, y2: 1.2))) < 1e-6)
            #expect(rotation.value(at: span + time).number == -19)
        }
        #expect(rotation.value(at: rate.time(ofFrame: 60)).number == 3)
        _ = try folder.roundTrip(result)
    }

    @Test func spatialCurveMatchesLottieArcLengthAtTwoHundredSamples() throws {
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }
        let fixture = lottieFixture("""
            {"ty":3,"ind":1,"nm":"Motion","ks":{"p":{"a":1,"k":[
              {"t":0,"s":[0,0],"e":[3,0],"to":[1,0.5],"ti":[-1,0.5],
               "o":{"x":0.25,"y":0.05},"i":{"x":0.65,"y":0.9}},{"t":60}]}}}
            """)
        let result = try folder.importJSON(fixture)
        let p = try #require(result.compositions.first?.layers.first?.transform.position)
        #expect(p.isSpatial)
        #expect(p.keyframes[0].spatialOut == Vec3(1, 0.5, 0))
        #expect(p.keyframes[1].spatialIn == Vec3(-1, 0.5, 0))
        // x = 3*s and y = 1.5*s*(1-s). Integrating sqrt(9 + (1.5 - 3*s)^2)
        // analytically supplies an independent arc-length reference for the motion cubic.
        func antiderivative(_ v: Double) -> Double { (v * hypot(3, v) + 9 * asinh(v / 3)) / 6 }
        func arc(_ s: Double) -> Double { antiderivative(1.5) - antiderivative(1.5 - 3 * s) }
        let length = arc(1)
        #expect(abs(p.keyframes[0].easeOut[0].speed - (0.05 / 0.25) * length / 2) < 1e-10)
        for index in 0..<200 {
            let t = Double(index) / 200
            let target = length * progress(t, x1: 0.25, y1: 0.05, x2: 0.65, y2: 0.9)
            let s = invert(target, arc)
            let expected = Vec2(3 * s, 1.5 * s * (1 - s))
            let value = try #require(p.value(at: MediaTime(seconds: t * 2)).vec2)
            #expect(simd_distance(value, expected) < 1e-6)
        }
        _ = try folder.roundTrip(result)
    }

    @Test func splitAxesImportNativelyAsSeparatedPositionAndRoundTrip() throws {
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }
        let result = try folder.importJSON(lottieFixture("""
            {"ty":3,"ind":1,"nm":"Split","ks":{"p":{"s":true,
              "x":{"a":1,"k":[{"t":0,"s":[0],"o":{"x":0.3,"y":0.05},"i":{"x":0.7,"y":0.85}},{"t":30,"s":[90]}]},
              "y":{"a":1,"k":[{"t":0,"s":[0],"h":1},{"t":12,"s":[40]},{"t":24,"s":[60]}]}}}}
            """))
        #expect(result.warnings.isEmpty)
        let layer = try #require(result.compositions.first?.layers.first)
        #expect(layer.isPositionSeparated)
        let separated = try #require(layer.transform.separatedPosition)
        #expect(separated.x.keyframes.count == 2)
        #expect(separated.y.keyframes.count == 3)
        #expect(separated.y.keyframes[0].interpolationOut == .hold)
        for index in 0..<200 {
            let t = Double(index) / 200
            let sample = try #require(layer.transform.positionValue(at: MediaTime(seconds: t)).vec2)
            #expect(abs(sample.x - 90 * progress(t, x1: 0.3, y1: 0.05, x2: 0.7, y2: 0.85)) < 1e-6)
            let expectedY = t < 0.4 ? 0 : min(60, 40 + (t - 0.4) * 50)
            #expect(abs(sample.y - expectedY) < 1e-6)
        }
        let copy = try folder.roundTrip(result)
        let roundTripped = try #require(copy.compositions[0].layers[0].transform.separatedPosition)
        #expect(roundTripped.x.keyframes.count == 2)
        #expect(roundTripped.y.keyframes.count == 3)
    }

    @Test func splitAxisExpressionsAnd3DSeparatedPositionRoundTrip() throws {
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }
        let result = try folder.importJSON(lottieFixture("""
            {"ty":3,"ind":1,"nm":"Split3D","ddd":1,"ks":{"p":{"s":true,
              "x":{"a":1,"k":[{"t":0,"s":[10]},{"t":15,"s":[50]}],"x":"value + 5"},
              "y":{"a":0,"k":20,"x":"time * 10"},
              "z":{"a":1,"k":[{"t":5,"s":[0]},{"t":30,"s":[-100]}]}}}}
            """))
        #expect(result.warnings.isEmpty)
        let layer = try #require(result.compositions.first?.layers.first)
        #expect(layer.isPositionSeparated)
        let separated = try #require(layer.transform.separatedPosition)
        #expect(separated.x.expression == ExpressionSource("value + 5"))
        #expect(separated.y.expression == ExpressionSource("time * 10"))
        #expect(separated.z.keyframes.count == 2)
        let copy = try folder.roundTrip(result, expectedWarnings: true)
        let copySep = try #require(copy.compositions[0].layers[0].transform.separatedPosition)
        #expect(copySep.x.expression == ExpressionSource("value + 5"))
        #expect(copySep.y.expression == ExpressionSource("time * 10"))
        #expect(copySep.z.keyframes.map(\.time) == separated.z.keyframes.map(\.time))
    }

    @Test func phasmaSeparatedLayerExportsAsSplitPositionAndRoundTrips() throws {
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }
        var comp = Composition(name: "SepExport", size: PixelSize(width: 320, height: 180), duration: MediaTime(seconds: 2))
        var layer = Layer.solid(name: "Card", color: .white, size: PixelSize(width: 40, height: 40), in: comp)
        try layer.separatePosition()
        layer.transform.separatedPosition?.x = AnimatedProperty(.number(10), keyframes: [
            Keyframe(time: .zero, value: .number(10), interpolationOut: .bezier, easeOut: [.easy]),
            Keyframe(time: MediaTime(seconds: 1), value: .number(210), interpolationIn: .bezier, easeIn: [.easy]),
        ])
        layer.transform.separatedPosition?.y = AnimatedProperty(.number(30), keyframes: [
            Keyframe(time: MediaTime(seconds: 0.5), value: .number(30), interpolationOut: .hold),
            Keyframe(time: MediaTime(seconds: 1.5), value: .number(140)),
        ])
        comp.layers = [layer]
        var project = Project()
        project.compositions = [comp]

        let url = folder.url.appendingPathComponent("separated.json")
        let warnings = try Lottie.export(compositionID: comp.id, project: project, to: url)
        #expect(warnings.isEmpty)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let layers = try #require(json?["layers"] as? [[String: Any]])
        let p = try #require((layers[0]["ks"] as? [String: Any])?["p"] as? [String: Any])
        #expect((p["s"] as? Bool) == true)
        #expect(p["x"] != nil && p["y"] != nil && p["z"] == nil)

        let imported = try folder.load(url)
        let importedLayer = try #require(imported.compositions.first?.layers.first)
        #expect(importedLayer.isPositionSeparated)
        let importedSep = try #require(importedLayer.transform.separatedPosition)
        #expect(importedSep.x.keyframes.map(\.time) == layer.transform.separatedPosition?.x.keyframes.map(\.time))
        #expect(importedSep.y.keyframes.map(\.time) == layer.transform.separatedPosition?.y.keyframes.map(\.time))
        for step in 0...40 {
            let at = MediaTime(seconds: Double(step) * 0.05)
            let before = try #require(layer.transform.positionValue(at: at).vec2)
            let after = try #require(importedLayer.transform.positionValue(at: at).vec2)
            #expect(simd_distance(before, after) < 1e-6)
        }
    }

    @Test func shapeSplitAxesSubdivideEasingAndPreserveHoldJumps() throws {
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }
        let result = try folder.importJSON(lottieFixture("""
            {"ty":4,"ind":1,"nm":"SplitShape","shapes":[{"ty":"gr","nm":"Group","it":[
              {"ty":"el","s":{"k":[20,20]},"p":{"k":[0,0]}},{"ty":"fl","c":{"k":[1,1,1]},"o":{"k":100}},
              {"ty":"tr","p":{"s":true,
                "x":{"a":1,"k":[{"t":0,"s":[0],"o":{"x":0.3,"y":0.05},"i":{"x":0.7,"y":0.85}},{"t":30,"s":[90]}]},
                "y":{"a":1,"k":[{"t":0,"s":[0],"h":1},{"t":12,"s":[40]},{"t":24,"s":[60]}]}}}]}]}
            """))
        let group = try #require(result.compositions.first?.layers.first?.source.shape?.contents.first)
        let p = try #require(group.property("position"))
        #expect(!p.isSpatial)
        for index in 0..<200 {
            let t = Double(index) / 200
            let sample = try #require(p.value(at: MediaTime(seconds: t)).vec2)
            #expect(abs(sample.x - 90 * progress(t, x1: 0.3, y1: 0.05, x2: 0.7, y2: 0.85)) < 1e-6)
            let expectedY = t < 0.4 ? 0 : min(60, 40 + (t - 0.4) * 50)
            #expect(abs(sample.y - expectedY) < 1e-6)
        }
        let copy = try folder.roundTrip(result)
        let copyP = try #require(copy.compositions[0].layers[0].source.shape?.contents.first?.property("position"))
        #expect(copyP.keyframes.count == p.keyframes.count)
    }

    private func progress(_ t: Double, x1: Double, y1: Double, x2: Double, y2: Double) -> Double {
        func bezier(_ t: Double, _ a: Double, _ b: Double) -> Double {
            let u = 1 - t
            return 3 * u * u * t * a + 3 * u * t * t * b + t * t * t
        }
        return bezier(invert(t) { bezier($0, x1, x2) }, y1, y2)
    }

    private func invert(_ target: Double, _ curve: (Double) -> Double) -> Double {
        var low = 0.0, high = 1.0
        for _ in 0..<55 {
            let middle = (low + high) / 2
            if curve(middle) < target { low = middle }
            else { high = middle }
        }
        return (low + high) / 2
    }
}
