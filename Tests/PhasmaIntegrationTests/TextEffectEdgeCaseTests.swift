import CoreVideo
import Foundation
import PhasmaCore
import PhasmaEngine
import PhasmaEval
import PhasmaRender
import PhasmaTestSupport
import PhasmaVector
import Testing

private func seconds(_ value: Double) -> MediaTime { MediaTime(seconds: value) }

private func bgraBytes(_ frame: VideoFrame) throws -> Data {
    let buffer = try ContractSupport.bgra(frame)
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let base = try #require(CVPixelBufferGetBaseAddress(buffer))
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    var data = Data(capacity: frame.size.height * frame.size.width * 4)
    for row in 0..<frame.size.height {
        data.append(base.advanced(by: row * stride).assumingMemoryBound(to: UInt8.self), count: frame.size.width * 4)
    }
    return data
}

@Suite struct TextEffectEdgeCaseTests {
    // MARK: - Part 1: Evaluator contourInput with text and shape layers

    @Test func evaluatorContourInputReceivesTextAndShapeContours() throws {
        TextEffects.registerDescriptors()
        let input = EffectContourInput(sourceParameterID: "coreSource", lineStartParameterID: "startPoint", lineEndParameterID: "endPoint")
        EffectCatalog.register([EffectDescriptor(
            id: "test.g2.contours", name: "G2 Contour Probe", category: "Utility",
            parameters: [
                .choice("coreSource", "Core Source", ["Text & Shape Paths", "Masks", "Line"]),
                .vec2("startPoint", "Start", default: Vec2(10, 20), unit: .pixels),
                .vec2("endPoint", "End", default: Vec2(200, 20), unit: .pixels),
            ],
            contourInput: input
        )])

        // 1. Text layer with Baseline Rise + contourInput effect: receives animated text contours at frame 4
        // and rest contours (matching "O" with 2 contours) at frame 60.
        let rate = FrameRate.fps30
        var comp = Composition(name: "TextContours", size: .hd1080, frameRate: rate, duration: seconds(3))
        var textLayer = Layer.text(TextDocument(text: "O", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 120)),
                                   name: "Title", in: comp)
        let rise = try #require(EffectCatalog.descriptor(for: "text.entrance.baselineRise")).makeInstance()
        var probe = try #require(EffectCatalog.descriptor(for: "test.g2.contours")).makeInstance()
        probe.params["coreSource"] = AnimatedProperty(.choice(0))
        textLayer.effects = [rise, probe]
        comp.layers = [textLayer]
        var project = Project(name: "P")
        project.compositions = [comp]

        let evaluator = Evaluator(project: project)
        let restPlan = try #require(evaluator.plan(comp.id, RenderRequest(time: rate.time(ofFrame: 60))))
        let restEffect = try #require(restPlan.layers.first?.samples.first?.effects.first)
        #expect(restEffect.typeID == "test.g2.contours")
        let restPath = try #require(restEffect.params["contours"]?.path)
        #expect(restPath.contours.count == 2, "\"O\" should supply 2 contours (outer + counter)")

        let movingPlan = try #require(evaluator.plan(comp.id, RenderRequest(time: rate.time(ofFrame: 4))))
        let movingPath = try #require(movingPlan.layers.first?.samples.first?.effects.first?.params["contours"]?.path)
        #expect(movingPath.contours.count == 2)
        #expect(movingPath != restPath, "Contours must move with the text effect during the entrance")

