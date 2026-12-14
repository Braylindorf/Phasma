// OWNER: lead (contract). These pin what the Core contracts mean. Don't edit; if one is wrong, say so in
// your report.
import Foundation
import Testing
@testable import PhasmaCore

private func close(_ a: Double, _ b: Double, _ tolerance: Double = 1e-6) -> Bool { abs(a - b) <= tolerance }
private func seconds(_ value: Double) -> MediaTime { MediaTime(seconds: value) }

@Suite struct TimeContract {
    @Test func frameBoundariesAreExactTicks() {
        for rate in FrameRate.common {
            for frame in [0, 1, 2, 29, 30, 1001, 86_400] {
                #expect(rate.frameIndex(at: rate.time(ofFrame: frame)) == frame)
            }
        }
        #expect(FrameRate.fps30.time(ofFrame: 30) == seconds(1))
        #expect(FrameRate.fps23_976.time(ofFrame: 24000).ticks == 1001 * MediaTime.ticksPerSecond)
    }

    @Test func rangesAreHalfOpen() {
        let range = TimeRange(start: seconds(1), duration: seconds(2))
        #expect(range.contains(seconds(1)))
        #expect(!range.contains(seconds(3)))
    }
}

@Suite struct KeyframeContract {
    private func keys(_ a: Keyframe, _ b: Keyframe, spatial: Bool = false) -> AnimatedProperty {
        AnimatedProperty(a.value, keyframes: [a, b], isSpatial: spatial)
    }

    @Test func constantAndOutsideTheKeys() {
        #expect(AnimatedProperty.number(7).value(at: seconds(3)) == .number(7))
        let property = keys(Keyframe(time: seconds(1), value: .number(10)), Keyframe(time: seconds(3), value: .number(30)))
        #expect(property.value(at: .zero) == .number(10))
        #expect(property.value(at: seconds(1)) == .number(10))
        #expect(property.value(at: seconds(3)) == .number(30))
        #expect(property.value(at: seconds(9)) == .number(30))
    }

    @Test func linearIsAStraightLine() {
        let property = keys(Keyframe(time: seconds(1), value: .number(10)), Keyframe(time: seconds(3), value: .number(30)))
        #expect(close(property.value(at: seconds(1.5)).number!, 15))
        #expect(close(property.value(at: seconds(2)).number!, 20))
        #expect(close(property.velocity(at: seconds(2))[0], 10, 1e-3))
    }

    @Test func holdKeepsTheEarlierValueUntilTheNextKey() {
        let property = keys(Keyframe(time: seconds(1), value: .number(10), interpolationOut: .hold), Keyframe(time: seconds(3), value: .number(30)))
        #expect(property.value(at: seconds(2.999)) == .number(10))
        #expect(property.value(at: seconds(3)) == .number(30))
    }

    @Test func easyEaseIsSymmetricAndAtRestAtTheKeys() {
        let a = Keyframe(time: .zero, value: .number(0), interpolationOut: .bezier, easeOut: [.easy])
        let b = Keyframe(time: seconds(2), value: .number(100), interpolationIn: .bezier, easeIn: [.easy])
        let property = keys(a, b)
        #expect(close(property.value(at: seconds(1)).number!, 50, 1e-6))
        let early = property.value(at: seconds(0.5)).number!, late = property.value(at: seconds(1.5)).number!
        #expect(close(early + late, 100, 1e-6))
        #expect(early < 25) // slower than linear near the start
        #expect(abs(property.velocity(at: seconds(0.001))[0]) < 2)
    }

    /// The documented cubic: control points (t0, v0), (t0 + oi·Δt, v0 + os·oi·Δt), (t1 − ii·Δt, v1 − is·ii·Δt), (t1, v1).
    @Test func bezierFollowsTheDocumentedControlPoints() {
        let out = TemporalEase(influence: 0.5, speed: 40), into = TemporalEase(influence: 0.25, speed: 0)
        let a = Keyframe(time: .zero, value: .number(0), interpolationOut: .bezier, easeOut: [out])
        let b = Keyframe(time: seconds(2), value: .number(60), interpolationIn: .bezier, easeIn: [into])
        let property = keys(a, b)
        // Time control points 0, 1, 1.5, 2 and value control points 0, 40, 60, 60. At s = 0.5:
        // t = 0.375·1 + 0.375·1.5 + 0.125·2 = 1.1875, v = 0.375·40 + 0.375·60 + 0.125·60 = 45.
        #expect(close(property.value(at: seconds(1.1875)).number!, 45, 1e-6))
    }

