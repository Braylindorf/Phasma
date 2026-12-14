import CoreVideo
import Foundation
import PhasmaCore
import PhasmaEval
import PhasmaTestSupport
import Synchronization
import Testing
@testable import PhasmaEngine

private func seconds(_ value: Double) -> MediaTime { MediaTime(seconds: value) }

private func bgraData(_ frame: VideoFrame) throws -> Data {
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

private func hasVisiblePixels(_ data: Data) -> Bool {
    data.contains(where: { $0 != 0 })
}

@Suite struct EffectAuditionTests {
    @Test func projectForEffectCopiesDocumentFitsAt30FpsAndRejectsUnregistered() throws {
        TextEffects.registerDescriptors()
        let runs = [TextStyleRun(location: 0, length: 5, style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 64, fillColor: .white))]
        let boxDoc = TextDocument(
            text: "Hello wrapped effect preview text",
            style: TextStyle(fontName: "HelveticaNeue", fontSize: 48),
            runs: runs, justification: .left, boxSize: Vec2(320, 180)
        )
        let size = PixelSize(width: 384, height: 216)
        let (project, compID) = try TextRecipeAudition.project(forEffect: "text.entrance.baselineRise", document: boxDoc, size: size)
        let comp = try #require(project.composition(compID))
        #expect(comp.size == size)
        #expect(comp.frameRate == TextRecipeAudition.effectFrameRate)
        #expect(comp.frameRate == FrameRate(30))
        #expect(comp.duration == TextRecipeAudition.effectPreviewDuration)
        #expect(comp.layers.count == 1)
        let layer = comp.layers[0]
        #expect(layer.source.text?.sourceText.base.text == boxDoc)
        #expect(layer.source.text?.sourceText.base.text?.boxSize == Vec2(320, 180))
        #expect(layer.effects.count == 1)
        #expect(layer.effects[0].typeID == "text.entrance.baselineRise")
        #expect(project.validate().isEmpty)

        // Fitted rest bounds lie centred inside `size` with a margin.
        var plainProject = project
        plainProject.compositions[0].layers[0].effects = []
        let evaluator = Evaluator(project: plainProject)
        let localBounds = evaluator.contentBounds(of: layer.id, in: compID, at: .zero)
        let worldMatrix = evaluator.worldMatrix(of: layer.id, in: compID, at: .zero)
        let placed = worldMatrix.boundingBox(of: localBounds)
        #expect(placed.x > 0 && placed.y > 0)
        #expect(placed.x + placed.width < Double(size.width) && placed.y + placed.height < Double(size.height))
        #expect(abs((placed.x + placed.width / 2) - Double(size.width) / 2) < 1.5)
        #expect(abs((placed.y + placed.height / 2) - Double(size.height) / 2) < 1.5)

        // Rejects empty size and unregistered effect id.
        #expect(throws: PhasmaError.self) {
            _ = try TextRecipeAudition.project(forEffect: "text.entrance.baselineRise", document: TextRecipeAudition.sampleDocument, size: PixelSize(width: 0, height: 0))
        }
        #expect(throws: PhasmaError.self) {
            _ = try TextRecipeAudition.project(forEffect: "test.unregistered.effect.xyz", document: TextRecipeAudition.sampleDocument)
        }
    }

    @Test func effectFramesRenderAtUtilityQoSCacheByContentKeyAndSupport512Wide() async throws {
        let services = try EngineServices()
        let observedPriorities = Mutex<[TaskPriority?]>([])
        let audition = TextRecipeAudition(services: services) { plan in
            observedPriorities.withLock { $0.append(Task.basePriority) }
            return try await services.compositor.render(plan, sources: SourceFrames())
        }
        let docA = TextDocument(text: "Two Words", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))
        let docB = TextDocument(text: "Other Text", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))
        let size = PixelSize(width: 512, height: 288)
        let at = TextRecipeAudition.effectFrameRate.time(ofFrame: 6)

        let first = try await audition.frame(effect: "text.entrance.baselineRise", document: docA, at: at, size: size)
        #expect(first.size == size)
        #expect(first.time == at)
        #expect(audition.renderCount == 1)
        #expect(observedPriorities.withLock { $0 } == [.utility])
        #expect(hasVisiblePixels(try bgraData(first)))

        // Sub-frame time flooring to the same 30fps frame hits cache without rendering.
        let second = try await audition.frame(effect: "text.entrance.baselineRise", document: docA, at: at + MediaTime(ticks: 1000), size: size)
        #expect(audition.renderCount == 1)
        #expect(first.pixelBuffer === second.pixelBuffer)
        #expect(second.time == at)

        // Changed document misses and produces distinct pixels.
        let third = try await audition.frame(effect: "text.entrance.baselineRise", document: docB, at: at, size: size)
        #expect(audition.renderCount == 2)
        #expect(first.pixelBuffer !== third.pixelBuffer)
        #expect(try bgraData(first) != bgraData(third))
    }

    @Test func posterOfEntranceIsNeitherEmptyNorEqualToRestPoseAndCachesChoice() async throws {
        let services = try EngineServices()
        let audition = TextRecipeAudition(services: services)
        let doc = TextDocument(text: "Two words\nand a line", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))
        let size = PixelSize(width: 384, height: 216)

        // Render the settled rest pose (at 1.5s, well after Baseline Rise's 0.6s duration).
        let restFrame = try await audition.frame(effect: "text.entrance.baselineRise", document: doc, at: seconds(1.5), size: size)
        let restPixels = try bgraData(restFrame)
        #expect(hasVisiblePixels(restPixels))

        let poster = try await audition.poster(effect: "text.entrance.baselineRise", document: doc, size: size)
        let posterPixels = try bgraData(poster)
        #expect(poster.size == size)
        #expect(hasVisiblePixels(posterPixels), "poster of an entrance must not be empty")
        #expect(posterPixels != restPixels, "poster of an entrance must differ from the text at rest")

        // Second call to poster hits the cached choice and cached frame with zero renders.
        let rendersAfterFirstPoster = audition.renderCount
        let cachedPoster = try await audition.poster(effect: "text.entrance.baselineRise", document: doc, size: size)
        #expect(audition.renderCount == rendersAfterFirstPoster)
        #expect(cachedPoster.pixelBuffer === poster.pixelBuffer)
        #expect(cachedPoster.time == poster.time)

        // Asking for frame at the chosen poster time also hits the frame cache.
        let sameFrame = try await audition.frame(effect: "text.entrance.baselineRise", document: doc, at: poster.time, size: size)
        #expect(audition.renderCount == rendersAfterFirstPoster)
        #expect(sameFrame.pixelBuffer === poster.pixelBuffer)
    }

    @Test func textEffectAndPictureEffectIncludingEnergyBothProduceFrames() async throws {
        let services = try EngineServices()
        let audition = TextRecipeAudition(services: services)
        let doc = TextDocument(text: "Energy", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))
        let size = PixelSize(width: 256, height: 144)

        // 1. Built-in text effect.
        let textFrame = try await audition.frame(effect: "text.entrance.baselineRise", document: doc, at: TextRecipeAudition.effectFrameRate.time(ofFrame: 6), size: size)
        #expect(hasVisiblePixels(try bgraData(textFrame)))

        // 2. Built-in picture effect (Energy Halo).
        let haloFrame = try await audition.frame(effect: "stylize.energyHalo", document: doc, at: .zero, size: size)
        #expect(hasVisiblePixels(try bgraData(haloFrame)))
        let haloPoster = try await audition.poster(effect: "stylize.energyHalo", document: doc, size: size)
        #expect(hasVisiblePixels(try bgraData(haloPoster)))

        // 3. Energy effect (`generate.energy`): use the real descriptor if merged, or register a stand-in descriptor.
        if EffectCatalog.descriptor(for: "generate.energy") == nil {
            let input = EffectContourInput(sourceParameterID: "coreSource", lineStartParameterID: "startPoint", lineEndParameterID: "endPoint")
            EffectCatalog.register([EffectDescriptor(
                id: "generate.energy", name: "Energy", category: "Generate",
                parameters: [
                    .choice("coreSource", "Core Source", ["Text & Shape Paths", "Masks", "Line"]),
                    .vec2("startPoint", "Start Point", default: .zero, unit: .pixels),
                    .vec2("endPoint", "End Point", default: Vec2(256, 0), unit: .pixels),
                ],
                usesTime: true, contourInput: input
            )])
        }
        let (energyProject, energyCompID) = try TextRecipeAudition.project(forEffect: "generate.energy", document: doc, size: size)
        #expect(energyProject.validate().isEmpty)
        let energyPlan = try #require(Evaluator(project: energyProject).plan(energyCompID, RenderRequest(time: .zero)))
        let plannedEnergy = try #require(energyPlan.layers.first?.samples.first?.effects.first)
        #expect(plannedEnergy.typeID == "generate.energy")
        #expect(plannedEnergy.params["contours"]?.path?.isEmpty == false, "Energy preview must receive the text layer's contours")

        let energyFrame = try await audition.frame(effect: "generate.energy", document: doc, at: .zero, size: size)
        #expect(energyFrame.size == size)
        #expect(hasVisiblePixels(try bgraData(energyFrame)))
    }

    @Test func defaultBudgetHolds60FramesAt384WidePlusPostersWithoutEvicting() async throws {
        let services = try EngineServices()
        let audition = TextRecipeAudition(services: services)
        let size = PixelSize(width: 384, height: 216)

        // Default budget must be at least 32 MiB to comfortably hold 60 frames at 384×216 plus posters.
        #expect(audition.byteBudget >= 32 << 20)

        // Render 60 distinct frames at 384×216 (simulating a full 2s 30fps preview where every frame is distinct)
        // plus 10 distinct posters, verifying zero cache evictions and accurate ledger accounting.
        for i in 0..<60 {
            let doc = TextDocument(text: "Frame \(i)", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 64))
            _ = try await audition.frame(effect: "text.entrance.baselineRise", document: doc, at: seconds(1.5), size: size)
        }
        for i in 0..<10 {
            let doc = TextDocument(text: "Poster \(i)", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 64))
            _ = try await audition.frame(effect: "stylize.energyHalo", document: doc, at: .zero, size: PixelSize(width: 256, height: 144))
        }
        #expect(audition.cacheEvictionCount == 0, "Default budget should hold 60×384w frames plus posters without evicting")
        #expect(audition.bytesInUse <= audition.byteBudget)
        #expect(services.memoryCacheUsage.auditionBytes == Int64(audition.bytesInUse))
    }

    @Test func cancellingQueuedEffectFrameOrPosterThrowsAndRendersNothing() async throws {
        let services = try EngineServices()
        let firstStarted = Mailbox<Bool>()
        let releaseFirst = Mailbox<Bool>()
        let enqueued = Mailbox<Int>()
        let audition = TextRecipeAudition(services: services) { plan in
            firstStarted.send(true)
            _ = await releaseFirst.first { $0 }
            return try await services.compositor.render(plan, sources: SourceFrames())
        }
        audition.queue.setEnqueueHandler { count in enqueued.send(count) }

        let doc1 = TextDocument(text: "Hold", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))
        let doc2 = TextDocument(text: "Cancel Frame", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))
        let doc3 = TextDocument(text: "Cancel Poster", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))

        await #expect(throws: CancellationError.self) {
            _ = try await audition.frame(effect: "text.entrance.baselineRise", document: doc1, at: .zero, context: WorkContext(isCancelled: { true }))
        }
        await #expect(throws: CancellationError.self) {
            _ = try await audition.poster(effect: "text.entrance.baselineRise", document: doc1, context: WorkContext(isCancelled: { true }))
        }
        #expect(audition.renderCount == 0)

        let firstTask = Task {
            try await audition.frame(effect: "text.entrance.baselineRise", document: doc1, at: seconds(0.2))
        }
        _ = await firstStarted.first { $0 }

        let queuedFrame = Task {
            try await audition.frame(effect: "text.entrance.baselineRise", document: doc2, at: seconds(0.2))
        }
        _ = await enqueued.first { $0 >= 1 }

        let queuedPoster = Task {
            try await audition.poster(effect: "text.entrance.baselineRise", document: doc3)
        }
        _ = await enqueued.first { $0 >= 2 }

        queuedFrame.cancel()
        queuedPoster.cancel()

        await #expect(throws: CancellationError.self) { _ = try await queuedFrame.value }
        await #expect(throws: CancellationError.self) { _ = try await queuedPoster.value }

        releaseFirst.send(true)
        _ = try await firstTask.value
        #expect(audition.renderCount == 1)
    }

    @Test func purgeClearsPosterChoiceAndMemoryPressureEmptiesEffectCache() async throws {
        let services = try EngineServices()
        let audition = TextRecipeAudition(services: services)
        let doc = TextDocument(text: "Purge Me", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))

        _ = try await audition.poster(effect: "text.entrance.baselineRise", document: doc)
        #expect(audition.bytesInUse > 0)
        #expect(services.memoryCacheUsage.auditionBytes == Int64(audition.bytesInUse))

        audition.handleMemoryPressure()
        #expect(audition.bytesInUse == 0)
        #expect(services.memoryCacheUsage.auditionBytes == 0)

        let beforeRecompute = audition.renderCount
        _ = try await audition.poster(effect: "text.entrance.baselineRise", document: doc)
        #expect(audition.renderCount > beforeRecompute)
    }

    @Test func posterScoringRejectsBlankAndRestInFavorOfVisibleMotion() throws {
        let size = PixelSize(width: 32, height: 32)
        func frame(rect: Rect?) throws -> VideoFrame {
            let buffer = try PixelBuffers.make(size: size)
            PixelBuffers.draw(into: buffer) { ctx in
                ctx.clear(CGRect(x: 0, y: 0, width: size.width, height: size.height))
                if let rect {
                    ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
                    ctx.fill(CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height))
                }
            }
            return VideoFrame(pixelBuffer: buffer, time: .zero)
        }

        let blank = try frame(rect: nil)
        let rest = try frame(rect: Rect(x: 8, y: 8, width: 16, height: 16))
        let sliver = try frame(rect: Rect(x: 8, y: 24, width: 16, height: 1))
        let midMotion = try frame(rect: Rect(x: 8, y: 16, width: 16, height: 12))

        let blankMetrics = AuditionPosterScoring.metrics(blank, against: rest)
        let restMetrics = AuditionPosterScoring.metrics(rest, against: rest)
        let sliverMetrics = AuditionPosterScoring.metrics(sliver, against: rest)
        let midMetrics = AuditionPosterScoring.metrics(midMotion, against: rest)

        #expect(blankMetrics.emptyDiff == 0)
        #expect(restMetrics.restDiff == 0)
        #expect(blankMetrics.emptyDiff * blankMetrics.restDiff == 0)
        #expect(restMetrics.emptyDiff * restMetrics.restDiff == 0)
        #expect(midMetrics.emptyDiff * midMetrics.restDiff > sliverMetrics.emptyDiff * sliverMetrics.restDiff)
        #expect(sliverMetrics.emptyDiff * sliverMetrics.restDiff > 0)
    }

    @Test func interactiveRenderRunsAheadOfQueuedEffectAuditionFrames() async throws {
        let services = try EngineServices()
        let firstStarted = Mailbox<Bool>()
        let releaseAuditions = Mailbox<Bool>()
        let gateLock = Mutex(false)
        let enqueued = Mailbox<Int>()

        let audition = TextRecipeAudition(services: services) { plan in
            let shouldBlock = gateLock.withLock { blocked -> Bool in
                if !blocked { blocked = true; return true }
                return false
            }
            if shouldBlock {
                firstStarted.send(true)
                _ = await releaseAuditions.first { $0 }
            }
            return try await services.compositor.render(plan, sources: SourceFrames())
        }
        audition.queue.setEnqueueHandler { count in enqueued.send(count) }

        let audition0 = Task {
            try await audition.frame(effect: "text.entrance.baselineRise",
                                     document: TextDocument(text: "Hold 0", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72)),
                                     at: seconds(0.2))
        }
        _ = await firstStarted.first { $0 }

        let playbackStarted = Mailbox<Bool>()
        let releasePlayback = Mailbox<Bool>()
        let playbackTask = Task {
            try await services.renderGate.run(urgency: .playback) {
                playbackStarted.send(true)
                _ = await releasePlayback.first { $0 }
            }
        }
        _ = await playbackStarted.first { $0 }

        var queued: [Task<VideoFrame, any Error>] = []
        for i in 1...3 {
            let doc = TextDocument(text: "Queued \(i)", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))
            queued.append(Task { try await audition.frame(effect: "text.entrance.baselineRise", document: doc, at: seconds(0.2)) })
        }
        _ = await enqueued.first { $0 == 3 }

        let observedStarts = Mutex<Int?>(nil)
        let interactiveTask = Task {
            try await services.renderGate.run(urgency: .interactive) {
                observedStarts.withLock { $0 = audition.renderCount }
            }
        }

        releasePlayback.send(true)
        try await playbackTask.value
        try await interactiveTask.value
        #expect(observedStarts.withLock { $0 } == 1)

        releaseAuditions.send(true)
        _ = try await audition0.value
        for task in queued { _ = try await task.value }
        #expect(audition.renderCount == 4)
        #expect(audition.peakConcurrentRenders == 1)
    }
}
