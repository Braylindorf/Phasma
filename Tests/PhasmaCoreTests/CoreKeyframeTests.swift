import Foundation
import Testing
import simd
@testable import PhasmaCore

private func t(_ seconds: Double) -> MediaTime { MediaTime(seconds: seconds) }

struct CoreKeyframeTests {
    @Test func analyticVelocityUsesTheOutgoingSide() {
        let first = Keyframe(time: .zero, value: .number(0))
        let middle = Keyframe(time: t(1), value: .number(20), interpolationOut: .bezier,
                              easeOut: [TemporalEase(influence: 1.0 / 3, speed: 75)])
        let last = Keyframe(time: t(2), value: .number(100), interpolationIn: .bezier, easeIn: [.easy])
        let property = AnimatedProperty(.number(0), keyframes: [first, middle, last])
        #expect(property.velocity(at: .zero) == [20])
        #expect(property.velocity(at: t(0.999)) == [20])
        #expect(property.velocity(at: t(1)) == [75])
        #expect(property.velocity(at: t(2)) == [0])
        #expect(abs(property.speed(at: t(1.5)) - 101.25) < 1e-9)
        #expect(property.valueCurve(in: TimeRange(start: t(1), end: t(2)), samples: 3)[1].value == property.value(at: t(1.5)))
    }

    @Test func unevenFramesAndNearUniformFrameGuessesMatchLinearSegments() throws {
        for timing in [false, true] {
            let keys = (0..<200).map { i in
                let frame = timing ? (i * 10 + i % 4) : (i * i + i)
                return Keyframe(time: FrameRate.fps29_97.time(ofFrame: frame), value: .number(Double(i % 11)))
            }
            let property = AnimatedProperty(.number(-1), keyframes: keys)
            for (left, right) in zip(keys, keys.dropFirst()) {
                let span = right.time.ticks - left.time.ticks
                for offset in [Int64(0), 1, span / 3, span - 1, span] {
                    let time = MediaTime(ticks: left.time.ticks + offset)
                    let start = try #require(left.value.number)
                    let end = try #require(right.value.number)
                    let expected = start + (end - start) * (Double(offset) / Double(span))
                    let actual = try #require(property.value(at: time).number)
                    #expect(abs(actual - expected) < 1e-12)
                }
            }
        }
    }

    @Test func curvedPathsMatchIndependentArcLengthOracle() throws {
        let cases: [[Vec3]] = [
            [Vec3(0, 0, 0), Vec3(80, 1800, 0), Vec3(1960, -480, 0), Vec3(2000, 0, 0)],
            [Vec3(0, 0, 0), Vec3(2000, 0, 0), Vec3(-1900, 0, 0), Vec3(20, 0, 0)],
            [Vec3(0, 0, 0), Vec3(20, 22, 0), Vec3(-120, 140, 1000), Vec3(20, 22, 0)],
            [Vec3(0, 0, 0), .zero, Vec3(0, 2000, 500), Vec3(0, 2000, 500)],
        ]
        for points in cases {
            let a = Keyframe(time: .zero, value: .vec3(points[0]), spatialOut: points[1] - points[0])
            let b = Keyframe(time: t(2), value: .vec3(points[3]), spatialIn: points[2] - points[3])
            let property = AnimatedProperty(a.value, keyframes: [a, b], isSpatial: true)
            func point(_ u: Double) -> Vec3 {
                // Independent de Casteljau evaluation and a dense polyline, using no production table.
                func lerp(_ x: Vec3, _ y: Vec3) -> Vec3 { x + (y - x) * u }
                let a = lerp(points[0], points[1]), b = lerp(points[1], points[2]), c = lerp(points[2], points[3])
                return lerp(lerp(a, b), lerp(b, c))
            }
            let count = 100_000
            var table = [0.0], previous = points[0]
            for i in 1...count {
                let next = point(Double(i) / Double(count))
                table.append(table[i - 1] + simd_length(next - previous))
                previous = next
            }
            let length = table[count]
            for i in 1..<100 {
                let fraction = Double(i) / 100
                let target = length * fraction
                let index = try #require(table.firstIndex { $0 >= target })
                let u = (Double(index - 1) + (target - table[index - 1]) / (table[index] - table[index - 1])) / Double(count)
                let time = t(fraction * 2)
                let actual = try #require(property.value(at: time).vec3)
                #expect(simd_length(actual - point(u)) <= 0.01)
                #expect(abs(property.speed(at: time) - length / 2) <= 0.01)
            }
        }
    }

    @Test func rovingAndContinuousHandles() throws {
        let first = Keyframe(time: .zero, value: .vec2(.zero))
        let middle = Keyframe(time: t(0.5), value: .vec2(Vec2(100, 0)), isRoving: true)
        let last = Keyframe(time: t(4), value: .vec2(Vec2(400, 0)))
        var property = AnimatedProperty(first.value, keyframes: [first, middle, last], isSpatial: true)
        property.resolveRovingKeyframes()
        #expect(property.keyframes[1].time == t(1))
        #expect(property.speed(at: t(0.5)) == 100)
        #expect(property.speed(at: t(2)) == 100)
        property.makeAutoBezier(keys: [middle.id])
        property.makeContinuousBezier(keys: [middle.id])
        let key = try #require(property.keyframe(id: middle.id))
        #expect(key.interpolationIn == .bezier && key.interpolationOut == .bezier)
        #expect(key.easeIn.first?.speed == key.easeOut.first?.speed)
        #expect(key.spatialIn == key.spatialOut.map { -$0 })
    }

    @Test func spatialTablesFollowValueCopiesAndDirectKeyEdits() throws {
        let a = Keyframe(time: .zero, value: .vec2(.zero), spatialOut: Vec3(0, 100, 0))
        let b = Keyframe(time: t(1), value: .vec2(Vec2(100, 0)), spatialIn: Vec3(0, 100, 0))
        let original = AnimatedProperty(a.value, keyframes: [a, b], isSpatial: true)
        var changed = original
        changed.keyframes[0].spatialOut = nil
        changed.keyframes[1].spatialIn = nil
        #expect(original.value(at: t(0.5)).vec2?.y == 75)
        #expect(changed.value(at: t(0.5)).vec2?.y == 0)
        let bytes = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(AnimatedProperty.self, from: bytes)
        #expect(decoded == original)
        #expect(decoded.value(at: t(0.5)) == original.value(at: t(0.5)))
    }
}
