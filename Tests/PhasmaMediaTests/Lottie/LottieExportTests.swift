import Foundation
import PhasmaCore
import PhasmaMedia
import Testing

struct LottieExportTests {
    @Test func phasmaBuiltBallLineRingMatteAndRemappedPrecompRoundTrip() throws {
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }
        var root = Composition(name: "Design")
        var nested = Composition(name: "Original", size: PixelSize(width: 80, height: 60),
                                 duration: FrameRate.fps30.time(ofFrame: 90))
        nested.layers = [Layer.solid(name: "Blue", color: RGBAColor(red: 0, green: 0, blue: 1), in: nested)]
        let first = PropertyValue.vec2(Vec2(100, 20))
        var ball = Layer.shape(.simple(ShapeItem(type: .ellipse), fill: .white), name: "Ball", in: root)
        ball.transform.position = AnimatedProperty(first, keyframes: [
            Keyframe(time: .zero, value: first, interpolationOut: .bezier, easeOut: [.easy], spatialOut: Vec3(8, 14, 0)),
            Keyframe(time: MediaTime(seconds: 1), value: .vec2(Vec2(200, 140)), interpolationIn: .bezier,
                     easeIn: [TemporalEase(influence: 0.25, speed: 315)], spatialIn: Vec3(-20, 0, 0))
        ], isSpatial: true)

        let path = BezierPath(vertices: [PathVertex(x: 0, y: 0), PathVertex(x: 20, y: 30)], isClosed: false)
        var shapePath = ShapeItem(type: .path)
        shapePath.properties["path"] = AnimatedProperty(.path(path))
        var trim = ShapeItem(type: .trimPaths)
        trim.properties["end"] = AnimatedProperty(.number(0), keyframes: [
            Keyframe(time: .zero, value: .number(0)), Keyframe(time: MediaTime(seconds: 1), value: .number(100))
        ])
        let line = Layer.shape(ShapeLayerData(contents: [shapePath, trim, ShapeItem(type: .stroke)]), name: "Line", in: root)

