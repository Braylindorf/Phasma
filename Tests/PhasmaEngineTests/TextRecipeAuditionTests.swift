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

private func rangeFadeRecipe(id: String = "test.rangeFade", version: Int = 1) -> TextRecipe {
    var selector = TextRangeSelector(shape: .rampUp)
    selector.properties["offset"] = AnimatedProperty(.number(-100), keyframes: [
        Keyframe(time: .zero, value: .number(-100)),
        Keyframe(time: seconds(1), value: .number(100)),
    ])
    let animator = TextAnimator(name: "Fade", selectors: [selector], properties: ["opacity": .number(0)])
    return TextRecipe(id: id, version: version, name: "Range Fade", familyID: "entrance",
                      brief: "Test recipe.", animators: [animator], previewDuration: seconds(2), posterPhase: 0.25)
}

@Suite struct TextRecipeAuditionTests {
    @Test func projectCopiesDocumentKeepsBoxFitsWithMarginAndValidates() throws {
        let recipe = try #require(TextRecipeCatalog.all.first)
        let runs = [TextStyleRun(location: 0, length: 5, style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 64, fillColor: .white))]
        let boxDoc = TextDocument(
            text: "Hello wrapped audition preview text",
            style: TextStyle(fontName: "HelveticaNeue", fontSize: 48),
            runs: runs, justification: .left, boxSize: Vec2(320, 180)
        )
        let size = TextRecipeAudition.defaultSize
        let (project, compID) = try TextRecipeAudition.project(for: recipe, document: boxDoc, size: size)
        let comp = try #require(project.composition(compID))
        #expect(comp.size == size)
        #expect(comp.frameRate == TextRecipeAudition.frameRate)
        #expect(comp.duration == recipe.previewDuration)
        #expect(comp.layers.count == 1)
        let layer = comp.layers[0]
        let textData = try #require(layer.source.text)
        #expect(textData.sourceText.base.text == boxDoc)
        #expect(textData.sourceText.base.text?.boxSize == Vec2(320, 180))
        #expect(textData.animators.count == recipe.animators.count)
        #expect(project.validate().isEmpty)

        // Check that the fitted bounds of the plain document lie centred inside `size` with a margin.
        var plainProject = project
        if case .text(var data) = plainProject.compositions[0].layers[0].source {
            data.animators = []
            plainProject.compositions[0].layers[0].source = .text(data)
        }
        let evaluator = Evaluator(project: plainProject)
        let localBounds = evaluator.contentBounds(of: layer.id, in: compID, at: .zero)
        let worldMatrix = evaluator.worldMatrix(of: layer.id, in: compID, at: .zero)
        let placed = worldMatrix.boundingBox(of: localBounds)
        #expect(placed.x > 0 && placed.y > 0)
        #expect(placed.x + placed.width < Double(size.width) && placed.y + placed.height < Double(size.height))
        #expect(abs((placed.x + placed.width / 2) - Double(size.width) / 2) < 1.5)
        #expect(abs((placed.y + placed.height / 2) - Double(size.height) / 2) < 1.5)

