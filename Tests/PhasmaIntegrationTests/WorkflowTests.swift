// OWNER: lead. End to end through the public API of every module: build a composition, animate it,
// preview it, save, reopen and render it. Workstreams add their own files beside this one.
import Foundation
import Testing
import PhasmaCore
import PhasmaEngine
import PhasmaMedia
import PhasmaTestSupport
import PhasmaUI

private func seconds(_ value: Double) -> MediaTime { MediaTime(seconds: value) }

@MainActor
@Suite struct Workflow {
    private func pixel(_ frame: VideoFrame, _ x: Int, _ y: Int) throws -> (r: Int, g: Int, b: Int, a: Int) {
        let p = try #require(PixelBuffers.pixel(in: try ContractSupport.bgra(frame), x: x, y: y))
        return (Int(p.r), Int(p.g), Int(p.b), Int(p.a))
    }

    @Test func animateSaveReopenAndRender() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = EditorSession(services: try EngineServices(), usesAudioDevice: false)
        session.addComposition(Composition(name: "Lower Third", size: PixelSize(width: 320, height: 180), frameRate: .fps30, duration: seconds(2),
                                           backgroundColor: RGBAColor(red: 0, green: 0, blue: 0)))
        let composition = try #require(session.composition)

        // Footage at the back, a green bar that slides in over it, and a title.
        let still = try TestMedia.makeStill(in: directory, size: PixelSize(width: 320, height: 180), color: RGBAColor(red: 0.2, green: 0.2, blue: 0.9))
        let assets = await session.importMedia([still])
        session.addToComposition(assets.map(\.id))

        var rectangle = ShapeItem(type: .rectangle)
        rectangle.properties["size"] = .vec2(120, 40)
        var bar = Layer.shape(.simple(rectangle, fill: RGBAColor(red: 0, green: 1, blue: 0)), name: "Bar", in: composition)
        bar.transform.position = AnimatedProperty(.vec2(.zero), keyframes: [
            Keyframe(time: .zero, value: .vec2(Vec2(-80, 140)), interpolationOut: .bezier, easeOut: [.easy]),
            Keyframe(time: seconds(1), value: .vec2(Vec2(80, 140)), interpolationIn: .bezier, easeIn: [.easy]),
        ], isSpatial: true)
        session.addLayer(bar)
        session.addLayer(.text(TextDocument(text: "PHASMA", style: TextStyle(fontName: "Helvetica-Bold", fontSize: 28)), position: Vec2(30, 60), in: composition))
        #expect(session.composition?.layers.map(\.name) == ["PHASMA", "Bar", "still"])

        // The bar is off-screen at the start and under the point (80, 140) after a second.
        let start = try await session.preview.frame(at: .zero)
        let first = try pixel(start, 80, 140)
        #expect(first.b > 200 && first.g < 90) // the footage shows
        let later = try await session.preview.frame(at: seconds(1))
        let second = try pixel(later, 80, 140)
        #expect(second.g > 200 && second.b < 60 && second.a == 255)
        let unchanged = try pixel(later, 300, 20)
        #expect(unchanged.b > 200)
        // The title's white letters cover some of the frame.
        let buffer = try ContractSupport.bgra(later)
        var white = 0
        for y in stride(from: 36, to: 62, by: 1) {
            for x in stride(from: 30, to: 150, by: 1) {
                if let p = PixelBuffers.pixel(in: buffer, x: x, y: y), p.r > 220, p.g > 220, p.b > 220 { white += 1 }
            }
        }
        #expect(white > 150)

        // Save, reopen in a fresh session, and get the same picture.
        let file = directory.appendingPathComponent("LowerThird.phasma")
        try session.save(to: file)
        let reopened = EditorSession(services: session.services, usesAudioDevice: false)
        try reopened.open(file)
        #expect(reopened.project == session.project)
        let again = try pixel(try await reopened.preview.frame(at: seconds(1)), 80, 140)
        #expect(again.g > 200 && again.b < 60)

        // Render the first second and read it back.
        reopened.editComposition("Work Area") { $0.workArea = TimeRange(start: .zero, duration: seconds(1)) }
        let movie = directory.appendingPathComponent("LowerThird.mp4")
        try await reopened.export(to: movie, settings: ExportSettings())
        let rendered = try await session.services.media.importAsset(at: movie)
        #expect(rendered.info.video?.displaySize == PixelSize(width: 320, height: 180))
        #expect(abs(rendered.info.duration.seconds - 1) < 0.04)
        let last = try pixel(try await session.services.media.frame(for: rendered, at: FrameRate.fps30.time(ofFrame: 29), access: .exact), 80, 140)
        #expect(last.g > 180 && last.b < 90)
    }
}
