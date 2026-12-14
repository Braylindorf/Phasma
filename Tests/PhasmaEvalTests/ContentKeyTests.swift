import Foundation
import PhasmaCore
import PhasmaEval
import Testing

@Suite struct ContentKeyTests {
    private enum Impact {
        case none, placement, layer, frame
    }

    @Test func sampledFieldsAndStackFieldsChangeTheAppropriateKey() throws {
        let radius = EffectDescriptor(id: "eval.keys.blur", name: "Blur", category: "Tests",
                                      parameters: [.number("radius", "Radius", default: 8)])
        let tint = EffectDescriptor(id: "eval.keys.tint", name: "Tint", category: "Tests",
                                    parameters: [.color("color", "Color", default: .white)])
        EffectCatalog.register([radius, tint])
        var comp = Composition()
        var layer = Layer.solid(name: "Foreground", color: .white, size: PixelSize(width: 200, height: 120), in: comp)
        layer.inPoint = MediaTime(seconds: 1)
        layer.effects = [radius.makeInstance(), tint.makeInstance()]
        layer.masks = [
            Mask(path: .rectangle(Rect(x: 0, y: 0, width: 100, height: 100))),
            Mask(path: .rectangle(Rect(x: 5, y: 5, width: 20, height: 20)), mode: .subtract),
        ]
        comp.layers = [layer, .solid(color: .black, in: comp)]
        var project = Project()
        project.compositions = [comp]
        let patches: [(String, Impact, (inout Layer) -> Void)] = [
            ("identity and metadata", .none, {
                $0.id = UUID()
                $0.name = "Hidden from keys"
                $0.comment = "Comment"
                $0.switches.isLocked = true
                $0.switches.isShy = true
            }),
            ("audio", .none, {
                $0.audioLevels = .vec2(-20, -10)
                $0.switches.isAudible = false
            }),
            ("local clock for time-invariant effects", .none, { $0.startTime = MediaTime(seconds: -2) }),
            ("effect name and instance identity", .none, {
                $0.effects[0].id = UUID()
                $0.effects[0].name = "Soft blur"
            }),
            ("mask name and identity", .none, {
                $0.masks[0].id = UUID()
                $0.masks[0].name = "Other name"
            }),
            ("position", .placement, { $0.transform.position = .vec2(86, 74) }),
            ("anchor", .placement, { $0.transform.anchorPoint = .vec2(5, 9) }),
            ("scale", .placement, { $0.transform.scale = .vec2(150, 75) }),
            ("rotation", .placement, { $0.transform.rotation = .number(22) }),
            ("opacity", .placement, { $0.transform.opacity = .number(67) }),
            ("solid color", .layer, { $0.source = .solid(SolidSource(color: .black, size: PixelSize(width: 200, height: 120))) }),
            ("solid size", .layer, { $0.source = .solid(SolidSource(color: .white, size: PixelSize(width: 198, height: 120))) }),
            ("mask path", .layer, {
                $0.masks[0].path = AnimatedProperty(.path(.rectangle(Rect(x: 20, y: 0, width: 80, height: 100))))
            }),
            ("mask feather", .layer, { $0.masks[0].feather = .vec2(7, 1) }),
            ("mask opacity", .layer, { $0.masks[0].opacity = .number(75) }),
            ("mask expansion", .layer, { $0.masks[0].expansion = .number(10) }),
            ("mask mode", .layer, { $0.masks[1].mode = .intersect }),
            ("mask inversion", .layer, { $0.masks[0].isInverted = true }),
            ("mask order", .layer, { $0.masks.reverse() }),
            ("effect parameters", .layer, { $0.effects[0].params["radius"] = .number(42) }),
            ("effect enable", .layer, { $0.effects[0].isEnabled = false }),
            ("effect global enable", .layer, { $0.switches.effectsEnabled = false }),
            ("effect order", .layer, { $0.effects.reverse() }),
            ("blend mode", .frame, { $0.blendMode = .screen }),
            ("adjustment", .frame, { $0.switches.isAdjustment = true }),
            ("preserve alpha", .frame, { $0.switches.preservesTransparency = true }),
        ]
        let request = RenderRequest(time: MediaTime(seconds: 2))
        let earlyRequest = RenderRequest(time: .zero)
        let original = try #require(Evaluator(project: project).plan(comp.id, request))
        let early = try #require(Evaluator(project: project).plan(comp.id, earlyRequest))
        let sample = try #require(original.layers.last?.centerSample)
        for (name, impact, patch) in patches {
            var changed = project
            patch(&changed.compositions[0].layers[0])
            let evaluation = Evaluator(project: changed)
            let after = try #require(evaluation.plan(comp.id, request))
            let edited = try #require(after.layers.last?.centerSample)
            #expect((sample.contentKey != edited.contentKey) == (impact == .layer), "\(name)")
            #expect((sample.placedKey != edited.placedKey) == (impact == .layer || impact == .placement), "\(name)")
            #expect((original.key != after.key) == (impact != .none), "\(name)")
            #expect(evaluation.plan(comp.id, earlyRequest)?.key == early.key, "\(name)")
        }
    }

