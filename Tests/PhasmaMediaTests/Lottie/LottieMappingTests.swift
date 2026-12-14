import Foundation
import PhasmaCore
import PhasmaMedia
import Testing

struct LottieMappingTests {
    @Test func shapeTreeCoversGeometryPaintAndOperators() throws {
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }
        let result = try folder.importJSON(lottieFixture("""
        {"ty":4,"ind":1,"nm":"Shape","shapes":[{"ty":"gr","nm":"Group","it":[
            {"ty":"rc","s":{"a":0,"k":[20,30]},"p":{"k":[1,2]},"r":{"k":4}},
            {"ty":"el","s":{"k":[12,15]},"p":{"k":[7,8]}},
            {"ty":"sr","sy":1,"pt":{"k":7},"p":{"k":[10,7]},"r":{"k":30},"ir":{"k":4},"or":{"k":10},"os":{"k":50}},
            {"ty":"sh","ks":{"k":{"v":[[1,2],[3,4]],"i":[[0,0],[-1,0]],"o":[[1,0],[0,0]],"c":true}}},
            {"ty":"fl","bm":1,"r":2,"o":{"k":80},"c":{"k":[1,0.2,0,1]}},
            {"ty":"st","c":{"k":[0,0,1,1]},"o":{"k":90},"w":{"k":3},"lc":2,"lj":3,"ml":12,
             "d":[{"n":"d","v":{"k":6}},{"n":"g","v":{"k":2}},{"n":"o","v":{"k":1}}]},
            {"ty":"gf","t":1,"r":2,"s":{"k":[1,1]},"e":{"k":[8,9]},"o":{"k":100},
             "g":{"p":2,"k":{"k":[0,0,0,0,1,1,0,0,0,1,0.5,0.25,1,0.5]}}},
            {"ty":"gs","t":2,"s":{"k":[0,0]},"e":{"k":[20,20]},"o":{"k":60},"w":{"k":2},"lc":3,"lj":2,
             "g":{"p":2,"k":{"k":[0,0,1,0,1,0,0,1]}}},
            {"ty":"tm","s":{"k":12},"e":{"a":1,"k":[{"t":0,"s":[0]},{"t":24,"s":[100]}]},"o":{"k":18},"m":2},
            {"ty":"rp","c":{"k":8},"o":{"k":2},"m":2,"tr":{"r":{"k":45},"p":{"k":[25,0]},"so":{"k":90},"eo":{"k":20}}},
            {"ty":"rd","r":{"k":5}}, {"ty":"mm","mm":4},
            {"ty":"op","a":{"k":-3},"lj":2,"ml":{"k":9}}, {"ty":"pb","a":{"k":25}},
            {"ty":"zz","s":{"k":7},"r":{"k":4},"pt":{"k":2}}, {"ty":"tw","a":{"k":22},"c":{"k":[3,4]}},
            {"ty":"tr","a":{"k":[3,4]},"p":{"k":[5,6]},"sk":{"k":8},"sa":{"k":35},"r":{"k":12},"o":{"k":80}}]}]}
        """))
        #expect(result.warnings.isEmpty)
        let group = try #require(result.compositions[0].layers[0].source.shape?.contents.first)
        #expect(group.property("skew")?.base.number == 8)
        #expect(group.property("anchorPoint")?.base.vec2 == Vec2(3, 4))
        let items = group.items
        #expect(items.map(\.type) == [.rectangle, .ellipse, .polystar, .path, .fill, .stroke, .gradientFill,
            .gradientStroke, .trimPaths, .repeater, .roundCorners, .mergePaths, .offsetPaths, .puckerBloat, .zigZag, .twist])
        #expect(items[0].property("roundness")?.base.number == 4)
        #expect(items[1].property("size")?.base.vec2 == Vec2(12, 15))
        #expect(items[2].property("points")?.base.number == 7)
        #expect(items[3].property("path")?.base.path?.contours[0].vertices[1].inTangent == Vec2(-1, 0))
        #expect(items[4].property("fillRule")?.base.choice == 1)
        #expect(items[4].property("blendMode")?.base.choice == BlendMode.allCases.firstIndex(of: .multiply))
        #expect(items[5].property("lineJoin")?.base.choice == 2)
        #expect(items[5].property("gap")?.base.number == 2)
        #expect(items[6].property("colors")?.base.gradient?.stops[1] ==
            GradientStop(offset: 0.5, color: RGBAColor(red: 0.5, green: 0, blue: 0, alpha: 0.25)))
        #expect(items[7].property("type")?.base.choice == 1)
        #expect(items[8].property("end")?.value(at: .fps30Frame(12)).number == 50)
        #expect(items[9].property("endOpacity")?.base.number == 20)
        #expect(items[10].property("radius")?.base.number == 5)
        #expect(items[11].property("mode")?.base.choice == 3)
        #expect(items[12].property("amount")?.base.number == -3)
        #expect(items[13].property("amount")?.base.number == 25)
        #expect(items[14].property("points")?.base.choice == 1)
        #expect(items[15].property("center")?.base.vec2 == Vec2(3, 4))
        _ = try folder.roundTrip(result)
    }

    @Test func animatedGradientsAndPathMorphsRetainTheirKeys() throws {
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }
        let first = #"{"v":[[0,0],[10,0]],"i":[[0,0],[-2,0]],"o":[[2,0],[0,0]],"c":false}"#
        let last = #"{"v":[[0,0],[20,10]],"i":[[0,0],[-4,0]],"o":[[4,0],[0,0]],"c":false}"#
        let result = try folder.importJSON(lottieFixture("""
            {"ty":4,"ind":1,"nm":"Morph","shapes":[
              {"ty":"sh","ks":{"a":1,"k":[{"t":0,"s":[\(first)],"e":[\(last)]},{"t":30}]}},
              {"ty":"gf","t":2,"g":{"p":2,"k":{"a":1,"k":[
                {"t":0,"s":[0,1,0,0,1,0,0,1,0,0.5,1,1]},
                {"t":30,"s":[0,0,1,0,1,0,0,1,0,1,1,0.5]}]}}}]}
            """))
        let shapes = try #require(result.compositions[0].layers[0].source.shape?.contents)
        let path = try #require(shapes[0].property("path")?.value(at: MediaTime(seconds: 0.5)).path)
        #expect(path.contours[0].vertices[1].point == Vec2(15, 5))
        #expect(path.contours[0].vertices[1].inTangent == Vec2(-3, 0))
        let gradient = try #require(shapes[1].property("colors")?.value(at: MediaTime(seconds: 0.5)).gradient)
        #expect(gradient.stops[0].color == RGBAColor(red: 0.5, green: 0.5, blue: 0, alpha: 0.75))
        #expect(gradient.stops[1].color == RGBAColor(red: 0, green: 0, blue: 1, alpha: 0.75))
        _ = try folder.roundTrip(result)
    }

    @Test func nestingMasksMattesParentingAndMarkers() throws {
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }
        let path = #"{"v":[[0,0],[20,0],[0,20]],"i":[[0,0],[0,0],[0,0]],"o":[[0,0],[0,0],[0,0]],"c":true}"#
        let masks = ["a", "s", "i", "l", "d", "f", "n"].map { mode in
            """
            {"mode":"\(mode)","nm":"\(mode)","inv":true,"pt":{"k":\(path)},"o":{"k":80},"x":{"k":2},"f":{"k":[3,5]}}
            """
        }.joined(separator: ",")
        let result = try folder.importJSON(lottieFixture("""
            {"ty":1,"ind":4,"nm":"Provider","td":1,"sw":320,"sh":180,"sc":"#00FF80"},
            {"ty":0,"ind":1,"nm":"Precomp","parent":3,"tt":4,"refId":"nested","w":150,"h":100,"st":12,"ip":12,
             "tm":{"a":1,"k":[{"t":12,"s":[0.5]},{"t":42,"s":[0.9]}]},
             "masksProperties":[\(masks)]},
            {"ty":3,"ind":3,"nm":"Parent","ddd":1,"bm":2,
             "ks":{"a":{"k":[1,2,3]},"s":{"k":[10,20,30]},"px":{"k":7},"py":{"k":8},"pz":{"k":9},
                   "or":{"k":[1,2,3]},"rx":{"k":4},"ry":{"k":5},"rz":{"k":6}}},
            {"ty":4,"ind":2,"nm":"Explicit matte","tp":4,"tt":1,"shapes":[]}
            """, extra: """
            ,"markers":[{"tm":20,"dr":5,"cm":"Beat"}],
             "assets":[{"id":"nested","layers":[{"ty":4,"ind":11,"nm":"Nested drawing","shapes":[]}]}]
            """))
        let root = result.compositions[0]
        let child = result.compositions[1]
        #expect(result.warnings.isEmpty)
        #expect(child.name == "Precomp")
        #expect(child.size == PixelSize(width: 150, height: 100))
        #expect(root.markers[0].time == .fps30Frame(20))
        #expect(root.markers[0].duration == .fps30Frame(5))
        #expect(root.markers[0].comment == "Beat")
        #expect(root.layers[0].source == .solid(SolidSource(color: RGBAColor(red: 0, green: 1, blue: 128.0 / 255),
            size: PixelSize(width: 320, height: 180))))
        #expect(!root.layers[0].switches.isVisible)
        let nested = root.layers[1], parent = root.layers[2]
        #expect(nested.source.compositionID == child.id)
        #expect(nested.parentID == parent.id)
        #expect(nested.matte == TrackMatte(layerID: root.layers[0].id, channel: .luma, isInverted: true))
        #expect(root.layers[3].matte?.layerID == root.layers[0].id)
        #expect(nested.timeRemap.value(at: MediaTime(seconds: 0.5)).number == 0.7)
        #expect(nested.masks.map(\.mode) == [.add, .subtract, .intersect, .lighten, .darken, .difference, .none])
        #expect(nested.masks[0].isInverted)
        #expect(nested.masks[0].path.base.path?.vertexCount == 3)
        #expect(nested.masks[0].feather.base.vec2 == Vec2(3, 5))
        #expect(nested.masks[0].expansion.base.number == 2)
        #expect(parent.switches.is3D)
        #expect(parent.blendMode == .screen)
        #expect(parent.transform.position.base.vec3 == Vec3(7, 8, 9))
        #expect(parent.transform.orientation.base.vec3 == Vec3(1, 2, 3))
        #expect(parent.transform.rotation.base.number == 6)
        _ = try folder.roundTrip(result)
    }

    @Test func textDocumentsFontAndAnimatorRemainEditable() throws {
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }
        let result = try folder.importJSON(lottieFixture("""
            {"ty":5,"ind":1,"nm":"Title","t":{
              "d":{"k":[
                {"t":0,"s":{"t":"Start","f":"FixtureFont","s":28,"fc":[1,0,0],"sc":[0,0,1],"sw":2,"of":true,
                            "tr":12,"lh":34,"j":2,"sz":[100,80],"ps":[4,5]}},
                {"t":30,"s":{"t":"End\\rTitle","f":"FixtureFont","s":30,"fc":[0,1,0],"sz":[100,80],"ps":[4,5]}}]},
              "a":[{"nm":"Reveal","s":{"b":3,"sh":2,"r":1,"rn":1,"s":{"k":20},"e":{"k":80},"a":{"k":100},
                                        "o":{"k":0},"sm":{"k":100},"xe":{"k":0},"ne":{"k":0}},
                                  "a":{"o":{"k":0},"p":{"k":[0,10]},"t":{"k":60}}}]}}
            """, extra: """
            ,"fonts":{"list":[{"fName":"FixtureFont","fFamily":"Helvetica Neue","fStyle":"Regular"}]}
            """))
        let layer = result.compositions[0].layers[0]
        let text = try #require(layer.source.text)
        let first = try #require(text.sourceText.base.text)
        #expect(layer.transform.anchorPoint.base.vec2 == Vec2(-4, -5))
        #expect(first.style.fontName == "HelveticaNeue")
        #expect(first.style.fontSize == 28)
        #expect(first.style.strokeWidth == 2)
        #expect(first.style.strokeOverFill)
        #expect(first.style.tracking == 12)
        #expect(first.style.leading == 34)
        #expect(first.justification == .center)
        #expect(first.boxSize == Vec2(100, 80))
        #expect(text.sourceText.value(at: .fps30Frame(29)).text?.text == "Start")
        #expect(text.sourceText.value(at: .fps30Frame(30)).text?.text == "End\nTitle")
        let animator = text.animators[0]
        #expect(animator.name == "Reveal")
        #expect(animator.properties["position"]?.base.vec2 == Vec2(0, 10))
        #expect(animator.selectors[0].unit == .words)
        #expect(animator.selectors[0].shape == .rampUp)
        #expect(animator.selectors[0].randomizeOrder)
        #expect(animator.selectors[0].properties["start"]?.base.number == 20)
        _ = try folder.roundTrip(result)
    }

    @Test func badDataWarnsAndRemainingLayersStayValid() throws {
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }
        let malformed = ["{", #"{"fr":30,"layers":[],"w":1}"#, #"{"w":1,"h":2,"ip":0,"op":2,"fr":true,"layers":[]}"#,
                         #"{"w":1,"h":2,"ip":0,"op":2,"fr":30,"layers":"wrong"}"#]
        for json in malformed {
            let url = folder.url.appendingPathComponent("bad.json")
            try Data(json.utf8).write(to: url)
            #expect(!Lottie.isAnimation(at: url))
            #expect(throws: PhasmaError.self) { try Lottie.importAnimation(at: url) }
        }
        let result = try folder.importJSON(lottieFixture("""
            {"ty":99,"nm":"Unknown"}, {"ty":6,"nm":"Audio"}, {"ty":13,"nm":"Camera"},
            {"ty":4,"nm":"Broken Path","ind":1,"parent":2,"tp":2,"tt":1,"bm":42,"ao":1,
             "shapes":[{"ty":"sh","ks":{"k":{"v":[[1,2]],"i":[],"o":[],"c":true}}},
                       {"ty":"alien"},{"ty":"alien"}]},
            {"ty":3,"nm":"Cycle","ind":2,"parent":1,"tp":1,"tt":1,"sr":0},
            {"ty":2,"nm":"Missing Image","refId":"gone"},
            {"ty":5,"nm":"Missing Font","t":{"d":{"k":[{"t":0,"s":{"t":"Sample","f":"PhasmaFontUnavailable-123","s":28}}]}}},
            {"ty":0,"nm":"Nesting","refId":"cyclic"}, false
            """, extra: """
            ,"assets":[{"id":"cyclic","layers":[{"ty":0,"nm":"Self","refId":"cyclic"}]}]
            """))
        #expect(result.compositions[0].layers.count == 4)
        #expect(result.warnings.count == Set(result.warnings).count)
        for fragment in ["Unknown", "Audio", "Camera", "invalid constant", "alien", "cyclic parent", "cyclic track matte",
                         "time stretch", "Auto-orientation", "Missing Image", "Missing Font", "cyclic precomposition"] {
            #expect(result.warnings.contains { $0.contains(fragment) }, Comment(rawValue: fragment))
        }
        _ = try folder.roundTrip(result)
    }
}

private extension MediaTime {
    static func fps30Frame(_ frame: Int) -> MediaTime { FrameRate.fps30.time(ofFrame: frame) }
}