    @Test func eachDimensionEasesOnItsOwn() {
        let a = Keyframe(time: .zero, value: .vec2(Vec2(0, 0)), interpolationOut: .bezier, easeOut: [TemporalEase(influence: 1.0 / 3, speed: 0), TemporalEase(influence: 1.0 / 6, speed: 50)])
        let b = Keyframe(time: seconds(2), value: .vec2(Vec2(100, 100)), interpolationIn: .bezier, easeIn: [TemporalEase(influence: 1.0 / 3, speed: 0), TemporalEase(influence: 1.0 / 6, speed: 50)])
        let value = keys(a, b).value(at: seconds(0.5)).vec2!
        #expect(value.x < 20)                 // eased
        #expect(close(value.y, 25, 1e-6))     // speed 50/s on both sides is the straight line
    }

    @Test func spatialPropertiesTravelTheirPathByDistance() {
        // A straight path: the half-way time is the half-way point.
        let straight = keys(Keyframe(time: .zero, value: .vec2(Vec2(0, 0))), Keyframe(time: seconds(2), value: .vec2(Vec2(100, 0))), spatial: true)
        #expect(close(straight.value(at: seconds(1)).vec2!.x, 50, 1e-3))
        // A curved path bulging upward: at the middle of the time the point is half way along the
        // curve's length, which by symmetry is above the middle of the chord.
        let a = Keyframe(time: .zero, value: .vec2(Vec2(0, 0)), spatialOut: Vec3(0, -100, 0))
        let b = Keyframe(time: seconds(2), value: .vec2(Vec2(100, 0)), spatialIn: Vec3(0, -100, 0))
        let middle = keys(a, b, spatial: true).value(at: seconds(1)).vec2!
        #expect(close(middle.x, 50, 1e-2))
        #expect(close(middle.y, -75, 1e-2))
    }

    @Test func kindsThatCannotBlendHold() {
        let property = keys(Keyframe(time: .zero, value: .string("a")), Keyframe(time: seconds(1), value: .string("b")))
        #expect(property.value(at: seconds(0.9)) == .string("a"))
        #expect(property.value(at: seconds(1)) == .string("b"))
    }

    @Test func pathsBlendVertexByVertex() {
        let from = BezierPath.rectangle(Rect(x: 0, y: 0, width: 10, height: 10))
        let to = BezierPath.rectangle(Rect(x: 10, y: 0, width: 30, height: 10))
        let half = keys(Keyframe(time: .zero, value: .path(from)), Keyframe(time: seconds(1), value: .path(to))).value(at: seconds(0.5)).path!
        #expect(half.contours[0].vertices[0].point == Vec2(5, 0))
        #expect(half.contours[0].vertices[1].point == Vec2(25, 0))
    }

    @Test func editingKeepsKeysSortedAndUnique() {
        var property = AnimatedProperty.number(1)
        property.setValue(.number(2), at: seconds(5))
        #expect(property.base == .number(2) && !property.isAnimated)
        property.setAnimated(true, at: seconds(1))
        property.setValue(.number(9), at: seconds(3))
        property.setValue(.number(4), at: seconds(2))
        property.setValue(.number(5), at: seconds(2))
        #expect(property.keyframes.map(\.time) == [seconds(1), seconds(2), seconds(3)])
        #expect(property.keyframes[1].value == .number(5))
        property.setAnimated(false, at: seconds(3))
        #expect(property.base == .number(9) && property.keyframes.isEmpty)
    }
}

@Suite struct LayerContract {
    private var composition: Composition { Composition(name: "Test", size: PixelSize(width: 400, height: 200), duration: seconds(4)) }

