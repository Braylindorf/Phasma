import Foundation
import PhasmaCore
import PhasmaEval
import Testing

@Suite struct RoundTwoExpressionTests {
    @Test func compositionCameraPropertyMetadataAndTimecode() throws {
        var comp = Composition(frameRate: .fps29_97, backgroundColor: RGBAColor(red: 0.25, green: 0.5, blue: 0.75))
        comp.duration = comp.frameRate.time(ofFrame: 3600)
        var camera = Layer.camera(name: "First Camera", in: comp)
        camera.inPoint = comp.frameRate.time(ofFrame: 1700)
        var solid = Layer.solid(color: .white, in: comp)
        solid.transform.rotation.expression = ExpressionSource("thisComp.bgColor[1] * 100 + colorDepth + thisProperty.propertyIndex")
        var title = Layer.text(TextDocument(text: "Original"), in: comp)
        var text = try #require(title.source.text)
        text.sourceText.expression = ExpressionSource(#"thisComp.activeCamera ? thisComp.activeCamera.name + " " + timeToCurrentFormat() : "none""#)
        title.source = .text(text)
        comp.layers = [camera, solid, title]
        var project = Project()
        project.compositions = [comp]
        let evaluator = Evaluator(project: project)
        let rotation = PropertyAddress(compositionID: comp.id, layerID: solid.id, path: .rotation)
        let sourceText = PropertyAddress(compositionID: comp.id, layerID: title.id, path: .sourceText)
        #expect(evaluator.value(of: rotation, at: .zero) == .number(86))
        #expect(evaluator.value(of: sourceText, at: .zero)?.text?.text == "none")
        let at = comp.frameRate.time(ofFrame: 1800)
        #expect(evaluator.value(of: sourceText, at: at)?.text?.text == "First Camera 00:01:00;02")
        #expect(evaluator.expressionError(for: sourceText, at: at) == nil)
    }

    @Test func toWorldAndSourceRectUseTheDocument() throws {
        var comp = Composition(size: PixelSize(width: 360, height: 200))
        var parent = Layer.null(in: comp)
        parent.switches.is3D = true
        parent.transform.anchorPoint = .vec3(0, 0, 0)
        parent.transform.position = .vec3(10, 20, 30)
        var card = Layer.solid(color: .white, in: comp)
        card.switches.is3D = true
        card.transform.anchorPoint = .vec3(0, 0, 0)
        card.transform.position = .vec3(100, 200, 300)
        card.parentID = parent.id
        let paragraph = Layer.text(TextDocument(text: "Hi", style: TextStyle(fontSize: 22), boxSize: Vec2(275, 125)),
                                   name: "Paragraph", in: comp)
        var rectangle = ShapeItem(type: .rectangle)
        rectangle.properties["size"] = .vec2(100, 50)
        var stroke = ShapeItem(type: .stroke)
        stroke.properties["width"] = .number(12)
        let shape = Layer.shape(ShapeLayerData(contents: [rectangle, stroke]), name: "Outline", in: comp)
        var probe = Layer.solid(color: .white, in: comp)
        probe.switches.is3D = true
        probe.transform.position = AnimatedProperty(.vec3(.zero), expression: ExpressionSource(#"thisComp.layer(3).toWorld([1,2,3])"#))
        probe.transform.rotation.expression = ExpressionSource(#"thisComp.layer("Paragraph").sourceRectAtTime(time, true).width"#)
        probe.transform.opacity.expression = ExpressionSource(#"let l=thisComp.layer("Outline"); l.sourceRectAtTime(time,true).width-l.sourceRectAtTime(time,false).width"#)
        comp.layers = [probe, parent, card, paragraph, shape]
        var project = Project()
        project.compositions = [comp]
        let evaluator = Evaluator(project: project)
        func value(_ path: PropertyPath) -> PropertyValue? {
            evaluator.value(of: PropertyAddress(compositionID: comp.id, layerID: probe.id, path: path), at: .zero)
        }
        #expect(value(.position) == .vec3(Vec3(111, 222, 333)))
        #expect(value(.rotation) == .number(275))
        #expect(value(.opacity) == .number(12))
    }

    @Test func worldSpaceKeepsZForAFlat3DLayer() throws {
        var comp = Composition()
        var card = Layer.solid(color: .white, in: comp)
        card.switches.is3D = true
        card.transform.anchorPoint = .vec2(0, 0)
        card.transform.position = .vec2(10, 20)
        var probe = Layer.null(in: comp)
        probe.transform.rotation.expression = ExpressionSource("thisComp.layer(2).toWorld([2,3]).length")
        comp.layers = [probe, card]
        var project = Project()
        project.compositions = [comp]
        let evaluator = Evaluator(project: project)
        let address = PropertyAddress(compositionID: comp.id, layerID: probe.id, path: .rotation)
        #expect(evaluator.value(of: address, at: .zero) == .number(3))
        project.compositions[0].layers[1].switches.is3D = false
        #expect(Evaluator(project: project).value(of: address, at: .zero) == .number(2))
    }

    @Test func sourceTextStyleSettersReturnStyledDocumentsAndKeepOriginal() throws {
        var comp = Composition()
        let source = Layer.text(TextDocument(text: "Launch", style: TextStyle(fontName: "Menlo", fontSize: 24,
                                                                              fillColor: .white, tracking: 55)), name: "Seed", in: comp)
        var result = Layer.text(TextDocument(text: "Old"), in: comp)
        var data = try #require(result.source.text)
        data.sourceText.expression = ExpressionSource("""
            let s = thisComp.layer("Seed").text.sourceText.style;
            s.setFontSize(s.fontSize * 2).setFillColor([0.25, 0.5, 1]).setText(s.font + " " + s.tracking);
            """)
        result.source = .text(data)
        comp.layers = [result, source]
        var project = Project()
        project.compositions = [comp]
        let evaluator = Evaluator(project: project)
        let address = PropertyAddress(compositionID: comp.id, layerID: result.id, path: .sourceText)
        let styled = try #require(evaluator.value(of: address, at: .zero)?.text)
        #expect(styled.text == "Menlo 55")
        #expect(styled.style.fontSize == 48)
        #expect(styled.style.fillColor == RGBAColor(red: 0.25, green: 0.5, blue: 1))
        #expect(evaluator.expressionError(for: address, at: .zero) == nil)
        #expect(source.source.text?.sourceText.base.text?.style.fontSize == 24)
        project.compositions[0].layers[0].source = .text(TextLayerData(styled))
        let request = RenderRequest(time: .zero)
        #expect(evaluator.plan(comp.id, request)?.key == Evaluator(project: project).plan(comp.id, request)?.key)
    }
}
