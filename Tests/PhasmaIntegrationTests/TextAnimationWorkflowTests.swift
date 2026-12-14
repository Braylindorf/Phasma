// OWNER: lead. Round 5's acceptance scene, through the session's own commands and the real engine: a
// two-line title takes a clipped rise and a separately timed exit from the library; the copy, the type
// size and the layer's length change and the animation still lands; the timing is converted to keys
// without changing the picture; a glowing contour is added; the project is saved, reopened and exported
// with alpha. Set PHASMA_PICTURE_DIR to write the frames it checks as PNGs.
import AppKit
import Foundation
import Testing
import PhasmaCore
import PhasmaEngine
import PhasmaMedia
import PhasmaTestSupport
import PhasmaUI

@MainActor
@Suite struct TextAnimationWorkflow {
    private let rate = FrameRate.fps30

    /// How many pixels have any ink, and how many of those lie outside `box` (grown by `margin`).
    private func ink(_ frame: VideoFrame, outside box: (x: ClosedRange<Int>, y: ClosedRange<Int>)? = nil) throws -> (total: Int, outside: Int) {
        let buffer = try ContractSupport.bgra(frame)
        var total = 0, outside = 0
        for y in 0..<frame.size.height {
            for x in 0..<frame.size.width {
                guard let p = PixelBuffers.pixel(in: buffer, x: x, y: y), p.a > 8 else { continue }
                total += 1
                if let box, !(box.x.contains(x) && box.y.contains(y)) { outside += 1 }
            }
        }
        return (total, outside)
    }

    private func bounds(_ frame: VideoFrame) throws -> (x: ClosedRange<Int>, y: ClosedRange<Int>)? {
        let buffer = try ContractSupport.bgra(frame)
        var minX = Int.max, maxX = -1, minY = Int.max, maxY = -1
        for y in 0..<frame.size.height {
            for x in 0..<frame.size.width {
                guard let p = PixelBuffers.pixel(in: buffer, x: x, y: y), p.a > 8 else { continue }
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        return maxX < 0 ? nil : (minX...maxX, minY...maxY)
    }

    private func bytes(_ frame: VideoFrame) throws -> Data {
        let buffer = try ContractSupport.bgra(frame)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        return Data(bytes: base, count: CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer))
    }

    private func save(_ frame: VideoFrame, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["PHASMA_PICTURE_DIR"], let image = PixelBuffers.cgImage(from: frame.pixelBuffer) else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        // Over mid-grey, so white type and a glow both show.
        let size = NSSize(width: image.width, height: image.height)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: image.width, pixelsHigh: image.height, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        guard let rep, let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        context.cgContext.setFillColor(gray: 0.12, alpha: 1)
        context.cgContext.fill(CGRect(origin: .zero, size: size))
        context.cgContext.draw(image, in: CGRect(origin: .zero, size: size))
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("round5-\(name).png"))
    }

