// OWNER: lead. Checks at the seams between workstreams, added as their branches merge.
import Foundation
import Testing
import PhasmaCore
import PhasmaVector
@testable import PhasmaEval

@Suite struct MergeSeams {
    /// Wiggle Paths changes with time though no property does: the plan's key and the draw list
    /// must follow the layer's clock, and a shape without it must stay one key.
    @Test func wigglePathsFollowTheLayerClock() {
        func plan(wiggle: Bool, at seconds: Double) -> (ContentKey, Rect, BezierPath?) {
            var project = Project()
            var composition = Composition(name: "Main", size: PixelSize(width: 400, height: 400), duration: MediaTime(seconds: 4))
            var ellipse = ShapeItem(type: .ellipse)
            ellipse.properties["size"] = .vec2(200, 200)
            var group = ShapeLayerData.simple(ellipse, fill: .white).contents[0]
            if wiggle {
                var item = ShapeItem(type: .wigglePaths)
                item.properties["size"] = .number(30)
                group.items.insert(item, at: 1) // below the path, above the fill
            }
            composition.layers = [Layer.shape(ShapeLayerData(contents: [group]), in: composition)]
            project.compositions = [composition]
            let plan = Evaluator(project: project).plan(composition.id, RenderRequest(time: MediaTime(seconds: seconds)))!
            guard case .vector(let content) = plan.layers[0].centerSample.content else { return (plan.key, .zero, nil) }
            return (plan.key, content.bounds, content.drawList().flattenedFills.first?.path)
        }
        #expect(plan(wiggle: false, at: 0).0 == plan(wiggle: false, at: 1.5).0)
        let early = plan(wiggle: true, at: 0.2), late = plan(wiggle: true, at: 1.7)
        #expect(early.0 != late.0)
        #expect(early.2 != nil && early.2 != late.2)
        #expect(plan(wiggle: true, at: 0.2).0 == early.0 && plan(wiggle: true, at: 0.2).2 == early.2) // deterministic
    }
}

/// The real interpreter running against the real document host.
@Suite struct ExpressionSeams {
    private func seconds(_ value: Double) -> MediaTime { MediaTime(seconds: value) }

    private struct Rig {
        var project: Project
        var compositionID: UUID
        var follower: UUID
        var leader: UUID
    }

    private func rig(_ configure: (inout Layer, inout Layer) -> Void) -> Rig {
        EffectCatalog.register([EffectDescriptor(id: "test.slider", name: "Slider Control", category: "Expression Controls", parameters: [
            .number("slider", "Slider", default: 0),
        ])])
        var project = Project()
        var composition = Composition(name: "Main", size: PixelSize(width: 800, height: 400), frameRate: .fps30, duration: seconds(10))
        var leader = Layer.null(name: "Leader", in: composition)
        leader.transform.position = AnimatedProperty(.vec2(.zero), keyframes: [
            Keyframe(time: .zero, value: .vec2(Vec2(100, 50))), Keyframe(time: seconds(2), value: .vec2(Vec2(300, 150))),
        ], isSpatial: true)
        var slider = EffectCatalog.descriptor(for: "test.slider")!.makeInstance()
        slider.params["slider"] = .number(25)
        leader.effects = [slider]
        var follower = Layer.solid(name: "Follower", color: .white, size: PixelSize(width: 20, height: 20), in: composition)
        configure(&follower, &leader)
        composition.layers = [follower, leader]
        project.compositions = [composition]
        return Rig(project: project, compositionID: composition.id, follower: follower.id, leader: leader.id)
    }

    private func value(_ rig: Rig, _ path: PropertyPath, at time: Double, layer: UUID? = nil) -> PropertyValue? {
        Evaluator(project: rig.project).value(of: PropertyAddress(compositionID: rig.compositionID, layerID: layer ?? rig.follower, path: path),
                                              at: seconds(time))
    }

    private func error(_ rig: Rig, _ path: PropertyPath, at time: Double) -> String? {
        Evaluator(project: rig.project).expressionError(for: PropertyAddress(compositionID: rig.compositionID, layerID: rig.follower, path: path),
                                                        at: seconds(time))?.message
    }

