import Foundation
import PhasmaCore
import PhasmaExpressions
import Testing
@testable import PhasmaEval

@Suite struct ExpressionHostTests {
    @Test func resolvesOutlineNamesStableIDsAliasesIndicesAndLayerKinds() throws {
        let glow = EffectDescriptor(id: "eval.host.glow", name: "Glow", category: "Tests",
                                    parameters: [.number("radius", "Radius", default: 12)])
        EffectCatalog.register([glow])
        var comp = Composition(name: "Main Comp")
        let fill = ShapeItem(type: .fill, name: "Fill 1")
        let group = ShapeItem(type: .group, name: "Rectangle 1", items: [fill])
        var shape = Layer.shape(ShapeLayerData(contents: [group]), name: "Red Shape", in: comp)
        var null = Layer.null(name: "Red Shape", in: comp)
        null.startTime = MediaTime(seconds: 2)
        shape.parentID = null.id
        shape.effects = [glow.makeInstance()]
        shape.masks = [Mask(path: .rectangle(Rect(x: 0, y: 0, width: 10, height: 20)))]
        let text = Layer.text(TextDocument(text: "Text"), in: comp)
        let camera = Layer.camera(in: comp)
        let solid = Layer.solid(color: .white, in: comp)
        let child = Composition(name: "Child")
        var nest = Layer.precomp(child, in: comp)
        nest.isTimeRemapEnabled = true
        let asset = MediaAsset(name: "Movie", url: URL(fileURLWithPath: "/tmp/phasma-eval-expression.mov"),
                               kind: .video, info: MediaInfo(duration: comp.duration))
        let footage = Layer.footage(asset, in: comp)
        comp.layers = [shape, null, text, camera, solid, nest, footage]
        var project = Project()
        project.compositions = [comp, child]
        project.assets = [asset]
        let host = Evaluation(Evaluator(project: project))
        #expect(host.composition(named: "MAINcomp")?.compositionID == comp.id)
        #expect(host.composition(named: "child")?.duration == child.duration.seconds)
        #expect(host.layer(in: comp.id, index: 0) == nil && host.layer(in: comp.id, index: 8) == nil)
        let front = try #require(host.layer(in: comp.id, named: "redshape"))
        #expect(front.index == 1 && front.layerID == shape.id)
        #expect(host.parent(of: front)?.layerID == null.id)
        #expect(host.parent(of: front)?.startTime == 2)
        let cases: [(Int, [String], PropertyPath)] = [
            (1, ["content", "rectangle1", "content", "1", "color"], PropertyPath("contents/\(group.id)/\(fill.id)/color")),
            (1, ["contents", group.id.uuidString.lowercased(), fill.id.uuidString, "Color"], PropertyPath("contents/\(group.id)/\(fill.id)/color")),
            (1, ["effect", "Glow", "Radius"], PropertyPath("effects/\(shape.effects[0].id)/radius")),
            (1, ["Effects", "1", "radius"], PropertyPath("effects/\(shape.effects[0].id)/radius")),
            (1, ["Effects", glow.id, "radius"], PropertyPath("effects/\(shape.effects[0].id)/radius")),
            (1, ["mask", "mask1", "maskPath"], PropertyPath("masks/\(shape.masks[0].id)/path")),
            (2, ["transform", "Anchor Point"], .anchorPoint),
            (3, ["text", "sourceText"], .sourceText),
            (4, ["Camera Options", "Point of Interest"], PropertyPath("camera/pointOfInterest")),
            (5, ["Opacity"], .opacity),
            (6, ["Time Remap"], .timeRemap),
            (7, ["Audio", "Audio Levels"], .audioLevels),
        ]
        for (i, steps, path) in cases {
            let layer = try #require(host.layer(in: comp.id, index: i))
            #expect(host.property(of: layer, steps: steps)?.path == path)
        }
        #expect(host.property(of: front, steps: ["effect", "0", "Radius"]) == nil)
        #expect(host.property(of: front, steps: ["effect", "Glow", "No such parameter"]) == nil)
        #expect(host.property(of: front, steps: ["transform"]) == nil)
    }

