// OWNER: Shell workstream (W8). Copy and paste through `PhasmaPasteboard` (layers, keyframes, effects,
// masks, whole properties, paste attributes, drag contents), autosave and recovery, and the render queue.
import AppKit
import Foundation
import Testing
import PhasmaCore
import PhasmaEngine
import PhasmaMedia
@testable import PhasmaUI

@MainActor
@Suite(.serialized) struct ClipboardTests {
    init() { PhasmaClipboard.shared = PhasmaClipboard() }

    @Test func layersCopyAndPasteAboveTheirOriginalsWithFreshIDs() throws {
        let session = try makeSession(layers: 2)
        let layers = try #require(session.composition?.layers)
        session.editComposition("Link") { comp in
            comp.updateLayer(layers[0].id) { $0.parentID = layers[1].id; $0.effects = [EffectInstance(typeID: "channel.invert")] }
        }
        session.selectLayers(layers.map(\.id))
        #expect(session.problem(for: .copy) == nil)
        session.perform(.copy)
        #expect(PhasmaPasteboard.clipboardKind(of: PhasmaClipboard.shared.pasteboard) == PhasmaPasteboard.layers)
        session.perform(.paste)
        let after = try #require(session.composition?.layers)
        #expect(after.count == 4 && session.undoName == "Paste Layers")
        let pasted = after.prefix(2)
        #expect(Set(pasted.map(\.id)).isDisjoint(with: layers.map(\.id)) && session.selection.layerIDs == Set(pasted.map(\.id)))
        // The pasted child follows the pasted parent; its effect has a new id.
        #expect(pasted.first?.parentID == pasted.last?.id && pasted.first?.effects.first?.id != layers[0].effects.first?.id)
        // Into another composition.
        session.newComposition(CompositionSettings(name: "Other", size: .hd1080, frameRate: .fps30, duration: MediaTime(seconds: 2)))
        session.perform(.paste)
        #expect(session.composition?.layers.count == 2)
    }

    @Test func cutRemovesAndPasteBringsBack() throws {
        let session = try makeSession(layers: 1)
        let layer = try #require(session.composition?.layers.first)
        session.selectLayers([layer.id])
        session.perform(.cut)
        #expect(session.composition?.layers.isEmpty == true)
        session.perform(.paste)
        #expect(session.composition?.layers.map(\.name) == ["Solid 1"])
    }

    @Test func keyframesPasteAtThePlayheadOntoOtherLayers() throws {
        let session = try makeSession(layers: 2)
        let layers = try #require(session.composition?.layers)
        let compositionID = try #require(session.activeCompositionID)
        session.editComposition("Animate") { comp in
            comp.updateLayer(layers[0].id) { layer in
                layer.transform.opacity = AnimatedProperty(.number(0), keyframes: [Keyframe(time: MediaTime(seconds: 1), value: .number(0)),
                                                                                   Keyframe(time: MediaTime(seconds: 2), value: .number(80))])
            }
            comp.shiftLayer(layers[1].id, by: MediaTime(seconds: 0.5))
        }
        let keys = try #require(session.composition?.layer(layers[0].id)?.transform.opacity.keyframes)
        var selection = Selection()
        selection.layerIDs = [layers[0].id]
        selection.keyframes = Set(keys.map { KeyframeRef(address: PropertyAddress(compositionID: compositionID, layerID: layers[0].id, path: .opacity), keyframeID: $0.id) })
        session.selection = selection
        session.perform(.copy)
        #expect(session.statusMessage == "Copied 2 keyframes.")
        session.selectLayers([layers[1].id])
        #expect(session.problem(for: .paste) == nil)
        session.goTo(MediaTime(seconds: 3))
        session.perform(.paste)
        let pasted = try #require(session.composition?.layer(layers[1].id)?.transform.opacity.keyframes)
        // Layer time = composition time − start (0.5 s).
        #expect(pasted.map(\.time) == [MediaTime(seconds: 2.5), MediaTime(seconds: 3.5)] && pasted.map(\.value) == [.number(0), .number(80)])
        #expect(session.undoName == "Paste Keyframes" && session.selection.keyframes.count == 2)
        session.deselectAll()
        #expect(session.problem(for: .paste) == "Select the layers to paste onto first.")
    }