    @Test func aTitleIsAnimatedRetimedGlowedSavedAndExported() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = EditorSession(services: try EngineServices(), usesAudioDevice: false)
        session.addComposition(Composition(name: "Title", size: PixelSize(width: 960, height: 540), frameRate: rate, duration: MediaTime(seconds: 4)))
        let layerID = try #require(session.newTextLayer("The quiet hour\nbefore dawn"))
        session.selection.layerIDs = [layerID]
        func layer() throws -> Layer { try #require(session.composition?.layer(layerID)) }
        func frame(_ index: Int) async throws -> VideoFrame { try await session.preview.frame(at: rate.time(ofFrame: index)) }
        func setText(_ change: (inout TextDocument) -> Void) throws {
            var document = try #require(try layer().source.text?.sourceText.base.text)
            change(&document)
            let changed = session.editComposition("Edit Text") { comp in
                guard let i = comp.layerIndex(layerID), case .text(var data) = comp.layers[i].source else { return }
                data.sourceText.base = .text(document)
                comp.layers[i].source = .text(data)
            }
            #expect(changed)
        }
        try setText { $0.style.fontSize = 64; $0.justification = .center }
        let plain = try await frame(60)
        let plainInk = try ink(plain).total
        #expect(plainInk > 3000)

        // An entrance and a separately timed exit from the library: two edits, each one undo step.
        #expect(!session.applyTextRecipe("entrance.baselineRise").isEmpty)
        #expect(!session.applyTextRecipe("exit.trapdoor").isEmpty)
        #expect(try layer().source.text?.animators.count == 2)
        let lastFrame = 119
        #expect(try ink(try await frame(0)).total == 0, "the rise starts with nothing in its lines")
        let rising = try await frame(8)
        save(rising, "1-rising")
        let partial = try ink(rising).total
        #expect(partial > 0 && partial < plainInk)
        #expect(try bytes(try await frame(60)) == bytes(plain), "between the entrance and the exit the title is exactly the plain text")
        save(try await frame(lastFrame - 6), "2-leaving")
        #expect(try ink(try await frame(lastFrame)).total == 0, "the exit ends on the layer's last frame")

        // New copy, twice the size, half the length: nobody moves a key and it still lands.
        try setText { $0.text = "Dawn, at last —\npre-dawn."; $0.style.fontSize = 96 }
        #expect(session.editComposition("Trim") { $0.setOutPoint(MediaTime(seconds: 2), of: [layerID], trimming: true) })
        let shortLast = 59
        #expect(try ink(try await frame(0)).total == 0)
        let settled = try await frame(30)
        save(settled, "3-new-copy-settled")
        #expect(try ink(settled).total > plainInk, "bigger type at rest")
        #expect(try ink(try await frame(shortLast)).total == 0, "the exit followed the trim")
        #expect(try ink(try await frame(shortLast - 5)).total > 0)

        // Convert the entrance's timing to keys: the picture doesn't change, and Progress is keyframed.
        let animators = try #require(try layer().source.text?.animators)
        let rise = try #require(animators.first)
        let selector = try #require(rise.selectors.first { $0.kindID == TextSelectorKind.sequence })
        let before = try await [frame(4), frame(9), frame(14)].map(bytes)
        #expect(session.convertSequenceTiming([TextSelectorRef(layerID: layerID, animatorID: rise.id, selectorID: selector.id)]))
        let converted = try #require(try layer().source.text?.animators.first?.selectors.first { $0.id == selector.id })
        #expect(converted.timing?.anchorID == TextSequenceAnchor.manual && (converted.properties["progress"]?.keyframes.count ?? 0) >= 2)
        let after = try await [frame(4), frame(9), frame(14)].map(bytes)
        #expect(before == after, "converting timing to keys keeps the motion")

        // A glowing contour from the library: light reaches beyond the letters.
        let restBox = try #require(try bounds(settled))
        _ = session.applyTextRecipe("light.liveWire") // a look: an outline and an effect, no animators
        #expect(try layer().effects.contains { $0.typeID == "stylize.energyHalo" } && layer().source.text?.outline != nil)
        let glowing = try await frame(40)
        save(glowing, "4-glowing")
        #expect(try ink(glowing, outside: restBox).outside > 500, "the halo spreads outside the letters' own box")

        // Save, reopen without the library's help, the same picture.
        let file = directory.appendingPathComponent("Title.phasma")
        try session.save(to: file)
        let reopened = EditorSession(services: session.services, usesAudioDevice: false)
        try reopened.open(file)
        #expect(reopened.project == session.project)
        for index in [6, 40, shortLast - 4] {
            let a = try await session.preview.frame(at: rate.time(ofFrame: index)), b = try await reopened.preview.frame(at: rate.time(ofFrame: index))
            #expect(try bytes(a) == bytes(b), "frame \(index) after reopening")
        }

        // Export with alpha and read it back: transparent where nothing draws, the title where it does.
        reopened.editComposition("Work Area") { $0.workArea = TimeRange(start: .zero, duration: MediaTime(seconds: 2)) }
        let movie = directory.appendingPathComponent("Title.mov")
        try await reopened.export(to: movie, settings: ExportSettings(container: .mov, videoCodec: .proRes4444, audioCodec: .pcm16))
        let rendered = try await session.services.media.importAsset(at: movie)
        #expect(rendered.info.video?.displaySize == PixelSize(width: 960, height: 540))
        #expect(abs(rendered.info.duration.seconds - 2) < 0.04)
        let read = try await session.services.media.frame(for: rendered, at: rate.time(ofFrame: 40), access: .exact)
        let exported = try ContractSupport.bgra(read)
        let corner = try #require(PixelBuffers.pixel(in: exported, x: 4, y: 4))
        #expect(corner.a == 0, "the export is transparent where no layer draws")
        #expect(try ink(read).total > plainInk)
    }