    @Test func frameKeysIncludeOnlyTheRequestedPictureAndTimeVaryingEffectsUseLayerTime() throws {
        let noise = EffectDescriptor(id: "eval.keys.noise", name: "Noise", category: "Tests", parameters: [], usesTime: true)
        EffectCatalog.register([noise])
        var comp = Composition()
        var front = Layer.solid(color: .white, in: comp)
        let back = Layer.solid(color: .black, in: comp)
        comp.layers = [front, back]
        var project = Project()
        project.compositions = [comp]
        let request = RenderRequest(time: MediaTime(seconds: 2))
        let base = try #require(Evaluator(project: project).plan(comp.id, request))
        #expect(Evaluator(project: project).plan(comp.id, RenderRequest(time: .zero, intent: .final))?.key == base.key)
        #expect(Evaluator(project: project).plan(comp.id, RenderRequest(time: .zero, region: Rect(x: 20, y: 30, width: 50, height: 80)))?.key != base.key)
        #expect(Evaluator(project: project).plan(comp.id, RenderRequest(time: .zero, scale: 0.5))?.key != base.key)
        project.compositions[0].backgroundColor = .white
        #expect(Evaluator(project: project).plan(comp.id, request)?.key == base.key)
        project.compositions[0].blendDomain = .linear
        #expect(Evaluator(project: project).plan(comp.id, request)?.key != base.key)
        project.compositions[0].blendDomain = .display
        project.compositions[0].layers.reverse()
        #expect(Evaluator(project: project).plan(comp.id, request)?.key != base.key)
        project.compositions[0].size = PixelSize(width: 200, height: 200)
        project.compositions[0].layers.reverse()
        #expect(Evaluator(project: project).plan(comp.id, request)?.key != base.key)

        front.effects = [noise.makeInstance()]
        front.startTime = MediaTime(seconds: 1)
        project.compositions[0].layers = [front, back]
        let evaluation = Evaluator(project: project)
        let now = try #require(evaluation.plan(comp.id, request)?.layers.last?.centerSample)
        let before = try #require(evaluation.plan(comp.id, RenderRequest(time: .zero))?.layers.last?.centerSample)
        #expect(now.layerTime == MediaTime(seconds: 1))
        #expect(before.layerTime == MediaTime(seconds: -1))
        #expect(now.contentKey != before.contentKey)
    }