    /// Motion paths are measured numerically: compare positions to a billionth of a pixel.
    private func near(_ value: PropertyValue?, _ expected: Vec2) -> Bool {
        guard let point = value?.vec2 else { return false }
        return abs(point.x - expected.x) < 1e-9 && abs(point.y - expected.y) < 1e-9
    }

    @Test func aLayerFollowsAnotherByNameAndByIndex() {
        let byName = rig { follower, _ in
            follower.transform.position.expression = ExpressionSource("thisComp.layer(\"Leader\").transform.position + [10, 0]")
        }
        #expect(near(value(byName, .position, at: 1), Vec2(210, 100)))
        #expect(error(byName, .position, at: 1) == nil)
        let byIndex = rig { follower, _ in
            follower.transform.position.expression = ExpressionSource("thisComp.layer(index + 1).position.valueAtTime(time - 1)")
        }
        #expect(near(value(byIndex, .position, at: 2), Vec2(200, 100)))
    }

    @Test func effectControlsTimeAndLoops() {
        let controlled = rig { follower, _ in
            follower.transform.rotation.expression = ExpressionSource("thisComp.layer(\"Leader\").effect(\"Slider Control\")(\"Slider\") * time")
            follower.transform.opacity = AnimatedProperty(.number(0), keyframes: [
                Keyframe(time: .zero, value: .number(0)), Keyframe(time: seconds(1), value: .number(100)),
            ], expression: ExpressionSource("loopOut(\"pingpong\")"))
        }
        #expect(value(controlled, .rotation, at: 2) == .number(50))
        let opacity = value(controlled, .opacity, at: 1.5)?.number ?? -1
        #expect(abs(opacity - 50) < 1e-6)
        #expect(abs((value(controlled, .opacity, at: 2.25)?.number ?? -1) - 25) < 1e-6)
    }

    @Test func wiggleIsDeterministicAndStaysNearItsValue() {
        let wiggling = rig { follower, _ in
            follower.transform.position.expression = ExpressionSource("wiggle(2, 30)")
        }
        let a = value(wiggling, .position, at: 1.3)?.vec2, b = value(wiggling, .position, at: 1.3)?.vec2
        let later = value(wiggling, .position, at: 2.1)?.vec2
        #expect(a != nil && a == b && a != later)
        if let a {
            #expect(abs(a.x - 400) <= 60 && abs(a.y - 200) <= 60 && a != Vec2(400, 200))
        }
        // The same frame gives the same plan key whatever was evaluated before it.
        let evaluator = Evaluator(project: wiggling.project)
        let first = evaluator.plan(wiggling.compositionID, RenderRequest(time: seconds(1)))!.key
        _ = evaluator.plan(wiggling.compositionID, RenderRequest(time: seconds(3)))
        #expect(Evaluator(project: wiggling.project).plan(wiggling.compositionID, RenderRequest(time: seconds(1)))!.key == first)
        #expect(evaluator.plan(wiggling.compositionID, RenderRequest(time: seconds(1.5)))!.key != first)
    }

    private static let bounce = """
        let n = nearestKey(time).index;
        if (key(n).time > time) n--;
        if (n > 0) {
            let t = time - key(n).time;
            let v = velocityAtTime(key(n).time - 0.001);
            value + v * Math.sin(2 * Math.PI * t) * Math.exp(-2*t)
        } else { value }
        """

    private func bouncingRig() -> Rig {
        rig { follower, _ in
            follower.transform.rotation = AnimatedProperty(.number(0), keyframes: [
                Keyframe(time: .zero, value: .number(0)), Keyframe(time: seconds(1), value: .number(100)),
            ], expression: ExpressionSource(Self.bounce))
        }
    }

    @Test func bounceUsesKeyAndVelocityFromTheRealProperty() {
        let rig = bouncingRig()
        let expected = 100 + 100 * exp(-0.5)
        #expect(abs((value(rig, .rotation, at: 1.25)?.number ?? 0) - expected) < 1e-8)
        #expect(error(rig, .rotation, at: 1.25) == nil)
    }