    @Test func theThreeClocks() {
        var layer = Layer.solid(color: .white, in: composition)
        layer.startTime = seconds(1)
        layer.inPoint = seconds(1.5)
        layer.outPoint = seconds(3)
        #expect(!layer.isActive(at: seconds(1.4)) && layer.isActive(at: seconds(1.5)) && !layer.isActive(at: seconds(3)))
        #expect(layer.layerTime(at: seconds(2)) == seconds(1))
        #expect(layer.sourceTime(at: seconds(2)) == seconds(1))
        layer.stretch = 200
        #expect(layer.sourceTime(at: seconds(2)) == seconds(0.5))
        layer.stretch = -100
        #expect(layer.sourceTime(at: seconds(2), sourceDuration: seconds(10)) == seconds(9))
    }

    @Test func aNewLayerIsCentred() {
        let layer = Layer.solid(color: .white, size: PixelSize(width: 100, height: 50), in: composition)
        let matrix = layer.transform.matrix(at: .zero, is3D: false)
        #expect(matrix.apply(Vec2(50, 25)) == Vec2(200, 100)) // its anchor lands on the composition's centre
        #expect(matrix.apply(Vec2(0, 0)) == Vec2(150, 75))
    }

    @Test func transformOrderAndClockwiseRotation() {
        let matrix = LayerTransform.matrix(anchorPoint: Vec3(10, 0, 0), position: Vec3(100, 100, 0), scale: Vec3(200, 100, 100), rotation: 90, is3D: false)
        // (20, 0): minus anchor → (10, 0); scaled → (20, 0); turned 90° clockwise (y down) → (0, 20); placed → (100, 120).
        let point = matrix.apply(Vec2(20, 0))
        #expect(close(point.x, 100) && close(point.y, 120))
    }

    @Test func parentingMultipliesMatricesEachOnItsOwnClock() {
        var comp = composition
        var parent = Layer.null(in: comp)
        parent.transform.position = .vec2(50, 50, spatial: true)
        var child = Layer.solid(color: .white, size: PixelSize(width: 10, height: 10), in: comp)
        child.transform.anchorPoint = .vec2(0, 0, spatial: true)
        child.transform.position = .vec2(5, 5, spatial: true)
        child.parentID = parent.id
        comp.layers = [child, parent]
        #expect(comp.worldMatrix(of: child.id, at: .zero).apply(Vec2(0, 0)) == Vec2(55, 55))
        #expect(comp.parentingWouldCycle(child: parent.id, parent: child.id))
        #expect(!comp.parentingWouldCycle(child: child.id, parent: parent.id))
    }