    @Test func urlIdentityAndFileVersionsInvalidateAtOnlyTheDependentFrames() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "phasma-eval-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let originalURL = directory.appending(path: "original")
        let proxyURL = directory.appending(path: "proxy")
        // These files are fingerprints only; the evaluator never opens them as media.
        try Data([1]).write(to: originalURL)
        try Data([2]).write(to: proxyURL)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: proxyURL.path)

        var comp = Composition()
        var asset = MediaAsset(name: "Plate", url: originalURL, kind: .image,
                               info: MediaInfo(duration: .zero, video: VideoStreamInfo(encodedSize: comp.size,
                                             displaySize: comp.size, frameRate: .fps30), fileSize: 1))
        asset.proxyURL = proxyURL
        var layer = Layer.footage(asset, in: comp)
        layer.inPoint = MediaTime(seconds: 2)
        comp.layers = [layer]
        var project = Project()
        project.assets = [asset]
        project.compositions = [comp]

        let first = Evaluator(project: project, mediaVersions: Evaluator.mediaVersions(for: project), usesProxies: true)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2000)], ofItemAtPath: proxyURL.path)
        let second = Evaluator(project: project, mediaVersions: Evaluator.mediaVersions(for: project), usesProxies: true)
        let preview = RenderRequest(time: MediaTime(seconds: 2))
        let final = RenderRequest(time: preview.time, intent: .final)
        #expect(first.plan(comp.id, preview)?.key != second.plan(comp.id, preview)?.key)
        #expect(first.plan(comp.id, final)?.key == second.plan(comp.id, final)?.key)
        let originalsOnly = Evaluator(project: project, mediaVersions: Evaluator.mediaVersions(for: project))
        #expect(originalsOnly.plan(comp.id, preview)?.key == second.plan(comp.id, final)?.key)
        #expect(originalsOnly.plan(comp.id, preview)?.key != second.plan(comp.id, preview)?.key)
        #expect(first.plan(comp.id, RenderRequest(time: .zero))?.key == second.plan(comp.id, RenderRequest(time: .zero))?.key)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 3000)], ofItemAtPath: originalURL.path)
        let third = Evaluator(project: project, mediaVersions: Evaluator.mediaVersions(for: project), usesProxies: true)
        #expect(third.plan(comp.id, final)?.key != second.plan(comp.id, final)?.key)

        var changed = project
        changed.assets[0].url = directory.appending(path: "Relink")
        #expect(Evaluator(project: changed).plan(comp.id, final)?.key != Evaluator(project: project).plan(comp.id, final)?.key)
        changed = project
        let newID = UUID()
        changed.assets[0].id = newID
        changed.compositions[0].layers[0].source = .footage(assetID: newID)
        #expect(Evaluator(project: changed).plan(comp.id, final)?.key != Evaluator(project: project).plan(comp.id, final)?.key)
    }

    @Test func sampledVectorsKeepTheirKeysAcrossPlacementChangesAndUpdateAtTheEditedSamples() throws {
        var comp = Composition()
        var shape = ShapeItem(type: .ellipse)
        shape.properties["size"] = AnimatedProperty(.vec2(Vec2(30, 50)), keyframes: [
            Keyframe(time: .zero, value: .vec2(Vec2(30, 50)), interpolationOut: .hold),
            Keyframe(time: MediaTime(seconds: 1), value: .vec2(Vec2(70, 80))),
        ])
        let vector = Layer.shape(.simple(shape, fill: .white), in: comp)
        let text = Layer.text(TextDocument(text: "W2"), in: comp)
        comp.layers = [text, vector]
        var project = Project()
        project.compositions = [comp]
        let early = RenderRequest(time: .zero)
        let late = RenderRequest(time: MediaTime(seconds: 1))
        let evaluation = Evaluator(project: project)
        let before = try #require(evaluation.plan(comp.id, early))
        let after = try #require(evaluation.plan(comp.id, late))
        #expect(before.layers[0].centerSample.bounds.width == 30)
        #expect(after.layers[0].centerSample.bounds.width == 70)
        #expect(before.layers[0].centerSample.contentKey != after.layers[0].centerSample.contentKey)
        #expect(before.layers[1].centerSample.contentKey == after.layers[1].centerSample.contentKey)

        project.compositions[0].layers[0].transform.position = .vec2(90, 30)
        let moved = try #require(Evaluator(project: project).plan(comp.id, early))
        #expect(moved.layers[0].centerSample.placedKey == before.layers[0].centerSample.placedKey)
        #expect(moved.layers[1].centerSample.contentKey == before.layers[1].centerSample.contentKey)
        #expect(moved.layers[1].centerSample.placedKey != before.layers[1].centerSample.placedKey)
    }
    @Test func textAnimatorValuesSelectorsAndSourceTextFeedTheVectorKey() throws {
        var comp = Composition()
        var title = Layer.text(TextDocument(text: "Title"), in: comp)
        let position = AnimatedProperty(.vec2(Vec2(8, 12)), keyframes: [
            Keyframe(time: .zero, value: .vec2(Vec2(8, 12)), interpolationOut: .hold),
            Keyframe(time: MediaTime(seconds: 2), value: .vec2(Vec2(20, 30))),
        ])
        guard case .text(var data) = title.source else {
            Issue.record("Expected a text layer")
            return
        }
        data.animators = [TextAnimator(properties: ["position": position])]
        title.source = .text(data)
        comp.layers = [title]
        var project = Project()
        project.compositions = [comp]
        func key(_ seconds: Double) throws -> ContentKey {
            try #require(Evaluator(project: project).plan(comp.id, RenderRequest(time: MediaTime(seconds: seconds)))?.layers.first?.centerSample.contentKey)
        }
        let first = try key(0)
        let late = try key(2)
        #expect(try key(1) == first)
        #expect(late != first)

        data.animators[0].selectors[0].properties["amount"] = .number(35)
        project.compositions[0].layers[0].source = .text(data)
        #expect(try key(0) != first)

        data.animators[0].isEnabled = false
        project.compositions[0].layers[0].source = .text(data)
        let animatedOff = try key(0)
        #expect(try key(2) == animatedOff)

        data.sourceText = AnimatedProperty(.text(TextDocument(text: "Revised")))
        project.compositions[0].layers[0].source = .text(data)
        #expect(try key(0) != animatedOff)
    }

}
