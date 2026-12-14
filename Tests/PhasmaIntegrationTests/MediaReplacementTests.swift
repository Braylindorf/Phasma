import Foundation
import PhasmaCore
import PhasmaTestSupport
import Testing
@testable import PhasmaEngine

@Suite struct MediaReplacementTests {
    @Test func replacesHiddenMatteAndDisplacementInputWithoutDiscardingAnUnrelatedFrame() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let size = PixelSize(width: 160, height: 90)
        let source = try TestMedia.makeStill(in: directory, name: "input", size: size, color: .black)
        let services = try EngineServices()
        let asset = try await services.media.importAsset(at: source)
        let rate = FrameRate.fps30
        var comp = Composition(name: "Media Dependencies", size: size, duration: rate.time(ofFrame: 5))
        var input = Layer.footage(asset, in: comp)
        input.switches.isVisible = false
        let red = RGBAColor(red: 1, green: 0, blue: 0)
        var matteReader = Layer.solid(name: "Luma matte", color: red, in: comp)
        matteReader.matte = TrackMatte(layerID: input.id, channel: .luma)
        matteReader.outPoint = rate.time(ofFrame: 2)

        var displaced = Layer.solid(name: "Displaced tile", color: .white, size: PixelSize(width: 17, height: 12), in: comp)
        displaced.effects = [try ReferenceComposition.effect("distort.displacementMap", ["map": .layer(input.id)])]
        displaced.outPoint = rate.time(ofFrame: 2)
        comp.layers = [input, displaced, matteReader, .solid(name: "Constant background", color: .black, in: comp)]
        comp.workArea = .zero
        var project = Project()
        project.assets = [asset]
        project.compositions = [comp]

        let preview = PreviewEngine(services: services, usesAudioDevice: false)
        preview.setProject(project, compositionID: comp.id)
        let affected = [MediaTime.zero, rate.time(ofFrame: 1)]
        let unaffected = rate.time(ofFrame: 3)
        let oldPlan = try #require(services.mediaPlanning(for: project).evaluator(for: project)
            .plan(comp.id, RenderRequest(time: .zero)))
        var old: [Data] = []
        for time in affected { old.append(try await pictureBytes(preview.frame(at: time))) }
        let unaffectedBefore = try await preview.frame(at: unaffected)

        let (pictures, output) = AsyncStream<PreviewFrame>.makeStream()
        let observer = preview.observeFrames { output.yield($0) }
        defer { withExtendedLifetime(observer) {} }
        var delivered = pictures.makeAsyncIterator()
        preview.seek(to: affected[1])
        let priorFrame = try #require(await delivered.next())
        #expect(priorFrame.time == affected[1])
        await preview.mediaWatch.waitUntilConfigured()

        let replacement = try TestMedia.makeStill(in: directory, name: "replacement", size: size, color: .white)
        _ = try FileManager.default.replaceItemAt(source, withItemAt: replacement)
        let changedFrame = try #require(await delivered.next())
        #expect(changedFrame.time == affected[1])
        #expect(preview.currentStatus.diagnostics.contains { $0.message.contains("changed on disk") })

        let fresh = PreviewEngine(services: try EngineServices(), usesAudioDevice: false)
        fresh.cacheBudgetBytes = 0
        fresh.setProject(project, compositionID: comp.id)
        for (index, time) in affected.enumerated() {
            let result = try await preview.frame(at: time)
            let expected = try await fresh.frame(at: time)
            #expect(try pictureBytes(result) != old[index])
            #expect(try pictureBytes(result) == pictureBytes(expected))
        }
        let unaffectedAfter = try await preview.frame(at: unaffected)
        #expect(unaffectedBefore.pixelBuffer === unaffectedAfter.pixelBuffer)

        let newPlan = try #require(services.mediaPlanning(for: project).evaluator(for: project)
            .plan(comp.id, RenderRequest(time: .zero)))
        #expect(oldPlan.key != newPlan.key)
        let oldDisplacement = try #require(oldPlan.layers.first { $0.layerID == displaced.id })
        let newDisplacement = try #require(newPlan.layers.first { $0.layerID == displaced.id })
        #expect(oldDisplacement.samples.first?.contentKey != newDisplacement.samples.first?.contentKey)
    }
}