    @Test func effectsMasksAndPropertiesPasteOntoTheSelection() throws {
        let session = try makeSession(layers: 2)
        let layers = try #require(session.composition?.layers)
        session.selectLayers([layers[0].id])
        session.applyEffect("generate.fill")
        session.perform(.copy)
        #expect(PhasmaPasteboard.clipboardKind(of: PhasmaClipboard.shared.pasteboard) == PhasmaPasteboard.effects)
        session.selectLayers([layers[1].id])
        session.perform(.paste)
        #expect(session.composition?.layer(layers[1].id)?.effects.map(\.typeID) == ["generate.fill"] && session.undoName == "Paste Effect")
        session.perform(.newMask)
        session.perform(.copy)
        session.selectLayers([layers[0].id])
        session.perform(.paste)
        #expect(session.composition?.layer(layers[0].id)?.masks.count == 1 && session.undoName == "Paste Mask")
        // Whole properties.
        session.editComposition("Rotate") { $0.updateLayer(layers[0].id) { $0.transform.rotation.base = .number(45) } }
        var selection = Selection()
        selection.layerIDs = [layers[0].id]
        selection.properties = [PropertyAddress(compositionID: try #require(session.activeCompositionID), layerID: layers[0].id, path: .rotation)]
        session.selection = selection
        session.perform(.copy)
        session.selectLayers([layers[1].id])
        session.perform(.paste)
        #expect(session.composition?.layer(layers[1].id)?.transform.rotation.base == .number(45))
    }

    @Test func pasteAttributesCopiesWhatWasChosen() throws {
        let session = try makeSession(layers: 2)
        let layers = try #require(session.composition?.layers)
        session.editComposition("Style") { comp in
            comp.updateLayer(layers[0].id) { $0.blendMode = .screen; $0.transform.opacity.base = .number(30); $0.effects = [EffectInstance(typeID: "channel.invert")] }
        }
        session.selectLayers([layers[0].id])
        session.perform(.copy)
        session.selectLayers([layers[1].id])
        #expect(session.problem(for: .pasteAttributes) == nil)
        session.pasteAttributes([.blending, .effects])
        let target = try #require(session.composition?.layer(layers[1].id))
        #expect(target.blendMode == .screen && target.effects.count == 1 && target.transform.opacity.base == .number(100))
        #expect(session.undoName == "Paste Attributes")
    }

    @Test func dragContentsRoundTrip() {
        let board = NSPasteboard(name: NSPasteboard.Name("phasma.test.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let contents = PhasmaPasteboard.Contents(assets: [UUID(), UUID()], compositions: [UUID()], effects: ["channel.invert"], presets: [UUID()],
                                                 files: [URL(fileURLWithPath: "/tmp/a.mov")])
        PhasmaPasteboard.write(contents, to: board)
        let read = PhasmaPasteboard.contents(of: board)
        #expect(read == contents && read.makesLayers && read.appliesToLayer)
    }
}

@MainActor
@Suite struct AutosaveTests {
    @Test func untitledProjectsAreSnapshottedAndRecoveredAsOneStep() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "phasma-recovery-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = try makeSession(layers: 2)
        let autosave = Autosave(session: session, recoveryDirectory: directory, isEnabled: false)
        let snapshot = try #require(try autosave.saveSnapshotIfNeeded())
        #expect(FileManager.default.fileExists(atPath: snapshot.appending(path: "project.json").path))
        let found = Autosave.recoverable(in: directory)
        #expect(found.count == 1 && found[0].savedURL == nil)
        let fresh = EditorSession(services: session.services, usesAudioDevice: false)
        try Autosave.recover(found[0], into: fresh)
        #expect(fresh.project == session.project && fresh.hasUnsavedChanges && fresh.undoName == "Recover Autosave")
        #expect(Autosave.recoverable(in: directory).isEmpty) // an untitled snapshot is used up
    }

    @Test func autosaveWaitsForAnEditAndStopsAfterWriting() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try makeSession(layers: 1)
        let package = root.appending(path: "Title.phasma")
        try session.save(to: package)
        let autosave = Autosave(session: session, recoveryDirectory: root)
        defer { autosave.stop() }
        autosave.start()
        #expect(autosave.timer == nil)
        session.newNullObject()
        let timer = try #require(autosave.timer)
        session.newNullObject()
        #expect(timer === autosave.timer)
        timer.fire()
        #expect(autosave.timer == nil && autosave.lastSnapshot != nil)
        #expect(try ProjectFile.readAutosave(in: package) == session.project)
        session.newNullObject()
        #expect(autosave.timer != nil)
        try session.save(to: package)
        autosave.discardSnapshots()
        #expect(autosave.timer == nil)
        autosave.stop()
        session.newNullObject()
        #expect(autosave.timer == nil)
    }

    @Test func recoveringASavedProjectResolvesMediaAgainstTheOriginalPackage() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try makeSession(layers: 1)
        let package = root.appending(path: "Title.phasma", directoryHint: .isDirectory)
        try session.save(to: package)
        var still = MediaAsset(name: "Background", url: root.appending(path: "sky.png"), kind: .image, info: MediaInfo(duration: .zero))
        still.proxyURL = package.appending(path: "Proxies/sky.png")
        session.edit("Import") { $0.assets.append(still) }
        let snapshot = try Autosave(session: session).saveSnapshot()
        let item = RecoverableProject(snapshotURL: snapshot, savedURL: package, name: "Title", date: Date())
        let fresh = EditorSession(services: session.services, usesAudioDevice: false)
        try Autosave.recover(item, into: fresh)
        #expect(fresh.project.assets.last?.url.path == still.url.path)
        #expect(fresh.project.assets.last?.proxyURL?.path == still.proxyURL?.path)
        fresh.undo()
        #expect(fresh.project.assets.isEmpty)
    }

