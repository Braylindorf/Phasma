import Foundation
import PhasmaCore
import PhasmaExpressions
import Testing
@testable import PhasmaEval

private func t(_ seconds: Double) -> MediaTime { MediaTime(seconds: seconds) }
private func close(_ a: Double, _ b: Double, _ tol: Double = 1e-6) -> Bool { abs(a - b) <= tol }
private func close(_ a: Vec3, _ b: Vec3, _ tol: Double = 1e-6) -> Bool {
    close(a.x, b.x, tol) && close(a.y, b.y, tol) && close(a.z, b.z, tol)
}
private func close(_ a: Matrix4, _ b: Matrix4, _ tol: Double = 1e-6) -> Bool {
    let ac = a.columns, bc = b.columns
    let pairs = [(ac.0, bc.0), (ac.1, bc.1), (ac.2, bc.2), (ac.3, bc.3)]
    return pairs.allSatisfy { u, v in
        close(u.x, v.x, tol) && close(u.y, v.y, tol) && close(u.z, v.z, tol) && close(u.w, v.w, tol)
    }
}

@Suite struct SeparateDimensionsEvalTests {
    @Test func staggeredAxesWorldMatrixAndFramePlanMatchCompositeAtManyTimes() throws {
        var comp = Composition(size: PixelSize(width: 640, height: 360), duration: t(5))
        var layer = Layer.solid(name: "Mover", color: .white, size: PixelSize(width: 40, height: 20), in: comp)
        layer.transform.anchorPoint = .vec2(0, 0, spatial: true)
        layer.transform.rotation = .number(15)
        try layer.separatePosition()
        layer.transform.separatedPosition?.x = AnimatedProperty(.number(0), keyframes: [
            Keyframe(time: t(0), value: .number(10), interpolationOut: .bezier, easeOut: [TemporalEase(influence: 0.6, speed: 30)]),
            Keyframe(time: t(1.5), value: .number(310), interpolationIn: .bezier, interpolationOut: .linear, easeIn: [TemporalEase(influence: 0.25, speed: -20)]),
            Keyframe(time: t(3), value: .number(100)),
        ])
        layer.transform.separatedPosition?.y = AnimatedProperty(.number(0), keyframes: [
            Keyframe(time: t(0.5), value: .number(250)),
            Keyframe(time: t(2.25), value: .number(40), interpolationIn: .bezier, interpolationOut: .hold, easeIn: [.easy]),
            Keyframe(time: t(4), value: .number(180)),
        ])
        comp.layers = [layer]
        var project = Project()
        project.compositions = [comp]
        let evaluator = Evaluator(project: project)

        for step in 0...40 {
            let at = t(Double(step) * 0.1)
            let expected = layer.transform.matrix(at: at, is3D: false)
            let world = evaluator.worldMatrix(of: layer.id, in: comp.id, at: at)
            let plan = try #require(evaluator.plan(comp.id, RenderRequest(time: at)))
            let planned = try #require(plan.layers.first?.centerSample.transform)
            #expect(close(world, expected), "world matrix at \(at.seconds)")
            #expect(close(planned, expected), "planned matrix at \(at.seconds)")
            #expect(close(world.apply(Vec3.zero), layer.transform.positionValue(at: at).vec3 ?? .zero), "origin at \(at.seconds)")
        }
    }

    @Test func dimensionExpressionsApplyAndErrorsFallBack() throws {
        var comp = Composition(size: PixelSize(width: 640, height: 360), duration: t(4))
        var layer = Layer.solid(name: "Expr", color: .white, size: PixelSize(width: 20, height: 20), in: comp)
        layer.transform.anchorPoint = .vec2(0, 0, spatial: true)
        layer.transform.position = .vec2(50, 80, spatial: true)
        try layer.separatePosition()
        layer.transform.separatedPosition?.x.expression = ExpressionSource("value + 10")
        layer.transform.separatedPosition?.y.expression = ExpressionSource("time * 100")
        comp.layers = [layer]
        var project = Project()
        project.compositions = [comp]
        let evaluator = Evaluator(project: project)

        let at = t(1.5)
        #expect(evaluator.value(of: PropertyAddress(compositionID: comp.id, layerID: layer.id, path: .xPosition), at: at) == .number(60))
        #expect(evaluator.value(of: PropertyAddress(compositionID: comp.id, layerID: layer.id, path: .yPosition), at: at) == .number(150))
        #expect(evaluator.value(of: PropertyAddress(compositionID: comp.id, layerID: layer.id, path: .position), at: at) == nil)
        #expect(close(evaluator.worldMatrix(of: layer.id, in: comp.id, at: at).apply(Vec3.zero), Vec3(60, 150, 0)))

        // A broken expression on X falls back to X's keyframed value while Y's expression still applies.
        project.compositions[0].layers[0].transform.separatedPosition?.x.expression = ExpressionSource("1 + (")
        let broken = Evaluator(project: project)
        let xAddr = PropertyAddress(compositionID: comp.id, layerID: layer.id, path: .xPosition)
        #expect(broken.expressionError(for: xAddr, at: at) != nil)
        let plan = try #require(broken.plan(comp.id, RenderRequest(time: at)))
        #expect(plan.diagnostics.contains { $0.kind == .expressionError })
        #expect(close(plan.layers[0].centerSample.transform.apply(Vec3.zero), Vec3(50, 150, 0)))
    }

