// OWNER: lead. An SVG logo written by hand, imported, and drawn by the real pipeline. With
// PHASMA_PICTURE_DIR set the frame is also written there as a PNG so it can be looked at.
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import PhasmaCore
import PhasmaEngine
import PhasmaMedia
import PhasmaTestSupport

@Suite struct SVGPicture {
    /// A 400 × 300 picture whose viewBox starts at (100, 50) and is half the size, so everything is
    /// drawn at twice its numbers, 100 and 50 units up and left of them.
    private let logo = """
    <svg xmlns="http://www.w3.org/2000/svg" width="400" height="300" viewBox="100 50 200 150">
      <defs>
        <linearGradient id="sky" x1="0" y1="0" x2="1" y2="0">
          <stop offset="0" stop-color="#ff0000"/><stop offset="1" stop-color="#0000ff"/>
        </linearGradient>
      </defs>
      <rect id="Backdrop" x="100" y="50" width="200" height="150" fill="url(#sky)"/>
      <path id="Ring" fill="#ffffff" fill-rule="evenodd"
            d="M150 80h60v60h-60z M165 95h30v30h-30z"/>
      <g id="Pair" opacity="0.5">
        <rect x="230" y="120" width="40" height="40" fill="#00ff00"/>
        <rect x="250" y="140" width="40" height="40" fill="#00ff00"/>
      </g>
      <circle id="Dot" cx="130" cy="170" r="15" fill="none" stroke="#000000" stroke-width="6"/>
    </svg>
    """

    private func pixel(_ frame: VideoFrame, _ x: Int, _ y: Int) throws -> (r: Int, g: Int, b: Int, a: Int) {
        let p = try #require(PixelBuffers.pixel(in: try ContractSupport.bgra(frame), x: x, y: y))
        return (Int(p.r), Int(p.g), Int(p.b), Int(p.a))
    }

    @Test func anImportedLogoIsDrawnWhereABrowserDrawsIt() async throws {
        let directory = try TestMedia.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("logo.svg")
        try Data(logo.utf8).write(to: url)
        #expect(SVG.isArtwork(at: url))
        let imported = try SVG.importArtwork(at: url, frameRate: .fps30, duration: MediaTime(seconds: 2))
        #expect(imported.warnings.isEmpty, "\(imported.warnings)")

        var project = Project(name: "SVG")
        project.compositions = imported.compositions
        #expect(project.validate().allSatisfy { $0.severity != .error })
        let composition = try #require(project.composition(imported.compositionID))
        #expect(composition.size == PixelSize(width: 400, height: 300) && composition.duration == MediaTime(seconds: 2))
        // Top first: the last element of the file is in front.
        #expect(composition.layers.map(\.name) == ["Dot", "Pair", "Ring", "Backdrop"])

        let engine = PreviewEngine(services: try EngineServices(), usesAudioDevice: false)
        engine.setProject(project, compositionID: composition.id)
        let frame = try await engine.frame(at: .zero)
        if let pictures = ProcessInfo.processInfo.environment["PHASMA_PICTURE_DIR"] {
            let image = try #require(PixelBuffers.cgImage(from: try ContractSupport.bgra(frame)))
            let out = URL(fileURLWithPath: pictures).appendingPathComponent("svg-logo.png")
            let destination = try #require(CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination))
        }
        #expect(engine.currentStatus.diagnostics.isEmpty)

        // The gradient runs red to blue across the whole picture.
        let left = try pixel(frame, 6, 20), right = try pixel(frame, 393, 20)
        #expect(left.a == 255 && left.r > 235 && left.b < 20 && right.b > 235 && right.r < 20)
        // The ring: user (150…210, 80…140) is drawn at (100…220, 60…180); its hole (165…195, 95…125)
        // at (130…190, 90…150) shows the gradient.
        let ring = try pixel(frame, 110, 120), hole = try pixel(frame, 160, 120)
        #expect(ring.r > 250 && ring.g > 250 && ring.b > 250)
        #expect(hole.g < 20 && hole.r > 100)
        // The pair at half opacity: where the two squares overlap (user 250…270, 140…160 → 300…340,
        // 180…220) the green is no stronger than where there is only one.
        let single = try pixel(frame, 270, 150), overlap = try pixel(frame, 320, 200), second = try pixel(frame, 370, 250)
        #expect(abs(single.g - 128) <= 3 && abs(overlap.g - 128) <= 3 && abs(second.g - 128) <= 3)
        // The stroked circle: centre user (130, 170) → (60, 240), radius 30, stroke 12 wide; nothing inside.
        let stroke = try pixel(frame, 90, 240), inside = try pixel(frame, 60, 240)
        #expect(stroke.r < 10 && stroke.g < 10 && stroke.b < 10 && stroke.a == 255)
        #expect(inside.r > 150 && inside.g < 20)
    }
}