    @Test func savedProjectsKeepTheirSaveAndOfferTheNewerSnapshot() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "phasma-autosave-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let session = try makeSession(layers: 1)
        let url = directory.appending(path: "Job.phasma")
        let recovery = directory.appending(path: "Recovery")
        try session.save(to: url)
        let saved = session.project
        #expect(try Autosave(session: session, recoveryDirectory: recovery, isEnabled: false).saveSnapshotIfNeeded() == nil) // nothing unsaved
        session.newNullObject()
        // Make the snapshot measurably newer than the save.
        Thread.sleep(forTimeInterval: 0.01)
        let autosave = Autosave(session: session, recoveryDirectory: recovery, isEnabled: false)
        try autosave.saveSnapshot()
        #expect(try ProjectFile.read(from: url) == saved) // the manual save is untouched
        let found = Autosave.recoverable(in: recovery, savedProjects: [url])
        #expect(found.count == 1 && found[0].savedURL == url)
        let reopened = EditorSession(services: session.services, usesAudioDevice: false)
        try Autosave.recover(found[0], into: reopened)
        #expect(reopened.project == session.project && reopened.fileURL == url)
        reopened.undo()
        #expect(reopened.project == saved)
        autosave.discardSnapshots()
        #expect(Autosave.recoverable(in: recovery, savedProjects: [url]).isEmpty)
    }
}

@MainActor
@Suite struct RenderQueueTests {
    /// The interface runs on the engine's queue: frozen jobs with explicit ranges, re-frozen in place
    /// when changed, duplicated beside themselves, checked in and out, rendered in order, and reported
    /// in the status bar.
    @Test func jobsQueueRenderAndReport() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "phasma-queue-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let session = try makeSession(layers: 1)
        let queue = session.extras.renderQueue
        #expect(queue.renderProblem == "Add a composition to the queue first (⌘M).")
        let id = try #require(session.activeCompositionID)
        let range = TimeRange(start: .zero, duration: MediaTime(seconds: 0.2))
        let first = try #require(session.addToRenderQueue(id, range: .custom(range), to: directory.appending(path: "a.mp4")))
        let second = try #require(session.addToRenderQueue(id, range: .custom(range), to: URL(fileURLWithPath: "/nonexistent/b.mp4")))
        #expect(queue.jobs.first?.range == range && queue.jobs.first?.state == .queued)
        let copy = try #require(session.duplicateRenderJob(first))
        #expect(queue.jobs.count == 3 && queue.jobs[1].id == copy && queue.jobs[1].destination.lastPathComponent == "a 2.mp4")
        // Changing a queued job keeps its place; a new format changes the file's extension.
        let still = try #require(session.updateRenderJob(copy, settings: RenderSettings(destination: .still(.png8))))
        #expect(queue.jobs[1].id == still && queue.jobs[1].destination.lastPathComponent == "a 2.png")
        #expect(queue.jobs[1].settings.summary(compositionSize: .hd1080, frameRate: .fps30) == "PNG 8-bit still, 1920 × 1080")
        queue.move(second, to: 0)
        #expect(queue.jobs.first?.id == second)
        queue.setQueued(still, false)
        #expect(queue.jobs.first { $0.id == still }?.state == .cancelled && queue.jobs.first { $0.id == still }?.state.title == "Not queued")
        queue.render()
        await queue.waitUntilIdle()
        #expect(queue.jobs.first { $0.id == second }?.state == .failed)
        let done = try #require(queue.jobs.first { $0.id == first })
        #expect(done.state == .completed && done.progress == 1 && FileManager.default.fileExists(atPath: done.destination.path))
        #expect(queue.jobs.first { $0.id == still }?.state == .cancelled)
        // The status bar says what finished (after the observation hop).
        for _ in 0..<200 where session.statusMessage?.hasPrefix("Rendered") != true { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.statusMessage == "Rendered “a.mp4”.")
        queue.remove(second)
        #expect(queue.jobs.count == 2)
    }
}