    @Test func separatedParentDrivesChildAndMotionPath() throws {
        var comp = Composition(size: PixelSize(width: 400, height: 300), duration: t(4))
        var parent = Layer.null(name: "Rig", in: comp)
        parent.transform.anchorPoint = .vec2(0, 0, spatial: true)
        try parent.separatePosition()
        parent.transform.separatedPosition?.x = AnimatedProperty(.number(0), keyframes: [
            Keyframe(time: t(0), value: .number(20)), Keyframe(time: t(2), value: .number(220)),
        ])
        parent.transform.separatedPosition?.y = AnimatedProperty(.number(50), expression: ExpressionSource("value + time * 10"))

        var child = Layer.solid(name: "Child", color: .white, size: PixelSize(width: 20, height: 20), in: comp)
        child.parentID = parent.id
        child.transform.anchorPoint = .vec2(0, 0, spatial: true)
        try child.separatePosition()
        child.transform.separatedPosition?.x = .number(15)
        child.transform.separatedPosition?.y = AnimatedProperty(.number(0), keyframes: [
            Keyframe(time: t(0), value: .number(0)), Keyframe(time: t(2), value: .number(40)),
        ])
        comp.layers = [child, parent]
        var project = Project()
        project.compositions = [comp]
        let evaluator = Evaluator(project: project)

        let at = t(1)
        // Parent at t=1: (120, 60). Child local at t=1: (15, 20). World: (135, 80).
        #expect(close(evaluator.worldMatrix(of: child.id, in: comp.id, at: at).apply(Vec3.zero), Vec3(135, 80, 0)))
        let path = evaluator.motionPath(of: PropertyAddress(compositionID: comp.id, layerID: child.id, path: .position),
                                        over: TimeRange(start: t(0), duration: t(2)), sampleCount: 3)
        #expect(path.count == 3)
        #expect(close(path[0].point, Vec3(35, 50, 0)))
        #expect(close(path[1].point, Vec3(135, 80, 0)))
        #expect(close(path[2].point, Vec3(235, 110, 0)))
    }

    @Test func threeDSeparatedLayerAndCameraWithMotionBlur() throws {
        var comp = Composition(size: PixelSize(width: 360, height: 200), duration: t(3))
        var camera = Layer.camera(name: "Cam", in: comp)
        camera.source = .camera(CameraData(zoom: 500, isTwoNode: false))
        camera.transform.position = .vec3(180, 100, -500, spatial: true)
        try camera.separatePosition()
        camera.transform.separatedPosition?.z = AnimatedProperty(.number(-500), keyframes: [
            Keyframe(time: t(0), value: .number(-500)), Keyframe(time: t(2), value: .number(-250)),
        ])

        var card = Layer.solid(name: "Card", color: .white, size: PixelSize(width: 40, height: 20), in: comp)
        card.setThreeD(true)
        card.switches.hasMotionBlur = true
        card.transform.anchorPoint = .vec3(0, 0, 0, spatial: true)
        card.transform.position = .vec3(180, 100, 0, spatial: true)
        try card.separatePosition()
        card.transform.separatedPosition?.x = AnimatedProperty(.number(180), keyframes: [
            Keyframe(time: t(0), value: .number(100)), Keyframe(time: t(2), value: .number(260)),
        ])
        card.transform.separatedPosition?.z = AnimatedProperty(.number(0), expression: ExpressionSource("time * 50"))

        comp.layers = [camera, card]
        var project = Project()
        project.compositions = [comp]
        let evaluator = Evaluator(project: project)

        let at = t(1)
        #expect(close(evaluator.worldMatrix(of: card.id, in: comp.id, at: at).apply(Vec3.zero), Vec3(180, 100, 50)))
        let plan = try #require(evaluator.plan(comp.id, RenderRequest(time: at, intent: .final)))
        // Both card (separated X/Z) and camera (separated Z) move across the shutter.
        #expect(plan.shutter.count > 1)
        let cameraSamples = try #require(plan.cameraSamples)
        #expect(cameraSamples.count == plan.shutter.count && Set(cameraSamples).count == plan.shutter.count)
        let cardSamples = plan.layers[0].samples
        #expect(cardSamples.count == plan.shutter.count)
        let xs = cardSamples.map { $0.transform.apply(Vec3.zero).x }
        let zs = cardSamples.map { $0.transform.apply(Vec3.zero).z }
        #expect(Set(xs).count == plan.shutter.count)
        #expect(Set(zs).count == plan.shutter.count)
        for (sample, shutterTime) in zip(cardSamples, plan.shutter) {
            #expect(close(sample.transform, evaluator.worldMatrix(of: card.id, in: comp.id, at: shutterTime)))
        }
    }

