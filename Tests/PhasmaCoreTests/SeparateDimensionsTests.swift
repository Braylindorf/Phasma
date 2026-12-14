import Foundation
import Testing
@testable import PhasmaCore

private func t(_ seconds: Double) -> MediaTime { MediaTime(seconds: seconds) }

/// Dense samples (every 1/240 s, plus key-adjacent ticks) of the composite keyframed position.
private func samples(_ range: ClosedRange<Double>, step: Double = 1.0 / 240) -> [MediaTime] {
    var times: [MediaTime] = []
    var s = range.lowerBound
    while s <= range.upperBound { times.append(t(s)); s += step }
    return times
}

private func distance(_ a: PropertyValue, _ b: PropertyValue) -> Double {
    guard let x = a.components, let y = b.components, x.count == y.count else { return .infinity }
    return zip(x, y).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) }.squareRoot()
}

private func key(_ seconds: Double, _ value: Vec2, out: KeyInterpolation = .bezier, into: KeyInterpolation = .bezier,
                 easeIn: TemporalEase = .easy, easeOut: TemporalEase = .easy, spatialIn: Vec3? = nil, spatialOut: Vec3? = nil) -> Keyframe {
    Keyframe(time: t(seconds), value: .vec2(value), interpolationIn: into, interpolationOut: out,
             easeIn: [easeIn], easeOut: [easeOut], spatialIn: spatialIn, spatialOut: spatialOut)
}

struct SeparateDimensionsTests {
    private func layer(_ position: AnimatedProperty) -> Layer {
        var layer = Layer.null(in: Composition(duration: t(10)))
        layer.transform.position = position
        return layer
    }

    @Test func straightSpatialPathSeparatesExactly() throws {
        // Diagonal, eased, a hold, a stationary segment and a linear side.
        let position = AnimatedProperty(.vec2(Vec2(0, 0)), keyframes: [
            key(0, Vec2(100, 100), easeOut: TemporalEase(influence: 0.6, speed: 40)),
            key(1, Vec2(400, -200), easeIn: TemporalEase(influence: 0.25, speed: 120)),
            key(2, Vec2(400, -200), out: .linear),
            key(3, Vec2(250, 50), out: .hold, into: .linear),
            key(4, Vec2(0, 0)),
        ], isSpatial: true)
        var separated = layer(position)
        try separated.separatePosition()
        #expect(separated.isPositionSeparated)
        #expect(separated.transform.separatedPosition?.x.keyframes.count == 5)
        for time in samples(-0.5...4.5) {
            #expect(distance(separated.transform.positionValue(at: time), position.value(at: time)) < 1e-6, "at \(time.seconds)")
        }
    }

    @Test func curvedPathSeparatesWithinTolerance() throws {
        let position = AnimatedProperty(.vec2(Vec2(0, 0)), keyframes: [
            key(0, Vec2(100, 500), easeOut: TemporalEase(influence: 0.5, speed: 0), spatialOut: Vec3(300, -400, 0)),
            key(2, Vec2(900, 500), out: .linear, into: .linear, easeIn: TemporalEase(influence: 0.5, speed: 0), spatialIn: Vec3(-300, -400, 0)),
            key(3, Vec2(500, 100), spatialIn: Vec3(200, 0, 0)),
        ], isSpatial: true)
        var separated = layer(position)
        try separated.separatePosition()
        var worst = 0.0
        for time in samples(0...3, step: 1.0 / 600) {
            worst = max(worst, distance(separated.transform.positionValue(at: time), position.value(at: time)))
        }
        #expect(worst <= PositionDimensions.tolerance * 1.5, "worst \(worst)")
        // Keys at the original times stay exact, and the fit doesn't explode into hundreds of keys.
        let x = try #require(separated.transform.separatedPosition?.x)
        #expect(x.keyframes.count < 40)
        for original in position.keyframes {
            #expect(distance(separated.transform.positionValue(at: original.time), original.value) < 1e-9)
        }
    }

    @Test func staggeredAxesJoinExactly() throws {
        var layer = layer(.vec2(10, 20, spatial: true))
        try layer.separatePosition()
        layer.transform.separatedPosition?.x = AnimatedProperty(.number(0), keyframes: [
            Keyframe(time: t(0), value: .number(0), interpolationIn: .bezier, interpolationOut: .bezier, easeIn: [.easy], easeOut: [TemporalEase(influence: 0.7, speed: 30)]),
            Keyframe(time: t(1.5), value: .number(600), interpolationIn: .bezier, interpolationOut: .linear, easeIn: [TemporalEase(influence: 0.2, speed: -50)]),
            Keyframe(time: t(3), value: .number(100), interpolationOut: .hold),
        ])
        layer.transform.separatedPosition?.y = AnimatedProperty(.number(0), keyframes: [
            Keyframe(time: t(0.5), value: .number(300)),
            Keyframe(time: t(2.25), value: .number(-80), interpolationIn: .bezier, interpolationOut: .bezier, easeIn: [.easy], easeOut: [.easy]),
            Keyframe(time: t(4), value: .number(40), interpolationIn: .bezier, easeIn: [.easy]),
        ])
        let before = samples(-0.5...4.5).map { layer.transform.positionValue(at: $0) }
        try layer.joinPosition()
        #expect(!layer.isPositionSeparated)
        #expect(layer.property(at: .position) != nil)
        #expect(layer.transform.position.keyframes.map(\.time) == [0, 0.5, 1.5, 2.25, 3, 4].map(t))
        #expect(!layer.transform.position.isSpatial)
        for (time, value) in zip(samples(-0.5...4.5), before) {
            #expect(distance(layer.transform.positionValue(at: time), value) < 1e-6, "at \(time.seconds)")
        }
    }