    @Test func everyRowOfThePropertyTreeCanBeReadAndWritten() throws {
        EffectCatalog.register([EffectDescriptor(id: "test.blur", name: "Test Blur", category: "Test", parameters: [
            .number("radius", "Radius", default: 4, min: 0, max: 100, unit: .pixels),
        ])])
        var comp = composition
        var rectangle = ShapeItem(type: .rectangle)
        rectangle.properties["size"] = .vec2(40, 20)
        var layers = [
            Layer.solid(color: .white, in: comp),
            Layer.text(TextDocument(text: "Hi"), in: comp),
            Layer.shape(.simple(rectangle, fill: .white, stroke: .black), in: comp),
            Layer.camera(in: comp),
        ]
        layers[0].masks = [Mask(path: .rectangle(Rect(x: 0, y: 0, width: 10, height: 10)))]
        layers[0].effects = [try #require(EffectCatalog.descriptor(for: "test.blur")).makeInstance()]
        if case .text(var data) = layers[1].source {
            data.animators = [TextAnimator(properties: ["position": .vec2(0, 10)])]
            layers[1].source = .text(data)
        }
        comp.layers = layers
        for layer in comp.layers {
            let rows = layer.propertyTree().flatMap(\.properties)
            #expect(!rows.isEmpty)
            #expect(Set(rows.map(\.path)).count == rows.count)
            for row in rows {
                var copy = layer
                let property = try #require(layer.property(at: row.path), "\(layer.name): \(row.path)")
                #expect(property.kind == row.spec?.kind, "\(layer.name): \(row.path)")
                var changed = property
                changed.expression = ExpressionSource("value")
                let wasSet = copy.setProperty(changed, at: row.path)
                #expect(wasSet)
                #expect(copy.property(at: row.path) == changed)
                #expect(layer.spec(at: row.path) == row.spec)
            }
        }
        #expect(comp.layers[0].property(at: PropertyPath("transform/nope")) == nil)
        #expect(PropertyPath("effects/abc/radius").components == ["effects", "abc", "radius"])
    }

    @Test func settingAValueThroughTheCompositionUsesLayerTime() {
        var comp = composition
        var layer = Layer.solid(color: .white, in: comp)
        layer.startTime = seconds(1)
        comp.layers = [layer]
        let animated = comp.setAnimated(true, of: .opacity, layer: layer.id, at: seconds(2))
        let set = comp.setValue(.number(40), of: .opacity, layer: layer.id, at: seconds(3))
        #expect(animated && set)
        #expect(comp.layers[0].transform.opacity.keyframes.map(\.time) == [seconds(1), seconds(2)])
        let wrongKind = comp.setValue(.vec2(Vec2(1, 1)), of: .opacity, layer: layer.id, at: seconds(3))
        #expect(!wrongKind)
    }

    @Test func duplicatingAndRemovingKeepLinksStraight() {
        var comp = composition
        let parent = Layer.null(in: comp)
        var child = Layer.solid(color: .white, in: comp)
        child.parentID = parent.id
        var other = Layer.solid(color: .black, in: comp)
        other.matte = TrackMatte(layerID: child.id)
        comp.layers = [other, child, parent]

        var copy = comp
        let created = copy.duplicateLayers([child.id, parent.id])
        #expect(created.count == 2 && copy.layers.count == 5)
        let newChild = copy.layers[copy.layerIndex(child.id)! - 1], newParent = copy.layers[copy.layerIndex(parent.id)! - 1]
        #expect(newChild.id != child.id && newChild.parentID == newParent.id)
        #expect(copy.layer(other.id)?.matte?.layerID == child.id)

        comp.removeLayers([child.id])
        #expect(comp.layer(other.id)?.matte == nil)
    }
}

@Suite struct DocumentContract {
    private func sample() -> Project {
        var project = Project(name: "Sample")
        var nested = Composition(name: "Nested", size: PixelSize(width: 200, height: 100), duration: seconds(2))
        nested.layers = [Layer.solid(color: .white, in: nested)]
        var main = Composition(name: "Main", duration: seconds(5))
        var title = Layer.text(TextDocument(text: "Title"), in: main)
        title.transform.position.setAnimated(true, at: .zero)
        title.transform.position.insertKeyframe(Keyframe(time: seconds(1), value: .vec2(Vec2(10, 20)), interpolationIn: .bezier, easeIn: [.easy],
                                                         spatialIn: Vec3(-5, 0, 0)))
        title.transform.rotation.expression = ExpressionSource("time * 90")
        var star = ShapeItem(type: .polystar)
        star.properties["points"] = .number(7)
        var shape = Layer.shape(.simple(star, fill: RGBAColor(red: 1, green: 0.5, blue: 0)), in: main)
        shape.blendMode = .screen
        shape.matte = TrackMatte(layerID: title.id, channel: .luma, isInverted: true)
        shape.masks = [Mask(path: .ellipse(in: Rect(x: 0, y: 0, width: 50, height: 50)), mode: .subtract)]
        main.layers = [title, shape, Layer.precomp(nested, in: main), Layer.adjustment(in: main), Layer.camera(in: main), Layer.null(in: main)]
        project.compositions = [main, nested]
        return project
    }

    @Test func aProjectSurvivesSavingAndLoading() throws {
        let project = sample()
        let data = try JSONEncoder().encode(project)
        #expect(try JSONDecoder().decode(Project.self, from: data) == project)
    }

    @Test func aFileFromANewerVersionStillOpens() throws {
        let project = sample()
        var text = String(decoding: try JSONEncoder().encode(project), as: UTF8.self)
        text = text.replacingOccurrences(of: "\"blendMode\":\"screen\"", with: "\"blendMode\":\"someFutureMode\",\"futureField\":{\"a\":1}")
        let loaded = try JSONDecoder().decode(Project.self, from: Data(text.utf8))
        #expect(loaded.compositions[0].layers.count == project.compositions[0].layers.count)
        #expect(loaded.compositions[0].layers[1].blendMode == .normal)
    }

