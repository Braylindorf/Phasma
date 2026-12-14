import Foundation
import Testing
@testable import PhasmaCore

private func t(_ seconds: Double) -> MediaTime { MediaTime(seconds: seconds) }

struct CoreDocumentTests {
    @Test func uuidContentKeysPreserveBothLittleEndianWords() throws {
        let id = try #require(UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFF"))
        var actual = ContentHasher()
        actual.combine(id)
        var expected = ContentHasher()
        expected.combine(0x7766_5544_3322_1100 as UInt64)
        expected.combine(0xFFEE_DDCC_BBAA_9988 as UInt64)
        #expect(actual.finalize() == expected.finalize())
    }

    @Test func precomposeRetainsSampledClockAndLinks() throws {
        var project = Project()
        var comp = Composition(size: PixelSize(width: 200, height: 100))
        var parent = Layer.null(in: comp)
        let separator = Layer.solid(color: .black, in: comp)
        var child = Layer.solid(color: .white, in: comp)
        child.parentID = parent.id
        child.startTime = t(0.5)
        child.transform.position.setAnimated(true, at: .zero)
        child.transform.position.setValue(.vec2(Vec2(7, 5)), at: t(3))
        parent.transform.rotation.setAnimated(true, at: .zero)
        parent.transform.rotation.setValue(.number(30), at: t(6))
        comp.layers = [child, separator, parent]
        project.compositions = [comp]
        let idResult = project.precompose([child.id, parent.id], in: comp.id, name: "Precomp", movingAttributes: true)
        let id = try #require(idResult)
        let inner = try #require(project.composition(id))
        let outer = try #require(project.composition(comp.id))
        let replacement = try #require(outer.layers.first)
        #expect(inner.layers.map(\.id) == [child.id, parent.id])
        #expect(outer.layers.map(\.source.compositionID) == [id, nil])
        for frame in 0..<comp.frameCount {
            let time = comp.frameRate.time(ofFrame: frame)
            let sourceTime = replacement.sourceTime(at: time)
            #expect(sourceTime == time)
            let before = comp.worldMatrix(of: child.id, at: time)
            let after = outer.worldMatrix(of: replacement.id, at: time) * inner.worldMatrix(of: child.id, at: sourceTime)
            for col in 0..<4 {
                for row in 0..<4 { #expect(abs(before.simd[col][row] - after.simd[col][row]) < 1e-9) }
            }
        }
        #expect(!project.validate().contains { $0.severity == .error })

        project.compositions = [comp]
        let leftIDResult = project.precompose([child.id], in: comp.id, name: "Left outside", movingAttributes: false)
        let leftID = try #require(leftIDResult)
        let leftOutside = try #require(project.composition(comp.id)?.layer(child.id))
        let movedSource = try #require(project.composition(leftID)?.layers.first)
        #expect(leftOutside.transform == child.transform && leftOutside.parentID == parent.id)
        #expect(movedSource.source == child.source)
        #expect(movedSource.sourceTime(at: t(2)) == child.sourceTime(at: t(2)))
        #expect(leftOutside.timeRemap.value(at: leftOutside.layerTime(at: t(2))) == .number(2))
        #expect(!project.validate().contains { $0.severity == .error })
    }

    @Test func contentsPresetsAndProjectBinEdits() throws {
        var project = Project()
        let folder = ProjectFolder(name: "Bin")
        project.folders = [folder]
        let asset = MediaAsset(name: "A", url: URL(fileURLWithPath: "/tmp/A.mov"), kind: .video, info: MediaInfo(duration: t(8)))
        project.assets = [asset]
        var comp = Composition()
        comp.folderID = folder.id
        let footage = Layer.footage(asset, in: comp)
        let shape = Layer.shape(ShapeLayerData(), in: comp)
        let text = Layer.text(TextDocument(text: "Title"), in: comp)
        comp.layers = [footage, shape, text]

        let fill = ShapeItem(type: .fill)
        let group = ShapeItem(type: .group)
        comp.insertShapeItem(group, into: [], at: nil, layer: shape.id)
        comp.insertShapeItem(fill, into: [group.id], at: 0, layer: shape.id)
        #expect(comp.layer(shape.id)?.source.shape?.contents.first?.items.first?.id == fill.id)
        comp.removeShapeItems([fill.id], layer: shape.id)
        #expect(comp.layer(shape.id)?.source.shape?.contents.first?.items.isEmpty == true)
        let animator = TextAnimator(properties: ["opacity": .number(20)])
        comp.addTextAnimator(animator, to: text.id)
        #expect(comp.layer(text.id)?.source.text?.animators.first?.id == animator.id)
        comp.setMatte(TrackMatte(layerID: text.id), of: shape.id)
        #expect(comp.layer(text.id)?.switches.isVisible == false)
        comp.setMatte(TrackMatte(layerID: shape.id), of: text.id)
        #expect(comp.layer(text.id)?.matte == nil)

        let mask = Mask(path: .empty)
        let first = EffectInstance(typeID: "sample.first")
        let last = EffectInstance(typeID: "sample.last")
        comp.addMask(mask, to: shape.id)
        comp.addEffect(first, to: shape.id)
        comp.addEffect(last, to: shape.id, at: 0)
        comp.moveEffect(first.id, to: 0, in: shape.id)
        #expect(comp.layer(shape.id)?.effects.map(\.id) == [first.id, last.id])
        comp.removeMasks([mask.id], from: shape.id)
        comp.removeEffects([first.id], from: shape.id)
        let k = Keyframe(time: t(1), value: .number(52))
        let preset = AnimationPreset(name: "Fade", properties: [.opacity: AnimatedProperty(.number(100), keyframes: [k])],
                                     effects: [first], masks: [mask], shapeItems: [fill])
        let decoded = try JSONDecoder().decode(AnimationPreset.self, from: JSONEncoder().encode(preset))
        decoded.apply(to: shape.id, in: &comp, at: t(2))
        #expect(decoded == preset)
        #expect(comp.layer(shape.id)?.effects.map(\.typeID) == [last.typeID, first.typeID])
        #expect(comp.layer(shape.id)?.masks.first?.id != mask.id)
        #expect(comp.property(.opacity, of: shape.id)?.keyframes.first?.time == t(3))
        #expect(comp.property(.opacity, of: shape.id)?.keyframes.first?.id != k.id)
        comp.setThreeD(true, of: [shape.id])
        #expect(comp.property(.scale, of: shape.id)?.base == .vec3(Vec3(100, 100, 100)))
        comp.setThreeD(false, of: [shape.id])
        #expect(comp.property(.scale, of: shape.id)?.base == .vec2(Vec2(100, 100)))

        project.compositions = [comp]
        let duplicateResult = project.duplicateComposition(comp.id)
        let duplicate = try #require(duplicateResult)
        #expect(project.usages(ofAsset: asset.id).map(\.compositionID) == [comp.id, duplicate])
        #expect(project.composition(duplicate)?.layers[1].matte?.layerID == project.composition(duplicate)?.layers[2].id)
        #expect(project.composition(duplicate)?.layers[1].transform.opacity.keyframes.first?.id != comp.layers[1].transform.opacity.keyframes.first?.id)
        var replacement = asset
        replacement.id = UUID()
        replacement.name = "B"
        project.replaceFootage(asset.id, with: replacement)
        #expect(project.asset(asset.id)?.name == "B")
        project.removeItems([folder.id, duplicate, asset.id])
        #expect(project.composition(comp.id)?.folderID == nil)
        #expect(project.usages(ofAsset: asset.id).map(\.layerID) == [footage.id])
        #expect(!project.validate().contains { $0.severity == .error })
    }

    @Test func damagedDocumentsAreRepairedWithoutTouchingOriginal() {
        var project = Project()
        var comp = Composition()
        var a = Layer.null(in: comp), b = Layer.null(in: comp)
        a.stretch = .infinity
        a.inPoint = t(2)
        a.outPoint = t(1)
        a.parentID = b.id
        b.parentID = a.id
        b.matte = TrackMatte(layerID: UUID())
        let shared = UUID()
        a.transform.opacity.keyframes = [
            Keyframe(id: shared, time: t(3), value: .number(40)),
            Keyframe(id: shared, time: t(1), value: .number(.nan)),
        ]
        a.transform.opacity.base = .number(.infinity)
        a.transform.rotation.keyframes = [Keyframe(id: shared, time: t(1), value: .number(90))]
        comp.layers = [a, b, Layer.precomp(comp, in: comp)]
        comp.duration = .zero
        comp.frameRate.denominator = 0
        project.compositions = [comp]
        #expect(project.validate().filter { $0.severity == .error }.count >= 6)
        let repair = project.repaired()
        #expect(!repair.project.validate().contains { $0.severity == .error })
        #expect(!repair.fixes.isEmpty)
        #expect(repair.project.compositions[0].layers[0].transform.opacity.keyframes.map(\.time) == [t(1), t(3)])
        #expect(repair.project.compositions[0].layers[0].transform.opacity.value(at: t(1)) == .number(0))
        #expect(repair.project.repaired().fixes.isEmpty)
        #expect(project.compositions[0].layers[0].stretch == .infinity)
    }

    @Test func futureSourcesEffectsAndShapeKindsSurviveRoundTrip() throws {
        let json = """
        {"compositions":[{"layers":[
          {"source":{"futureSource":{"value":17}},"blendMode":"futureMode"},
          {"source":{"shape":{"_0":{"contents":[
             {"name":"New generator","type":"futureGenerator","properties":{"amount":{"base":{"futureValue":{}}}},"items":[],"kernel":{"width":2}}
          ]}}},"effects":[{"typeID":"future.effect","params":{"some":{"base":{"futureValue":{}}}},"platform":{"version":4}}]}
        ]}]}
        """
        let project = try JSONDecoder().decode(Project.self, from: Data(json.utf8))
        #expect(project.compositions[0].layers.count == 2)
        #expect(project.compositions[0].layers[0].source == .null)
        #expect(project.compositions[0].layers[0].blendMode == .normal)
        #expect(project.compositions[0].layers[1].source.shape?.contents.first?.unrecognizedTypeID == "futureGenerator")
        let exported = try JSONEncoder().encode(project)
        let text = String(decoding: exported, as: UTF8.self)
        for field in ["futureSource", "futureMode", "futureGenerator", "future.effect", "futureValue", "platform", "kernel"] {
            #expect(text.contains(field))
        }
        #expect(try JSONDecoder().decode(Project.self, from: exported) == project)
    }
}