    @Test func separatingThenJoiningAStraightPathGivesItBack() throws {
        let position = AnimatedProperty(.vec2(Vec2(0, 0)), keyframes: [
            key(0, Vec2(0, 0), easeOut: TemporalEase(influence: 0.4, speed: 0)),
            key(2, Vec2(300, 400), out: .linear, easeIn: TemporalEase(influence: 0.4, speed: 0)),
            key(3, Vec2(300, 0), into: .linear),
        ], isSpatial: true)
        var layer = layer(position)
        try layer.separatePosition()
        try layer.joinPosition()
        #expect(layer.transform.position.isSpatial)
        #expect(layer.transform.position.keyframes.count == 3)
        for time in samples(0...3) {
            #expect(distance(layer.transform.position.value(at: time), position.value(at: time)) < 1e-6)
        }
    }

    @Test func pathsTreeAndWritesFollowTheRepresentation() throws {
        var layer = layer(.vec2(100, 200, spatial: true))
        #expect(layer.property(at: .xPosition) == nil)
        try layer.separatePosition()
        #expect(layer.property(at: .position) == nil)
        #expect(layer.property(at: .xPosition)?.value(at: .zero) == .number(100))
        #expect(layer.property(at: .zPosition) == nil)
        let wrote = layer.setProperty(.vec2(1, 2), at: .position)
        #expect(!wrote)
        let rows = layer.propertyTree().first { $0.name == "Transform" }?.children.map(\.path) ?? []
        #expect(rows.contains(.xPosition) && rows.contains(.yPosition) && !rows.contains(.position) && !rows.contains(.zPosition))
        #expect(layer.spec(at: .yPosition)?.kind == .number)
        #expect(layer.positionPaths == [.xPosition, .yPosition])

        // A move along X adds no key to an animated Y.
        layer.transform.separatedPosition?.y.setAnimated(true, at: .zero)
        layer.transform.separatedPosition?.y.setValue(.number(500), at: t(2))
        layer.transform.setPositionValue(.vec2(Vec2(150, layer.transform.positionValue(at: t(1)).vec3!.y)), at: t(1))
        #expect(layer.transform.separatedPosition?.y.keyframes.count == 2)
        #expect(layer.transform.separatedPosition?.x.value(at: t(1)) == .number(150))

        layer.transform.translatePosition(by: Vec3(10, -10, 0))
        #expect(layer.transform.separatedPosition?.x.value(at: .zero) == .number(160))
        #expect(layer.transform.separatedPosition?.y.keyframes.map { $0.value.number } == [190, 490])

        // 3D gets a Z row; the composite is a vec3.
        layer.setThreeD(true)
        #expect(layer.property(at: .zPosition) != nil)
        #expect(layer.positionPaths == [.xPosition, .yPosition, .zPosition])
        #expect(layer.transform.positionValue(at: .zero).vec3 == Vec3(160, 190, 0))
        #expect(layer.transform.matrix(at: .zero, is3D: true).apply(Vec3.zero) == Vec3(160, 190, 0))
    }

    @Test func expressionsAreRefusedWithAReason() throws {
        var layer = layer(.vec2(1, 2, spatial: true))
        layer.transform.position.expression = ExpressionSource("wiggle(2, 30)")
        #expect(throws: PhasmaError.self) { try layer.separatePosition() }
        #expect(!layer.isPositionSeparated)
        layer.transform.position.expression = nil
        try layer.separatePosition()
        layer.transform.separatedPosition?.y.expression = ExpressionSource("time * 10")
        #expect(throws: PhasmaError.self) { try layer.joinPosition() }
        #expect(layer.isPositionSeparated)

        // All or nothing across layers.
        var comp = Composition(duration: t(10))
        let plain = Layer.null(in: comp)
        comp.layers = [plain, layer]
        #expect(throws: PhasmaError.self) { try comp.setPositionSeparated(false, of: [plain.id, layer.id]) }
        #expect(comp.layer(layer.id)?.isPositionSeparated == true)
    }

    @Test func codingKeepsSeparationAndOldFilesOpenJoined() throws {
        var layer = layer(AnimatedProperty(.vec2(Vec2(0, 0)), keyframes: [key(0, Vec2(0, 0)), key(1, Vec2(50, 80))], isSpatial: true))
        try layer.separatePosition()
        let decoded = try JSONDecoder().decode(Layer.self, from: JSONEncoder().encode(layer))
        #expect(decoded == layer)
        #expect(decoded.isPositionSeparated)

        let joined = self.layer(.vec2(3, 4, spatial: true))
        let data = try JSONEncoder().encode(joined)
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(!text.contains("separatedPosition"))
        #expect(try JSONDecoder().decode(Layer.self, from: data).isPositionSeparated == false)
    }

    @Test func separatedProjectValidatesAndDiffs() throws {
        var project = Project()
        var comp = Composition(duration: t(10))
        var moving = Layer.null(in: comp)
        moving.transform.position = AnimatedProperty(.vec2(Vec2(0, 0)), keyframes: [key(0, Vec2(0, 0)), key(1, Vec2(50, 80))], isSpatial: true)
        comp.layers = [moving]
        try comp.setPositionSeparated(true, of: [moving.id])
        project.compositions = [comp]
        #expect(project.validate().isEmpty)
        var edited = project
        edited.compositions[0].layers[0].transform.separatedPosition?.x.setValue(.number(20), at: t(0.5))
        let changes = ChangeSet(from: project, to: edited)
        #expect(!changes.isEmpty)
        #expect(edited.compositions[0].layers[0].animatedProperties().map(\.path).contains(.xPosition))
    }
}