    @Test func contentKeysAndEquivalenceWithJoinedLayer() throws {
        var comp = Composition(size: PixelSize(width: 400, height: 300), duration: t(4))
        var joined = Layer.solid(name: "Box", color: RGBAColor(red: 0.2, green: 0.6, blue: 0.9), size: PixelSize(width: 60, height: 40), in: comp)
        joined.transform.position = AnimatedProperty(.vec2(.zero), keyframes: [
            Keyframe(time: t(0), value: .vec2(Vec2(40, 60)), interpolationOut: .bezier, easeOut: [.easy]),
            Keyframe(time: t(2), value: .vec2(Vec2(280, 220)), interpolationIn: .bezier, easeIn: [.easy]),
        ], isSpatial: true)
        var separated = joined
        try separated.separatePosition()

        var joinedProject = Project()
        comp.layers = [joined]
        joinedProject.compositions = [comp]

        var separatedProject = Project()
        comp.layers = [separated]
        separatedProject.compositions = [comp]

        let joinedEval = Evaluator(project: joinedProject)
        let separatedEval = Evaluator(project: separatedProject)

        for step in 0...10 {
            let at = t(Double(step) * 0.2)
            let jPlan = try #require(joinedEval.plan(comp.id, RenderRequest(time: at)))
            let sPlan = try #require(separatedEval.plan(comp.id, RenderRequest(time: at)))
            let jSample = jPlan.layers[0].centerSample
            let sSample = sPlan.layers[0].centerSample
            #expect(close(jSample.transform, sSample.transform, 1e-5))
            #expect(jSample.contentKey == sSample.contentKey)
            // At keyframes (and exact linear/eased straight paths) matrices match identically to the bit or within rounding.
            if step == 0 || step == 10 {
                #expect(jSample.transform == sSample.transform)
                #expect(jSample.placedKey == sSample.placedKey)
                #expect(jPlan.key == sPlan.key)
            }
        }

        // Changing only X changes placedKey and plan.key, NOT contentKey.
        let at = t(1)
        let basePlan = try #require(separatedEval.plan(comp.id, RenderRequest(time: at)))
        var movedX = separatedProject
        movedX.compositions[0].layers[0].transform.separatedPosition?.x.keyframes[1].value = .number(350)
        let movedPlan = try #require(Evaluator(project: movedX).plan(comp.id, RenderRequest(time: at)))
        #expect(movedPlan.layers[0].centerSample.contentKey == basePlan.layers[0].centerSample.contentKey)
        #expect(movedPlan.layers[0].centerSample.placedKey != basePlan.layers[0].centerSample.placedKey)
        #expect(movedPlan.key != basePlan.key)
        // Frame at t=0 is untouched by editing the t=2 keyframe on X.
        let atZeroBefore = try #require(separatedEval.plan(comp.id, RenderRequest(time: t(0))))
        let atZeroAfter = try #require(Evaluator(project: movedX).plan(comp.id, RenderRequest(time: t(0))))
        #expect(atZeroAfter.key == atZeroBefore.key)

        // No-op edit (adding a keyframe with the same constant value on a static dimension) keeps every key identical.
        var staticProject = separatedProject
        staticProject.compositions[0].layers[0].transform.separatedPosition?.x = .number(100)
        staticProject.compositions[0].layers[0].transform.separatedPosition?.y = .number(120)
        let beforeNoOp = try #require(Evaluator(project: staticProject).plan(comp.id, RenderRequest(time: at)))
        staticProject.compositions[0].layers[0].transform.separatedPosition?.x = AnimatedProperty(.number(100), keyframes: [
            Keyframe(time: t(0), value: .number(100)), Keyframe(time: t(2), value: .number(100)),
        ])
        let afterNoOp = try #require(Evaluator(project: staticProject).plan(comp.id, RenderRequest(time: at)))
        #expect(afterNoOp.key == beforeNoOp.key)
        #expect(afterNoOp.layers[0].centerSample.placedKey == beforeNoOp.layers[0].centerSample.placedKey)
    }