        // Rejects empty size.
        #expect(throws: PhasmaError.self) {
            _ = try TextRecipeAudition.project(for: recipe, document: TextRecipeAudition.sampleDocument, size: PixelSize(width: 0, height: 0))
        }
    }

    @Test func sameRequestRendersOnceAndChangedDocumentMisses() async throws {
        let services = try EngineServices()
        let observedBasePriorities = Mutex<[TaskPriority?]>([])
        let audition = TextRecipeAudition(services: services) { plan in
            observedBasePriorities.withLock { $0.append(Task.basePriority) }
            return try await services.compositor.render(plan, sources: SourceFrames())
        }
        let recipe = rangeFadeRecipe()
        let docA = TextDocument(text: "Alpha", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))
        let docB = TextDocument(text: "Beta", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))
        let at = TextRecipeAudition.frameRate.time(ofFrame: 5)

        let first = try await audition.frame(recipe, document: docA, at: at)
        #expect(first.size == TextRecipeAudition.defaultSize)
        #expect(first.time == at)
        #expect(audition.renderCount == 1)
        #expect(observedBasePriorities.withLock { $0 } == [.utility])

        // Same request (even with sub-frame time flooring to the same preview frame) hits cache without rendering.
        let second = try await audition.frame(recipe, document: docA, at: at + MediaTime(ticks: 1000))
        #expect(audition.renderCount == 1)
        #expect(first.pixelBuffer === second.pixelBuffer)
        #expect(second.time == at)

        // Changed document misses and renders a distinct picture.
        let third = try await audition.frame(recipe, document: docB, at: at)
        #expect(audition.renderCount == 2)
        #expect(first.pixelBuffer !== third.pixelBuffer)
        #expect(try bgraData(first) != bgraData(third))

        // Poster snaps to posterPhase cleanly.
        let poster = try await audition.poster(recipe, document: docA)
        #expect(poster.size == TextRecipeAudition.defaultSize)
    }

    @Test func cancellingQueuedRequestThrowsAndRendersNothing() async throws {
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

        let recipe = rangeFadeRecipe()
        let doc1 = TextDocument(text: "One", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))
        let doc2 = TextDocument(text: "Two", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))
        let doc3 = TextDocument(text: "Three", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))

        // Already-cancelled WorkContext throws immediately without rendering.
        await #expect(throws: CancellationError.self) {
            _ = try await audition.frame(recipe, document: doc1, at: .zero, context: WorkContext(isCancelled: { true }))
        }
        #expect(audition.renderCount == 0)

        // Start a first render and block it so subsequent requests queue behind it.
        let firstTask = Task {
            try await audition.frame(recipe, document: doc1, at: .zero)
        }
        _ = await firstStarted.first { $0 }
        #expect(audition.renderCount == 1)

        // Queue a task-cancelled request and a WorkContext-cancelled request.
        let queuedTask = Task {
            try await audition.frame(recipe, document: doc2, at: .zero)
        }
        _ = await enqueued.first { $0 >= 1 }

        let contextFlag = Mutex(false)
        let queuedContextTask = Task {
            try await audition.frame(recipe, document: doc3, at: .zero,
                                     context: WorkContext(isCancelled: { contextFlag.withLock { $0 } }))
        }
        _ = await enqueued.first { $0 >= 2 }

        // Cancel both while queued.
        queuedTask.cancel()
        contextFlag.withLock { $0 = true }

        // Task-cancelled queued request throws immediately without waiting for the first render.
        await #expect(throws: CancellationError.self) {
            _ = try await queuedTask.value
        }

        // Release the first render: neither cancelled request may render.
        releaseFirst.send(true)
        _ = try await firstTask.value
        await #expect(throws: CancellationError.self) {
            _ = try await queuedContextTask.value
        }
        #expect(audition.renderCount == 1)
    }

    @Test func interactiveRenderIsNeverDelayedByMoreThanOneAuditionFrame() async throws {
        let services = try EngineServices()
        let firstAuditionStarted = Mailbox<Bool>()
        let releaseAuditions = Mailbox<Bool>()
        let gateLock = Mutex(false)
        let enqueued = Mailbox<Int>()

        let audition = TextRecipeAudition(services: services) { plan in
            let shouldBlock = gateLock.withLock { blocked -> Bool in
                if !blocked { blocked = true; return true }
                return false
            }
            if shouldBlock {
                firstAuditionStarted.send(true)
                _ = await releaseAuditions.first { $0 }
            }
            return try await services.compositor.render(plan, sources: SourceFrames())
        }
        audition.queue.setEnqueueHandler { count in enqueued.send(count) }

        let recipe = rangeFadeRecipe()
        let firstDoc = TextDocument(text: "Hold 0", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))

        // 1. Put one audition render in flight inside services.renderGate.
        let audition0 = Task { try await audition.frame(recipe, document: firstDoc, at: .zero) }
        _ = await firstAuditionStarted.first { $0 }

        // With 1 audition frame holding 1 of RenderGate's 2 slots, an interactive render enters
        // immediately without waiting for even that 1 audition frame to finish.
        let completedWhenImmediateInteractiveRan = try await services.renderGate.run(urgency: .interactive) {
            audition.completedRenderCount
        }
        #expect(completedWhenImmediateInteractiveRan == 0)

        // 2. Now occupy the second RenderGate slot with a playback render so the gate is full (2/2),
        // queue 4 more audition frames, then submit an interactive render.
        let playbackStarted = Mailbox<Bool>()
        let releasePlayback = Mailbox<Bool>()
        let playbackTask = Task {
            try await services.renderGate.run(urgency: .playback) {
                playbackStarted.send(true)
                _ = await releasePlayback.first { $0 }
            }
        }
        _ = await playbackStarted.first { $0 }

        var queuedAuditions: [Task<VideoFrame, any Error>] = []
        for i in 1...4 {
            let doc = TextDocument(text: "Queued \(i)", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))
            queuedAuditions.append(Task { try await audition.frame(recipe, document: doc, at: .zero) })
        }
        _ = await enqueued.first { $0 == 4 }

        // Submit interactive render while gate is full and 4 audition frames are queued.
        let interactiveObservedAuditionStarts = Mutex<Int?>(nil)
        let interactiveTask = Task {
            try await services.renderGate.run(urgency: .interactive) {
                interactiveObservedAuditionStarts.withLock { $0 = audition.renderCount }
            }
        }

        // Release playback so a RenderGate slot opens: the interactive render MUST take it
        // ahead of all 4 queued audition renders (at most 1 audition render has ever started).
        releasePlayback.send(true)
        try await playbackTask.value
        try await interactiveTask.value
        #expect(interactiveObservedAuditionStarts.withLock { $0 } == 1,
                "Interactive render must run ahead of queued audition frames; at most the 1 in-flight audition frame may have started.")

        // Release the blocked audition frame so the 4 queued audition frames drain cleanly.
        releaseAuditions.send(true)
        _ = try await audition0.value
        for task in queuedAuditions { _ = try await task.value }
        #expect(audition.renderCount == 5)
        #expect(audition.peakConcurrentRenders == 1)
    }

    @Test func budgetEvictsPurgeEmptiesMemoryPressureDropsAndLedgerTracksBytes() async throws {
        let services = try EngineServices()
        let recipe = rangeFadeRecipe()
        let doc1 = TextDocument(text: "First", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))
        let doc2 = TextDocument(text: "Second", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))
        let doc3 = TextDocument(text: "Third", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 72))

        do {
            let service = TextRecipeAudition(services: services)

            // Idle: 0 bytes before any request.
            #expect(service.bytesInUse == 0)
            #expect(services.cacheLedger.auditionBytes == 0)
            #expect(services.memoryCacheUsage.auditionBytes == 0)

            _ = try await service.frame(recipe, document: doc1, at: .zero)
            let oneFrameBytes = service.bytesInUse
            #expect(oneFrameBytes > 0)
            #expect(services.cacheLedger.auditionBytes == Int64(oneFrameBytes))
            #expect(services.memoryCacheUsage.auditionBytes == Int64(oneFrameBytes))
            #expect(services.memoryCacheUsage.totalBytes >= Int64(oneFrameBytes))

            _ = try await service.frame(recipe, document: doc2, at: .zero)
            #expect(service.bytesInUse == oneFrameBytes * 2)

            // Lowering byteBudget to hold only one frame evicts the least recently used (doc1).
            service.byteBudget = oneFrameBytes
            #expect(service.bytesInUse <= oneFrameBytes)
            #expect(service.cacheEvictionCount >= 1)
            #expect(services.memoryCacheUsage.auditionBytes == Int64(service.bytesInUse))

            // doc2 is still cached (hit); doc3 evicts doc2.
            let beforeHit = service.renderCount
            _ = try await service.frame(recipe, document: doc2, at: .zero)
            #expect(service.renderCount == beforeHit)
            _ = try await service.frame(recipe, document: doc3, at: .zero)
            #expect(service.renderCount == beforeHit + 1)
            #expect(service.bytesInUse <= oneFrameBytes)

            // Memory pressure empties the cache.
            service.handleMemoryPressure()
            #expect(service.bytesInUse == 0)
            #expect(services.memoryCacheUsage.auditionBytes == 0)

            // Re-populate then purge.
            _ = try await service.frame(recipe, document: doc1, at: .zero)
            #expect(service.bytesInUse == oneFrameBytes)
            service.purge()
            #expect(service.bytesInUse == 0)
            #expect(services.cacheLedger.auditionBytes == 0)

            // Re-populate before leaving scope to verify deinit detaches from ledger.
            _ = try await service.frame(recipe, document: doc1, at: .zero)
            #expect(services.cacheLedger.auditionBytes == Int64(oneFrameBytes))
        }
        #expect(services.cacheLedger.auditionBytes == 0)
    }

    @Test func auditionLeavesOpenProjectAndPreviewEngineUntouched() async throws {
        let services = try EngineServices()
        var (project, compID) = movingSquareProject()
        project.compositions[0].workArea = .zero
        let preview = PreviewEngine(services: services, usesAudioDevice: false)
        let frames = Mailbox<PreviewFrame>()
        let obs = preview.observeFrames { frames.send($0) }
        defer { obs.cancel() }
        preview.setProject(project, compositionID: compID)
        _ = await frames.first { !$0.isDraft }
        let targetTime = FrameRate.fps30.time(ofFrame: 12)
        preview.seek(to: targetTime)
        _ = await frames.first { $0.time == targetTime }
        #expect(await preview.waitUntilQuiescent(timeout: .seconds(3)))

        let projectBefore = preview.evaluator.project
        let timeBefore = preview.currentTime
        let cacheBytesBefore = preview.cacheUsageBytes
        let cacheStatesBefore = preview.cacheStates(in: 0..<60)
        let statusBefore = preview.currentStatus

        let audition = TextRecipeAudition(services: services)
        let recipe = try #require(TextRecipeCatalog.all.first)
        _ = try await audition.poster(recipe, document: TextRecipeAudition.sampleDocument)
        _ = try await audition.frame(recipe, document: TextRecipeAudition.sampleDocument, at: seconds(0.5))

        #expect(preview.evaluator.project == projectBefore)
        #expect(preview.currentTime == timeBefore)
        #expect(preview.cacheUsageBytes == cacheBytesBefore)
        #expect(preview.cacheStates(in: 0..<60) == cacheStatesBefore)
        #expect(preview.currentStatus == statusBefore)
        #expect(services.memoryCacheUsage.previewBytes == cacheBytesBefore)
        #expect(services.memoryCacheUsage.auditionBytes == Int64(audition.bytesInUse))
    }
}