    @Test func releaseExpressionThroughput() throws {
        guard ProcessInfo.processInfo.environment["PHASMA_A3_BENCH"] == "1" else { return }
        let fixture = rig { follower, _ in
            follower.transform.position.expression = ExpressionSource("thisComp.layer(index + 1).position.valueAtTime(time - 1) + wiggle(2, 30) - value")
            follower.transform.rotation.expression = ExpressionSource(#"thisComp.layer("Leader").effect("Slider Control")("Slider") * time"#)
            follower.transform.opacity = AnimatedProperty(.number(0), keyframes: [
                Keyframe(time: .zero, value: .number(0)), Keyframe(time: seconds(1), value: .number(100)),
            ], expression: ExpressionSource(#"loopOut("pingpong")"#))
        }
        let bounce = bouncingRig()
        let cases: [(Rig, PropertyPath)] = [(fixture, .position), (fixture, .rotation), (fixture, .opacity), (bounce, .rotation)]
        let targets = cases.map { rig, path in
            (Evaluator(project: rig.project), PropertyAddress(compositionID: rig.compositionID, layerID: rig.follower, path: path))
        }
        for (evaluator, address) in targets {
            #expect(evaluator.expressionError(for: address, at: seconds(1.25)) == nil)
        }
        let clock = ContinuousClock(), iterations = 5_000
        var checksum = 0.0
        let start = clock.now
        for frame in 0..<iterations {
            let time = FrameRate.fps30.time(ofFrame: frame % 60 + 30)
            for (evaluator, address) in targets {
                guard let value = evaluator.value(of: address, at: time) else {
                    Issue.record("No value from the real expression host."); continue
                }
                checksum += value.number ?? value.vec2?.x ?? .nan
            }
        }
        let duration = start.duration(to: clock.now).components
        let total = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        print("A3 real host mixed suite: \(Int(Double(iterations * targets.count) / total)) evaluations/s (\(iterations * targets.count) calls, checksum \(checksum))")
        #expect(checksum.isFinite && checksum > 0)
    }

    @Test func cyclesAndRunawayLoopsFailOnThePropertyAndFallBack() {
        let cyclic = rig { follower, leader in
            follower.transform.rotation = AnimatedProperty(.number(7), expression: ExpressionSource("thisComp.layer(\"Leader\").rotation + 1"))
            leader.transform.rotation = AnimatedProperty(.number(3), expression: ExpressionSource("thisComp.layer(\"Follower\").rotation + 1"))
        }
        #expect(value(cyclic, .rotation, at: 1) == .number(7))
        #expect(error(cyclic, .rotation, at: 1) != nil)
        let runaway = rig { follower, _ in
            follower.transform.rotation = AnimatedProperty(.number(9), expression: ExpressionSource("var n = 0; while (true) { n += 1 } n"))
        }
        #expect(value(runaway, .rotation, at: 1) == .number(9))
        #expect(error(runaway, .rotation, at: 1) != nil)
        let plan = Evaluator(project: runaway.project).plan(runaway.compositionID, RenderRequest(time: seconds(1)))!
        #expect(plan.diagnostics.contains { $0.kind == .expressionError })
    }
}

/// What the document says reaching the plan through the contracts added when Round 2 merged.
@Suite struct PlanContractSeams {
    private func textOnPath(_ configure: (inout Layer, UUID) -> Void = { _, _ in }) -> (Project, Composition, Layer) {
        var composition = Composition(name: "Main", size: PixelSize(width: 600, height: 600), duration: MediaTime(seconds: 4))
        var layer = Layer.text(TextDocument(text: "DOWN THE LINE", style: TextStyle(fontName: "Helvetica-Bold", fontSize: 40)),
                               position: Vec2(300, 100), in: composition)
        // A straight path running down the layer: text on it is tall, not wide.
        var guide = Mask(path: BezierPath(vertices: [PathVertex(x: 0, y: 0), PathVertex(x: 0, y: 420)], isClosed: false), mode: .none)
        guide.name = "Guide"
        layer.masks = [guide]
        configure(&layer, guide.id)
        composition.layers = [layer]
        var project = Project()
        project.compositions = [composition]
        return (project, composition, layer)
    }

    private func content(_ project: Project, _ composition: Composition, at seconds: Double = 0) throws -> (VectorContent, FramePlan) {
        let plan = try #require(Evaluator(project: project).plan(composition.id, RenderRequest(time: MediaTime(seconds: seconds))))
        guard case .vector(let content) = try #require(plan.layers.first).centerSample.content else {
            throw PhasmaError("The text layer didn't arrive as vector content.")
        }
        return (content, plan)
    }

    @Test func textFollowsAMaskOfItsOwnLayer() throws {
        let (flatProject, flatComposition, _) = textOnPath()
        let flat = try content(flatProject, flatComposition).0
        #expect(flat.bounds.width > 250 && flat.bounds.height < 60)

        let (project, composition, layer) = textOnPath { layer, mask in
            guard case .text(var data) = layer.source else { return }
            data.pathOptions = TextPathOptions(maskID: mask)
            layer.source = .text(data)
        }
        let (onPath, plan) = try content(project, composition)
        #expect(onPath.bounds.height > 250 && onPath.bounds.width < 80)
        #expect(onPath.bounds.minY > -30 && onPath.bounds.maxY < 420)
        #expect(onPath.key != flat.key)
        // A mask used only as a path doesn't clip the layer.
        #expect(plan.layers[0].centerSample.masks.isEmpty && plan.diagnostics.isEmpty)

        // The first margin slides the text along the path; it is an ordinary animatable property.
        var moved = project
        let margin = PropertyPath(["text", "pathOptions", "firstMargin"])
        #expect(layer.property(at: margin)?.base == .number(0))
        let animated = moved.compositions[0].layers[0].setProperty(AnimatedProperty(.number(0), keyframes: [
            Keyframe(time: .zero, value: .number(0)), Keyframe(time: MediaTime(seconds: 2), value: .number(100)),
        ]), at: margin)
        #expect(animated)
        let start = try content(moved, composition, at: 0).0, later = try content(moved, composition, at: 2).0
        #expect(start.key == onPath.key)
        #expect(abs(later.bounds.minY - start.bounds.minY - 100) < 1 && later.key != start.key)

        // The text follows the mask when the mask's path is animated.
        var bent = project
        let path = PropertyPath(["masks"]).appending(layer.masks[0].id).appending("path")
        let bending = bent.compositions[0].layers[0].updateProperty(at: path) { property in
            property.keyframes = [
                Keyframe(time: .zero, value: property.base),
                Keyframe(time: MediaTime(seconds: 2), value: .path(BezierPath(vertices: [PathVertex(x: 0, y: 0), PathVertex(x: 420, y: 0)], isClosed: false))),
            ]
        }
        #expect(bending)
        let across = try content(bent, composition, at: 2).0
        #expect(across.bounds.width > 250 && across.bounds.height < 60)

        // Deleting the mask leaves ordinary text, not an error.
        var orphan = project
        orphan.compositions[0].layers[0].masks = []
        #expect(try content(orphan, composition).0.bounds.width > 250)
    }

    @Test func aThreeDLayerCarriesItsAnchorForDepthSorting() throws {
        func plan(anchor: Vec3, position: Vec3) throws -> FramePlan {
            var composition = Composition(size: PixelSize(width: 400, height: 300))
            var card = Layer.solid(color: .white, size: PixelSize(width: 100, height: 60), in: composition)
            card.switches.is3D = true
            card.transform.anchorPoint = .vec3(anchor.x, anchor.y, anchor.z)
            card.transform.position = .vec3(position.x, position.y, position.z)
            composition.layers = [card]
            var project = Project()
            project.compositions = [composition]
            return try #require(Evaluator(project: project).plan(composition.id, RenderRequest(time: .zero)))
        }
        let front = try plan(anchor: Vec3(50, 30, 0), position: Vec3(200, 150, 0))
        let back = try plan(anchor: Vec3(50, 30, 40), position: Vec3(200, 150, 40))
        #expect(front.layers[0].centerSample.anchor == Vec3(50, 30, 0))
        #expect(back.layers[0].centerSample.anchor == Vec3(50, 30, 40))
        // The picture sits in the same place either way, but the anchor decides the painting order.
        #expect(front.layers[0].centerSample.transform == back.layers[0].centerSample.transform)
        #expect(front.layers[0].centerSample.placedKey == back.layers[0].centerSample.placedKey)
        #expect(front.key != back.key)
    }

    /// The shutter samples motion, not the source's clock or the layer's range.
    @Test func aBlurredVideoShowsOneFrameAndACameraCutNeverSmears() throws {
        let size = PixelSize(width: 320, height: 180)
        let clip = MediaAsset(name: "Clip", url: URL(fileURLWithPath: "/tmp/lead-clip.mov"), kind: .video,
                              info: MediaInfo(duration: MediaTime(seconds: 4), video: VideoStreamInfo(encodedSize: size, displaySize: size, frameRate: .fps30)))
        var composition = Composition(size: size, frameRate: .fps30, duration: MediaTime(seconds: 4))
        var footage = Layer.footage(clip, in: composition)
        footage.switches.hasMotionBlur = true
        footage.transform.position = AnimatedProperty(.vec2(.zero), keyframes: [
            Keyframe(time: .zero, value: .vec2(Vec2(0, 90))), Keyframe(time: MediaTime(seconds: 4), value: .vec2(Vec2(2000, 90))),
        ], isSpatial: true)
        composition.layers = [footage]
        var project = Project()
        project.assets = [clip]
        project.compositions = [composition]
        for frame in [0, 1, 37] {
            let time = FrameRate.fps30.time(ofFrame: frame)
            let plan = try #require(Evaluator(project: project).plan(composition.id, RenderRequest(time: time, intent: .final)))
            #expect(plan.shutter.count > 1 && plan.layers[0].samples.count == plan.shutter.count)
            // One decoded frame — the frame's own — however far the shutter reaches into its neighbours.
            #expect(plan.mediaRequests == [MediaFrameRequest(assetID: clip.id, time: time)])
            #expect(!plan.layers[0].samples.contains { !$0.isActive })
            #expect(Set(plan.layers[0].samples.map(\.contentKey)).count == 1)
            #expect(Set(plan.layers[0].samples.map(\.placedKey)).count > plan.shutter.count / 2) // it still moves
        }

        // Two still cameras with a cut at one second: the frame of the cut is seen through the new
        // camera alone, though its shutter opens while the old one is still active.
        var scene = Composition(size: size, frameRate: .fps30, duration: MediaTime(seconds: 4))
        var incoming = Layer.camera(name: "Incoming", in: scene)
        incoming.inPoint = MediaTime(seconds: 1)
        incoming.transform.position = .vec3(400, 90, -300, spatial: true)
        let outgoing = Layer.camera(name: "Outgoing", in: scene)
        var card = Layer.solid(color: .white, in: scene)
        card.switches.is3D = true
        card.switches.hasMotionBlur = true
        card.transform.rotation = AnimatedProperty(.number(0), keyframes: [
            Keyframe(time: .zero, value: .number(0)), Keyframe(time: MediaTime(seconds: 4), value: .number(720)),
        ])
        scene.layers = [incoming, outgoing, card]
        project.compositions = [scene]
        let evaluator = Evaluator(project: project)
        let cut = try #require(evaluator.plan(scene.id, RenderRequest(time: MediaTime(seconds: 1), intent: .final)))
        #expect(cut.shutter.count > 1 && cut.shutter[0] < MediaTime(seconds: 1))
        #expect(cut.cameraSamples == nil)
        #expect(cut.camera == evaluator.cameraView(for: scene.id, at: MediaTime(seconds: 1.5)))
        let before = try #require(evaluator.plan(scene.id, RenderRequest(time: FrameRate.fps30.time(ofFrame: 29), intent: .final)))
        #expect(before.cameraSamples == nil && before.camera == evaluator.cameraView(for: scene.id, at: .zero))
        #expect(before.camera != cut.camera)
    }
}