    @Test func expressionsResolveSeparatedDimensionsAndCompositePosition() throws {
        var comp = Composition(size: PixelSize(width: 500, height: 300), duration: t(5))
        var leader = Layer.solid(name: "Leader", color: .white, in: comp)
        leader.setThreeD(true)
        try leader.separatePosition()
        leader.transform.separatedPosition?.x = AnimatedProperty(.number(0), keyframes: [
            Keyframe(time: t(0), value: .number(10)), Keyframe(time: t(2), value: .number(50)),
        ], expression: ExpressionSource("value + 5"))
        leader.transform.separatedPosition?.y = AnimatedProperty(.number(0), keyframes: [
            Keyframe(time: t(0), value: .number(100)), Keyframe(time: t(1), value: .number(130)), Keyframe(time: t(2), value: .number(200)),
        ])
        leader.transform.separatedPosition?.z = AnimatedProperty(.number(7), expression: ExpressionSource("time * 10"))

        var follower = Layer.solid(name: "Follower", color: .white, in: comp)
        follower.setThreeD(true)
        try follower.separatePosition()
        // Pick-whip style references through thisComp.layer("...") and thisLayer.
        follower.transform.separatedPosition?.x.expression = ExpressionSource(#"thisComp.layer("Leader").transform.xPosition"#)
        follower.transform.separatedPosition?.y.expression = ExpressionSource(#"thisComp.layer("Leader").transform.yPosition.valueAtTime(1) + thisComp.layer("Leader").transform.yPosition.numKeys + thisComp.layer("Leader").transform.yPosition.key(2).value"#)
        follower.transform.separatedPosition?.z.expression = ExpressionSource(#"thisComp.layer("Leader").transform.zPosition + thisComp.layer("Leader").transform.xPosition.velocity + thisComp.layer("Leader").transform.xPosition.speed"#)
        // Composite position read from another layer (with dimension expressions applied).
        follower.transform.rotation.expression = ExpressionSource(#"let p = thisComp.layer("Leader").transform.position; let q = thisComp.layer("Leader").position; p[0] + p[1] + p[2] + q[0]"#)
        // Own-layer shorthand and thisLayer on separated follower.
        follower.transform.opacity.expression = ExpressionSource("thisLayer.transform.xPosition + thisLayer.xPosition - xPosition")

        comp.layers = [follower, leader]
        var project = Project()
        project.compositions = [comp]
        let evaluator = Evaluator(project: project)

        let at = t(1)
        // Leader at t=1: x = 30 + 5 = 35 (velocity 20, speed 20), y = 130 (3 keys, key(2) = 130), z = 10.
        #expect(evaluator.value(of: PropertyAddress(compositionID: comp.id, layerID: follower.id, path: .xPosition), at: at) == .number(35))
        #expect(evaluator.value(of: PropertyAddress(compositionID: comp.id, layerID: follower.id, path: .yPosition), at: at) == .number(130 + 3 + 130))
        let zVal = try #require(evaluator.value(of: PropertyAddress(compositionID: comp.id, layerID: follower.id, path: .zPosition), at: at)?.number)
        #expect(close(zVal, 10 + 20 + 20, 1e-3))
        let rotVal = try #require(evaluator.value(of: PropertyAddress(compositionID: comp.id, layerID: follower.id, path: .rotation), at: at)?.number)
        #expect(close(rotVal, 35 + 130 + 10 + 35))
        // Opacity: 35 + 35 - 35 = 35.
        #expect(evaluator.value(of: PropertyAddress(compositionID: comp.id, layerID: follower.id, path: .opacity), at: at) == .number(35))

        // Bare key/numKeys/velocity/speed/valueAtTime inside an expression on a dimension property itself.
        project.compositions[0].layers[1].transform.separatedPosition?.x.expression =
            ExpressionSource("valueAtTime(2) + numKeys + key(1).value + velocity + speed")
        let bareEval = Evaluator(project: project)
        let bareX = try #require(bareEval.value(of: PropertyAddress(compositionID: comp.id, layerID: leader.id, path: .xPosition), at: at)?.number)
        // keyframed x: 10 at t=0, 50 at t=2 -> valueAtTime(2)=50, numKeys=2, key(1)=10, velocity=20, speed=20.
        #expect(close(bareX, 50 + 2 + 10 + 20 + 20, 1e-3))
        #expect(bareEval.expressionError(for: PropertyAddress(compositionID: comp.id, layerID: leader.id, path: .xPosition), at: at) == nil)
    }

    @Test func dimensionExpressionCanReadOwnCompositePositionAndCyclesFollowRules() throws {
        var comp = Composition(size: PixelSize(width: 400, height: 300), duration: t(4))
        var layer = Layer.solid(name: "SelfRead", color: .white, in: comp)
        try layer.separatePosition()
        layer.transform.separatedPosition?.x = AnimatedProperty(.number(12), expression: ExpressionSource("transform.position[1] + position[0]"))
        layer.transform.separatedPosition?.y = AnimatedProperty(.number(5), expression: ExpressionSource("value + time * 20"))
        comp.layers = [layer]
        var project = Project()
        project.compositions = [comp]
        let evaluator = Evaluator(project: project)

        let at = t(2)
        let xAddr = PropertyAddress(compositionID: comp.id, layerID: layer.id, path: .xPosition)
        let yAddr = PropertyAddress(compositionID: comp.id, layerID: layer.id, path: .yPosition)
        // y evaluates to 5 + 40 = 45; x reads transform.position[1] (45) + position[0] (pre-expression 12) = 57.
        #expect(evaluator.value(of: yAddr, at: at) == .number(45))
        #expect(evaluator.value(of: xAddr, at: at) == .number(57))
        #expect(evaluator.expressionError(for: xAddr, at: at) == nil)

        // Mutual cycle through composite position fails cleanly instead of looping or returning stale data.
        var mutual = project
        mutual.compositions[0].layers[0].transform.separatedPosition?.y.expression = ExpressionSource("transform.position[0] + 1")
        let mutualEval = Evaluator(project: mutual)
        #expect(mutualEval.expressionError(for: xAddr, at: at) != nil)
        #expect(mutualEval.value(of: xAddr, at: at) == .number(12))

        // Direct self-reference via transform.xPosition triggers the existing cycle error.
        var selfCycle = project
        selfCycle.compositions[0].layers[0].transform.separatedPosition?.x.expression = ExpressionSource("transform.xPosition + 1")
        let selfEval = Evaluator(project: selfCycle)
        #expect(selfEval.expressionError(for: xAddr, at: at)?.message.contains("already being evaluated") == true)
        #expect(selfEval.value(of: xAddr, at: at) == .number(12))

        // Recursive valueAtTime on own composite position terminates via budget/depth limit without hanging.
        var recursive = project
        recursive.compositions[0].layers[0].transform.separatedPosition?.x.expression = ExpressionSource("transform.position.valueAtTime(time - 0.1)[0] + 1")
        let recursiveEval = Evaluator(project: recursive)
        #expect(recursiveEval.expressionError(for: xAddr, at: at) != nil)
        #expect(recursiveEval.value(of: xAddr, at: at) == .number(12))

        // 2D separated layer does not expose zPosition and ignores separated.z expression.
        var twoD = project
        twoD.compositions[0].layers[0].transform.separatedPosition?.z.expression = ExpressionSource("this is broken (")
        twoD.compositions[0].layers[0].transform.rotation.expression = ExpressionSource("transform.zPosition")
        let twoDEval = Evaluator(project: twoD)
        let rotAddr = PropertyAddress(compositionID: comp.id, layerID: layer.id, path: .rotation)
        #expect(twoDEval.expressionError(for: rotAddr, at: at) != nil)
        let plan = try #require(twoDEval.plan(comp.id, RenderRequest(time: at)))
        // Only rotation's missing zPosition fails; hidden separated.z's broken expression is never evaluated.
        #expect(plan.diagnostics.count == 1)
    }
}