    @Test func validationFindsLoopsAndBrokenLinks() {
        var project = sample()
        #expect(project.validate().allSatisfy { $0.severity != .error })
        let first = project.compositions[0].layers[0].id, second = project.compositions[0].layers[1].id
        project.compositions[0].layers[0].parentID = second
        project.compositions[0].layers[1].parentID = first
        #expect(project.validate().contains { $0.severity == .error })

        var nesting = sample()
        nesting.compositions[1].layers.append(Layer.precomp(nesting.compositions[0], in: nesting.compositions[1]))
        #expect(nesting.validate().contains { $0.severity == .error })
        #expect(nesting.nestingWouldCycle(nested: nesting.compositions[0].id, container: nesting.compositions[1].id))
    }

    @Test func aChangeSetNamesWhatChangedAndWhatShowsIt() {
        let before = sample()
        #expect(ChangeSet(from: before, to: before).isEmpty)
        var after = before
        after.compositions[1].layers[0].transform.opacity = .number(50)
        let changes = ChangeSet(from: before, to: after)
        #expect(changes.compositions[before.compositions[1].id]?.layerIDs == [before.compositions[1].layers[0].id])
        #expect(changes.mayAffect(before.compositions[0].id, at: seconds(1))) // the composition that nests it
        #expect(!changes.isEverything)
    }
}

@Suite struct ContentKeyContract {
    @Test func keysAreDeterministicAndSensitive() {
        func key(_ value: PropertyValue) -> ContentKey { ContentKey(of: value) }
        #expect(key(.number(1)) == key(.number(1)))
        #expect(key(.number(1)) != key(.number(2)))
        #expect(key(.number(0)) == key(.number(-0.0)))
        #expect(key(.vec2(Vec2(1, 2))) != key(.vec2(Vec2(2, 1))))
        #expect(key(.number(1)) != key(.choice(1)))
        #expect(key(.string("ab")) != key(.string("ba")))
        var a = ContentHasher(), b = ContentHasher()
        a.combine(1); a.combine(2)
        b.combine(2); b.combine(1)
        #expect(a.finalize() != b.finalize())
        // The same in every process and every run (a disk cache can rely on it).
        #expect(key(.number(1)).description == ContentKey(of: PropertyValue.number(1)).description)
    }
}

@Suite struct TextPathOptionsContract {
    private func layer() -> (Composition, Layer, UUID) {
        let composition = Composition()
        var layer = Layer.text(TextDocument(text: "Along"), in: composition)
        let mask = Mask(path: .ellipse(in: Rect(x: 0, y: 0, width: 200, height: 200)), mode: .none)
        layer.masks = [mask]
        var options = TextPathOptions(maskID: mask.id, isReversed: true)
        options.properties["firstMargin"] = .number(24)
        layer.source = .text(TextLayerData(TextDocument(text: "Along"), pathOptions: options))
        return (composition, layer, mask.id)
    }