    /// Round 5B's flow: a text animation is an effect, adjusted like one; Energy is an effect with looks.
    @Test func aTitleIsAnimatedAndLitWithEffectsAndAdjusted() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = EditorSession(services: try EngineServices(), usesAudioDevice: false)
        session.addComposition(Composition(name: "Title", size: PixelSize(width: 960, height: 540), frameRate: rate, duration: MediaTime(seconds: 3)))
        let layerID = try #require(session.newTextLayer("ENERGY"))
        session.selection.layerIDs = [layerID]
        func layer() throws -> Layer { try #require(session.composition?.layer(layerID)) }
        func frame(_ index: Int) async throws -> VideoFrame { try await session.preview.frame(at: rate.time(ofFrame: index)) }
        #expect(session.editComposition("Style") { comp in
            guard let i = comp.layerIndex(layerID), case .text(var data) = comp.layers[i].source, var document = data.sourceText.base.text else { return }
            document.style.fontSize = 150
            document.style.fontName = "HelveticaNeue-Bold"
            document.justification = .center
            data.sourceText.base = .text(document)
            comp.layers[i].source = .text(data)
        })
        let plain = try await frame(60)

        // A text animation from Effects & Presets is an effect on the layer…
        let pop = try #require(session.applyEffect("text.entrance.popIn").first)
        #expect(try layer().effects.map(\.typeID) == ["text.entrance.popIn"] && layer().source.text?.animators.isEmpty == true)
        #expect(try bytes(try await frame(60)) == bytes(plain), "at rest the animated title is exactly the plain title")
        let early = try await frame(6)
        save(early, "5-pop-in")
        #expect(try ink(early).total < ink(plain).total)
        // …and its parameters adjust it: a longer duration is still arriving when the default has landed.
        let path = PropertyPath(["effects"]).appending(pop).appending("duration")
        let landed = try await frame(40)
        #expect(try bytes(landed) == bytes(plain))
        #expect(session.editComposition("Duration") { comp in
            guard let i = comp.layerIndex(layerID) else { return }
            _ = comp.layers[i].setProperty(.number(2.5), at: path)
        })
        #expect(try bytes(try await frame(40)) != bytes(plain), "Duration is a real control")

        // Energy lights the letters' outlines; a look is a set of values written once.
        let energy = try #require(session.applyEffect("generate.energy").first)
        let classic = try await frame(80)
        save(classic, "6-energy-classic")
        let box = try #require(try bounds(plain))
        #expect(try ink(classic, outside: box).outside > 500, "the glow reaches beyond the letters")
        let fire = try #require(EnergyLooks.all.first { $0.name == "Fire" })
        #expect(session.editComposition("Look") { comp in
            guard let i = comp.layerIndex(layerID) else { return }
            for (id, value) in EnergyLooks.values(for: fire) {
                _ = comp.layers[i].setProperty(AnimatedProperty(value), at: PropertyPath(["effects"]).appending(energy).appending(id))
            }
        })
        let burning = try await frame(80)
        save(burning, "7-energy-fire")
        #expect(try bytes(burning) != bytes(classic))
        // Fire moves on its own: two frames of a settled title differ. Classic doesn't: they don't.
        #expect(try bytes(try await frame(81)) != bytes(burning))

        // Saved and reopened, the same picture.
        let file = directory.appendingPathComponent("Energy.phasma")
        try session.save(to: file)
        let reopened = EditorSession(services: session.services, usesAudioDevice: false)
        try reopened.open(file)
        #expect(reopened.project == session.project)
        #expect(try bytes(try await reopened.preview.frame(at: rate.time(ofFrame: 80))) == bytes(burning))
    }
}