    @Test func propertyClocksVelocityKeysMarkersAndGeometry() throws {
        var comp = Composition()
        var layer = Layer.solid(color: .white, size: PixelSize(width: 100, height: 50), in: comp)
        layer.startTime = MediaTime(seconds: 2)
        layer.transform.position = .vec2(60, 30)
        layer.transform.rotation = AnimatedProperty(.number(0), keyframes: [
            Keyframe(time: .zero, value: .number(0)), Keyframe(time: MediaTime(seconds: 2), value: .number(20)),
        ], expression: ExpressionSource("value + time * 3"))
        layer.markers = [Marker(time: MediaTime(seconds: 1), comment: "Layer marker")]
        comp.markers = [Marker(time: .zero, comment: "Composition marker")]
        comp.layers = [layer]
        var project = Project()
        project.compositions = [comp]
        let host = Evaluation(Evaluator(project: project))
        let front = try #require(host.layer(in: comp.id, index: 1))
        let angle = try #require(host.property(of: front, steps: ["transform", "rotation"]))
        #expect(try host.value(of: angle, at: 3, preExpression: true) == .number(10))
        #expect(try host.value(of: angle, at: 3, preExpression: false) == .number(19))
        #expect(try abs(host.velocity(of: angle, at: 3)[0] - 13) < 1e-6)
        #expect(host.keys(of: angle) == [
            ExpressionKey(index: 1, time: 2, value: .number(0)),
            ExpressionKey(index: 2, time: 4, value: .number(20)),
        ])
        #expect(host.markers(of: front, in: comp.id).first?.time == 3)
        #expect(host.markers(of: front, in: comp.id).first?.value.text?.text == "Layer marker")
        #expect(host.markers(of: nil, in: comp.id).first?.value.text?.text == "Composition marker")
        #expect(try host.sourceRect(of: front, at: 3) == Rect(x: 0, y: 0, width: 100, height: 50))
        #expect(try host.layerToComposition(front, at: 3).apply(Vec2(50, 25)) == Vec2(60, 30))
        #expect(throws: ExpressionError.self) { try host.value(of: angle, at: .nan, preExpression: false) }
    }

    @Test func recursivePropertyReadsAreMemoizedByAddressAndTimeAndCyclesFail() throws {
        var comp = Composition()
        var a = Layer.solid(name: "A", color: .white, in: comp)
        var b = Layer.solid(name: "B", color: .white, in: comp)
        a.transform.rotation.expression = ExpressionSource("A")
        b.transform.rotation.expression = ExpressionSource("B")
        comp.layers = [a, b]
        var project = Project()
        project.compositions = [comp]
        let lhs = PropertyAddress(compositionID: comp.id, layerID: a.id, path: .rotation)
        let rhs = PropertyAddress(compositionID: comp.id, layerID: b.id, path: .rotation)
        var visits = [Double]()
        let evaluator = Evaluator(project: project)
        let host = Evaluation(evaluator) { source, context, host throws(ExpressionError) in
            do {
                if source == "B" {
                    visits.append(context.time)
                    if context.time == 3 {
                        guard let value = try host.value(of: lhs, at: 3, preExpression: false) else {
                            throw ExpressionError("The test property is missing.")
                        }
                        return value
                    }
                    return .number(context.time)
                }
                let value = try host.value(of: rhs, at: context.time, preExpression: false)?.number ?? 0
                let repeated = try host.value(of: rhs, at: context.time, preExpression: false)?.number ?? 0
                let shifted = try host.value(of: rhs, at: context.time - 1, preExpression: false)?.number ?? 0
                return .number(value + repeated + shifted)
            } catch let error as ExpressionError {
                throw error
            } catch {
                throw ExpressionError(error.localizedDescription)
            }
        }
        #expect(try host.value(of: lhs, at: 2, preExpression: false) == .number(5))
        #expect(visits == [2, 1])
        #expect(throws: ExpressionError.self) { try host.value(of: lhs, at: 3, preExpression: false) }
        #expect(try host.value(of: lhs, at: 3, preExpression: true) == .number(0))
        let (_, property) = try #require(host.property(lhs))
        #expect(host.sample(property, path: .rotation, layer: a, in: comp.id, at: MediaTime(seconds: 3)) == .number(0))
        #expect(host.diagnostics.contains { $0.message.contains("transform/rotation") && $0.message.contains("already being evaluated") })
    }

    @Test func editorCurvesBoundsHitTestingAndParentedMotionPath() throws {
        var comp = Composition(size: PixelSize(width: 200, height: 150))
        var parent = Layer.null(in: comp)
        parent.transform.position = .vec2(30, 20)
        var solid = Layer.solid(color: .white, size: PixelSize(width: 20, height: 10), in: comp)
        solid.parentID = parent.id
        solid.transform.position = AnimatedProperty(.vec2(.zero), keyframes: [
            Keyframe(time: .zero, value: .vec2(.zero)), Keyframe(time: MediaTime(seconds: 2), value: .vec2(Vec2(20, 10))),
        ])
        solid.transform.opacity = AnimatedProperty(.number(80), expression: ExpressionSource("value - time * 5"))
        let underneath = Layer.solid(color: .black, in: comp)
        comp.layers = [solid, underneath, parent]
        var project = Project()
        project.compositions = [comp]
        let evaluator = Evaluator(project: project)
        let range = TimeRange(start: .zero, duration: MediaTime(seconds: 2))
        let opacity = PropertyAddress(compositionID: comp.id, layerID: solid.id, path: .opacity)
        let position = PropertyAddress(compositionID: comp.id, layerID: solid.id, path: .position)
        let at = MediaTime(seconds: 1)
        #expect(evaluator.valueCurve(of: opacity, over: range, sampleCount: 3).map(\.value) == [.number(80), .number(75), .number(70)])
        #expect(evaluator.speedCurve(of: opacity, over: range, sampleCount: 3).allSatisfy { abs($0.speed - 5) < 1e-6 })
        #expect(evaluator.motionPath(of: position, over: range, sampleCount: 3).map(\.point) == [Vec3(30, 20, 0), Vec3(40, 25, 0), Vec3(50, 30, 0)])
        #expect(evaluator.compositionBounds(of: solid.id, in: comp.id, at: at) == Rect(x: 30, y: 20, width: 20, height: 10))
        #expect(evaluator.hitTest(Vec2(35, 25), in: comp.id, at: at) == solid.id)
        #expect(evaluator.hitTest(Vec2(20, 25), in: comp.id, at: at) == underneath.id)
        #expect(evaluator.hitTest(Vec2(-1, 25), in: comp.id, at: at) == nil)
    }
}