        var repeater = ShapeItem(type: .repeater)
        repeater.properties["position"] = .vec2(0, 0, spatial: true)
        repeater.properties["copies"] = .number(12)
        repeater.properties["rotation"] = .number(30)
        let ring = Layer.shape(ShapeLayerData(contents: [
            ShapeItem(type: .ellipse), ShapeItem(type: .fill), repeater
        ]), name: "Ring", in: root)
        var title = Layer(name: "Title", source: .text(TextLayerData(TextDocument(text: "Title", style: TextStyle(fontName: "HelveticaNeue")))),
                          outPoint: root.duration)
        var matte = Layer.solid(name: "Matte", color: .black, in: root)
        matte.switches.isVisible = false
        title.matte = TrackMatte(layerID: matte.id)
        var precomp = Layer.precomp(nested, at: MediaTime(seconds: 1), in: root)
        precomp.parentID = ball.id
        precomp.isTimeRemapEnabled = true
        precomp.timeRemap = AnimatedProperty(.number(0), keyframes: [
            Keyframe(time: .zero, value: .number(0)),
            Keyframe(time: MediaTime(seconds: 2), value: .number(1.5))
        ])
        root.layers = [ball, line, ring, matte, title, precomp]
        root.markers = [Marker(time: MediaTime(seconds: 2), comment: "Cue")]
        let result = LottieImport(compositionID: root.id, compositions: [root, nested])
        let copy = try folder.roundTrip(result)
        #expect(copy.compositions[0].layers[4].matte?.layerID == copy.compositions[0].layers[3].id)
        #expect(copy.compositions[0].layers[5].parentID == copy.compositions[0].layers[0].id)
    }

    @Test func expressionsAndUnsupportedExportItemsWarn() throws {
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }
        let result = try folder.importJSON(lottieFixture("""
            {"ty":3,"nm":"Expressions","ind":1,"ks":{"r":{"a":0,"k":3,"x":"value + 5"}}}
            """))
        var project = folder.project(result)
        project.compositions[0].layers[0].blendMode = .divide
        project.compositions[0].layers[0].effects = [EffectInstance(typeID: "fixture.effect", name: "Unsupported Effect")]
        let movie = MediaAsset(name: "Movie", url: folder.url.appendingPathComponent("movie.mov"), kind: .video,
                               info: MediaInfo(duration: MediaTime(seconds: 1)))
        project.assets.append(movie)
        let footage = Layer(name: "Movie", source: .footage(assetID: movie.id), outPoint: MediaTime(seconds: 1))
        project.compositions[0].layers.append(footage)
        let url = folder.url.appendingPathComponent("output.json")
        let warnings = try Lottie.export(compositionID: result.compositionID, project: project, to: url)
        #expect(warnings.count == 4)
        let copy = try folder.load(url)
        #expect(copy.compositions[0].layers.count == 1)
        #expect(copy.compositions[0].layers[0].blendMode == .normal)
        #expect(copy.compositions[0].layers[0].effects.isEmpty)
        #expect(copy.compositions[0].layers[0].transform.rotation.expression == ExpressionSource("value + 5"))
        project.compositions[0].layers = [footage]
        #expect(throws: PhasmaError.self) { try Lottie.export(compositionID: result.compositionID, project: project, to: url) }
    }

    @Test func supportedEffectsUseRegisteredDescriptorsAndAnimatedUnits() throws {
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }
        registerEffects()
        let result = try folder.importJSON(lottieFixture("""
            {"ty":3,"nm":"Effects","ind":1,"ef":[
             {"ty":20,"nm":"Tint","ef":[{"v":{"k":[0,0,0]}},{"v":{"k":[1,1,0]}},{"v":{"k":65}}]},
             {"ty":21,"nm":"Fill","ef":[{"v":{"k":0}},{"v":{"k":0}},{"v":{"k":[1,0,0]}},{"v":{"k":0}},
                 {"v":{"k":0}},{"v":{"k":0}},{"v":{"a":1,"k":[{"t":0,"s":[0.25]},{"t":30,"s":[0.75]}]}}]},
             {"ty":22,"nm":"Stroke","ef":[{"v":{"k":1}},{"v":{"k":1}},{"v":{"k":0}},{"v":{"k":[0,0,1]}},
                 {"v":{"k":3}},{"v":{"k":100}},{"v":{"k":0.5}},{"v":{"k":0}},{"v":{"k":100}},{"v":{"k":15}},{"v":{"k":3}}]},
             {"ty":23,"nm":"Tritone","ef":[{"v":{"k":[1,1,0]}},{"v":{"k":[0,1,0]}},{"v":{"k":[0,0,0]}}]},
             {"ty":25,"nm":"Shadow","ef":[{"v":{"k":[0,0,0]}},{"v":{"k":127.5}},{"v":{"k":135}},
                 {"v":{"k":12}},{"v":{"k":6}}]},
             {"ty":29,"nm":"Blur","en":0,"ef":[{"v":{"k":9}},{"v":{"k":2}},{"v":{"k":1}}]},
             {"ty":99,"nm":"Unregistered","ef":[]}]}
            """))
        let effects = result.compositions[0].layers[0].effects
        #expect(result.warnings.count == 1)
        #expect(result.warnings.first?.contains("Unregistered") == true)
        #expect(effects.map(\.typeID) == ["color.tint", "generate.fill", "generate.stroke", "color.tritone",
                                        "perspective.dropShadow", "blur.gaussian"])
        #expect(effects[0].params["amount"]?.base.number == 65)
        #expect(effects[1].params["opacity"]?.keyframes.map(\.value) == [.number(25), .number(75)])
        #expect(effects[2].params["mode"]?.base.choice == 2)
        #expect(effects[2].params["opacity"]?.base.number == 50)
        #expect(effects[3].params["midtones"]?.base.color == RGBAColor(red: 0, green: 1, blue: 0))
        #expect(effects[4].params["opacity"]?.base.number == 50)
        #expect(effects[4].params["softness"]?.base.number == 6)
        #expect(!effects[5].isEnabled)
        #expect(effects[5].params["axis"]?.base.choice == 1)
        #expect(effects[5].params["repeatEdge"]?.base.bool == true)
        _ = try folder.roundTrip(result)
    }

    private func registerEffects() {
        // Media tests only depend on Core and Media. Match the real descriptors' public IDs and parameter kinds.
        let color: (String) -> PropertySpec = { .color($0, $0, default: .black) }
        let number: (String) -> PropertySpec = { .number($0, $0, default: 0) }
        let flag: (String) -> PropertySpec = { PropertySpec(id: $0, name: $0, kind: .bool, defaultValue: .bool(false)) }
        let descriptors: [(String, [PropertySpec])] = [
            ("color.tint", [color("mapBlack"), color("mapWhite"), number("amount")]),
            ("generate.fill", [color("color"), number("opacity")]),
            ("generate.stroke", [number("width"), number("opacity"), color("color"), .choice("mode", "Paint Style", ["a", "b", "c"])]),
            ("color.tritone", [color("shadows"), color("midtones"), color("highlights")]),
            ("perspective.dropShadow", [color("color"), number("opacity"), number("direction"), number("distance"),
                                       number("softness"), flag("shadowOnly")]),
            ("blur.gaussian", [number("radius"), .choice("axis", "Axis", ["a", "b", "c"]), flag("repeatEdge")])
        ]
        EffectCatalog.register(descriptors.compactMap { id, specs in
            if EffectCatalog.descriptor(for: id) != nil { return nil }
            return EffectDescriptor(id: id, name: id, category: "Fixture", parameters: specs)
        })
    }

    @Test func lottieReleaseThroughput() throws {
        let folder = try LottieFixtureFolder()
        defer { folder.remove() }
        let records = (1...48).map { index in
            """
            {"ty":4,"ind":\(index),"nm":"Layer \(index)","ks":{"p":{"a":1,"k":[
                {"t":0,"s":[0,0],"to":[25,20],"ti":[-25,20],"o":{"x":0.25,"y":0.1},"i":{"x":0.65,"y":0.9}},
                {"t":120,"s":[200,100]}]}},"shapes":[
                {"ty":"el","s":{"k":[10,10]},"p":{"k":[0,0]}},{"ty":"fl","c":{"k":[0.3,0.5,1]},"o":{"k":100},"r":1}]}
            """
        }.joined(separator: ",")
        let source = folder.url.appendingPathComponent("performance.json")
        let destination = folder.url.appendingPathComponent("export.json")
        try Data(lottieFixture(records).utf8).write(to: source)
        let warm = try folder.load(source)
        _ = try Lottie.export(compositionID: warm.compositionID, project: folder.project(warm), to: destination)
        var imports: [Double] = [], exports: [Double] = []
        for _ in 0..<11 {
            let t0 = DispatchTime.now().uptimeNanoseconds
            let output = try Lottie.importAnimation(at: source)
            let t1 = DispatchTime.now().uptimeNanoseconds
            let project = folder.project(output)
            _ = try Lottie.export(compositionID: output.compositionID, project: project, to: destination)
            let t2 = DispatchTime.now().uptimeNanoseconds
            imports.append(Double(t1 - t0) / 1e6)
            exports.append(Double(t2 - t1) / 1e6)
            #expect(output.compositions[0].layers.count == 48)
        }
        print("Lottie 48-layer median import \(imports.sorted()[5]) ms, export \(exports.sorted()[5]) ms over 11 iterations")
    }
}