        // 2. Shape layer with an open stroked path + trim + contourInput effect: receives trimmed open centre line.
        var shapeComp = Composition(name: "ShapeContours", size: .hd1080, frameRate: rate, duration: seconds(2))
        let openLine = BezierPath(vertices: [PathVertex(x: 0, y: 0), PathVertex(x: 200, y: 0)], isClosed: false)
        var pathItem = ShapeItem(type: .path)
        pathItem.properties["path"] = AnimatedProperty(.path(openLine))
        var trimItem = ShapeItem(type: .trimPaths)
        trimItem.properties["end"] = .number(50)
        var strokeItem = ShapeItem(type: .stroke)
        strokeItem.properties["width"] = .number(20)
        var shapeLayer = Layer.shape(ShapeLayerData(contents: [pathItem, trimItem, strokeItem]), name: "Line", in: shapeComp)
        shapeLayer.effects = [probe]
        shapeComp.layers = [shapeLayer]
        var shapeProject = Project(name: "SP")
        shapeProject.compositions = [shapeComp]

        let shapePlan = try #require(Evaluator(project: shapeProject).plan(shapeComp.id, RenderRequest(time: .zero)))
        let shapeContours = try #require(shapePlan.layers.first?.samples.first?.effects.first?.params["contours"]?.path)
        #expect(shapeContours.contours.count == 1)
        #expect(!shapeContours.contours[0].isClosed)
        #expect(abs(shapeContours.bounds.width - 100) < 1e-4)
        #expect(abs(shapeContours.bounds.height) < 1e-4)
    }

    // MARK: - Part 3: Expressions on and reading text effects

    @Test func expressionsResolveTextEffectParametersThroughRealHost() throws {
        TextEffects.registerDescriptors()
        var comp = Composition(name: "TextEffectExpr", size: .hd1080, frameRate: .fps30, duration: seconds(4))
        var title = Layer.text(TextDocument(text: "Two words\nand a line", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 80)),
                               name: "Title", in: comp)
        var rise = try #require(EffectCatalog.descriptor(for: "text.entrance.baselineRise")).makeInstance()
        rise.params["duration"] = .number(0.85)
        rise.params["stagger"] = .number(55)
        rise.params["distanceEm"] = .number(2.25)
        rise.params["basedOn"] = AnimatedProperty(.choice(2))
        rise.params["clipToLine"] = AnimatedProperty(.bool(false))
        title.effects = [rise]

        // Read Baseline Rise's parameters both from Title itself (`effect("Baseline Rise")("Distance (em)")`)
        // and from another layer (`thisComp.layer("Title").effect(...)`), by display name, id, index, and typeID.
        title.transform.rotation.expression = ExpressionSource(#"effect("Baseline Rise")("Distance (em)")"#)

        let checks: [(label: String, expression: String, expected: PropertyValue)] = [
            ("display name Distance (em)", #"thisComp.layer("Title").effect("Baseline Rise")("Distance (em)")"#, .number(2.25)),
            ("param id distanceEm", #"thisComp.layer("Title").effect("Baseline Rise")("distanceEm")"#, .number(2.25)),
            ("1-based effect and param index", #"thisComp.layer("Title").effect(1)(3)"#, .number(2.25)),
            ("typeID lookup", #"thisComp.layer("Title").effect("text.entrance.baselineRise")("Duration")"#, .number(0.85)),
            ("stagger", #"thisComp.layer("Title").effect("Baseline Rise")("Stagger")"#, .number(55)),
            ("choice basedOn", #"thisComp.layer("Title").effect("Baseline Rise")("Based On")"#, .number(2)),
            ("toggle clipToLine", #"thisComp.layer("Title").effect("Baseline Rise")("Clip to Line") ? 1 : 0"#, .number(0)),
        ]

        var layers: [Layer] = [title]
        var probes: [(label: String, layerID: UUID, expected: PropertyValue)] = []
        for (i, check) in checks.enumerated() {
            var nullLayer = Layer.null(name: "Probe \(i)", in: comp)
            nullLayer.transform.rotation.expression = ExpressionSource(check.expression)
            layers.append(nullLayer)
            probes.append((check.label, nullLayer.id, check.expected))
        }
        comp.layers = layers
        var project = Project(name: "ExprTextEffect")
        project.compositions = [comp]

        let evaluator = Evaluator(project: project)

        // Check `effect("Baseline Rise")("Distance (em)")` on the title layer itself.
        let selfAddr = PropertyAddress(compositionID: comp.id, layerID: title.id, path: .rotation)
        #expect(evaluator.expressionError(for: selfAddr, at: .zero) == nil)
        #expect(evaluator.value(of: selfAddr, at: .zero) == .number(2.25))

        // Check all cross-layer lookups.
        for probe in probes {
            let addr = PropertyAddress(compositionID: comp.id, layerID: probe.layerID, path: .rotation)
            let err = evaluator.expressionError(for: addr, at: .zero)
            #expect(err == nil, "\(probe.label) failed: \(err?.description ?? "")")
            let actual = evaluator.value(of: addr, at: .zero)
            #expect(actual == probe.expected, "\(probe.label): expected \(probe.expected), got \(String(describing: actual))")
        }
    }

    @Test func expressionOnTextEffectParameterChangesRenderedPicture() async throws {
        let services = try EngineServices()
        let rate = FrameRate.fps30
        let size = PixelSize(width: 320, height: 180)
        let sampleTime = rate.time(ofFrame: 4)

        func makeProject(distanceExpression: String?, staticDistance: Double) throws -> (Project, UUID) {
            var comp = Composition(name: "ExprPic", size: size, frameRate: rate, duration: seconds(2))
            var title = Layer.text(
                TextDocument(text: "Rise", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 64)),
                name: "Title", position: Vec2(160, 110), in: comp
            )
            var rise = try #require(EffectCatalog.descriptor(for: "text.entrance.baselineRise")).makeInstance()
            rise.params["clipToLine"] = AnimatedProperty(.bool(false))
            rise.params["distanceEm"] = AnimatedProperty(
                .number(staticDistance),
                expression: distanceExpression.map { ExpressionSource($0) }
            )
            title.effects = [rise]
            comp.layers = [title]
            var project = Project(name: "ExprPic")
            project.compositions = [comp]
            return (project, comp.id)
        }

        // Base project: static distanceEm = 1.0 (no expression).
        let (baseProject, baseComp) = try makeProject(distanceExpression: nil, staticDistance: 1.0)
        // Driven project: base distanceEm = 1.0, expression overrides it to `value + 2.0` (= 3.0).
        let (drivenProject, drivenComp) = try makeProject(distanceExpression: "value + 2.0", staticDistance: 1.0)
        // Reference project: static distanceEm = 3.0 (no expression).
        let (refProject, refComp) = try makeProject(distanceExpression: nil, staticDistance: 3.0)

        let basePlan = try #require(Evaluator(project: baseProject).plan(baseComp, RenderRequest(time: sampleTime, allowsMotionBlur: false)))
        let drivenPlan = try #require(Evaluator(project: drivenProject).plan(drivenComp, RenderRequest(time: sampleTime, allowsMotionBlur: false)))
        let refPlan = try #require(Evaluator(project: refProject).plan(refComp, RenderRequest(time: sampleTime, allowsMotionBlur: false)))

        #expect(drivenPlan.diagnostics.isEmpty)
        #expect(drivenPlan.key != basePlan.key, "Expression on distanceEm must change the frame plan key")
        #expect(drivenPlan.key == refPlan.key, "Expression producing 3.0 must match static distanceEm = 3.0")

        let baseFrame = try await services.compositor.render(basePlan, sources: SourceFrames())
        let drivenFrame = try await services.compositor.render(drivenPlan, sources: SourceFrames())
        let refFrame = try await services.compositor.render(refPlan, sources: SourceFrames())

        let basePixels = try bgraBytes(baseFrame)
        let drivenPixels = try bgraBytes(drivenFrame)
        let refPixels = try bgraBytes(refFrame)

        #expect(drivenPixels != basePixels, "Expression on text effect parameter must change the rendered picture")
        #expect(drivenPixels == refPixels, "Expression-driven picture must match the static reference identically")
    }
}