    @Test func pathOptionsSaveLoadAndOlderFilesStillOpen() throws {
        let (_, layer, mask) = layer()
        let data = try JSONEncoder().encode(layer)
        let loaded = try JSONDecoder().decode(Layer.self, from: data)
        #expect(loaded == layer)
        #expect(loaded.source.text?.pathOptions?.maskID == mask && loaded.source.text?.pathOptions?.isReversed == true)

        // A file written before Path Options existed has no such key.
        let older = try JSONEncoder().encode(TextLayerData(TextDocument(text: "Old")))
        var object = try #require(JSONSerialization.jsonObject(with: older) as? [String: Any])
        object.removeValue(forKey: "pathOptions")
        let reopened = try JSONDecoder().decode(TextLayerData.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(reopened.pathOptions == nil && reopened.sourceText.base.text?.text == "Old")
    }

    @Test func marginsAreOrdinaryPropertiesAndCopiesFollowTheirOwnMask() {
        var (composition, layer, mask) = layer()
        let first = PropertyPath(["text", "pathOptions", "firstMargin"]), last = PropertyPath(["text", "pathOptions", "lastMargin"])
        #expect(layer.property(at: first)?.base == .number(24))
        #expect(layer.property(at: last)?.base == .number(0)) // the spec's default
        let stored = layer.setProperty(.number(-12), at: last)
        #expect(stored)
        #expect(layer.source.text?.pathOptions?.properties["lastMargin"]?.base == .number(-12))
        let refused = layer.setProperty(.number(1), at: PropertyPath(["text", "pathOptions", "nonsense"]))
        #expect(!refused)
        let text = layer.propertyTree().first { $0.name == "Text" }
        #expect(text?.children.contains { $0.name == "Path Options" && $0.children.map(\.name) == ["First Margin", "Last Margin"] } == true)
        #expect(layer.animatedProperties().isEmpty)

        // A layer without Path Options has no such rows and refuses the property.
        var plain = Layer.text(TextDocument(text: "Plain"), in: composition)
        let plainRefused = plain.setProperty(.number(1), at: first)
        #expect(plain.property(at: first) == nil && !plainRefused)
        #expect(plain.propertyTree().first { $0.name == "Text" }?.children.contains { $0.name == "Path Options" } == false)

        // A duplicate gets fresh mask ids, and its text follows its own copy of the mask.
        composition.layers = [layer]
        let copy = composition.duplicateLayers([layer.id])[0]
        let duplicate = composition.layers.first { $0.id == copy }
        #expect(duplicate?.masks.first?.id != mask)
        #expect(duplicate?.source.text?.pathOptions?.maskID == duplicate?.masks.first?.id)
    }
}

@Suite struct RoundThreeCoreContract {
    @Test func expressionControlIDsAreFrozen() {
        ExpressionControls.registerDescriptors()
        let expected = ["control.slider": "slider", "control.angle": "angle", "control.checkbox": "checkbox",
                        "control.point": "point", "control.color": "color"]
        for (id, parameter) in expected {
            let descriptor = EffectCatalog.descriptor(for: id)
            #expect(descriptor?.kind == .control && descriptor?.category == "Expression Controls")
            #expect(descriptor?.parameters.map(\.id) == [parameter])
        }
        #expect(ExpressionControls.descriptors.count == expected.count)
    }

    @Test func newSettingsDefaultOffAndOlderFilesOpen() throws {
        var switches = LayerSwitches()
        #expect(!switches.blendsFrames)
        switches.blendsFrames = true
        #expect(try JSONDecoder().decode(LayerSwitches.self, from: JSONEncoder().encode(switches)).blendsFrames)
        #expect(try !JSONDecoder().decode(LayerSwitches.self, from: Data("{}".utf8)).blendsFrames)

        let interpretation = MediaInterpretation(primariesOverride: ColorPrimaries.rec2020, transferOverride: TransferFunction.srgb)
        let reopened = try JSONDecoder().decode(MediaInterpretation.self, from: JSONEncoder().encode(interpretation))
        #expect(reopened == interpretation)
        let older = try JSONDecoder().decode(MediaInterpretation.self, from: Data("{}".utf8))
        #expect(older.primariesOverride == nil && older.transferOverride == nil && older == MediaInterpretation())
        let file = ColorInfo(primaries: .rec709, transfer: .rec709, matrix: .rec601, isFullRange: true)
        let effective = interpretation.effectiveColor(file)
        #expect(effective.primaries == ColorPrimaries.rec2020 && effective.transfer == TransferFunction.srgb && effective.matrix == YCbCrMatrix.rec601 && effective.isFullRange)
        #expect(MediaInterpretation().effectiveColor(file) == file)
    }

    @Test func aBlendedFrameNeedsBothOfItsFrames() {
        let asset = UUID(), size = PixelSize(width: 64, height: 36)
        let first = MediaFrameRequest(assetID: asset, time: .zero), second = MediaFrameRequest(assetID: asset, time: FrameRate.fps30.frameDuration)
        let content = PlannedContent.mediaBlend(first: first, second: second, weight: 0.25, size: size)
        #expect(content.size == size)
        let layer = PlannedLayer(layerID: UUID(), samples: [LayerSample(content: content, bounds: Rect(x: 0, y: 0, width: 64, height: 36))])
        let plan = FramePlan(compositionID: UUID(), request: RenderRequest(time: .zero), size: size, layers: [layer])
        #expect(plan.mediaRequests == [first, second])
    }

    @Test func activityCountersReportDeltas() {
        let before = ActivityCounters.snapshot()
        ActivityCounters.record(.textShaping)
        ActivityCounters.record(.timelineSubmission, 3)
        let delta = ActivityCounters.snapshot().since(before)
        #expect(delta[.textShaping] >= 1 && delta[.timelineSubmission] >= 3 && delta.submissions >= 3)
    }
}
