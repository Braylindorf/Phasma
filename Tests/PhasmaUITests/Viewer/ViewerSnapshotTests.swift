// OWNER: Viewer workstream. The viewer drawn offscreen with its overlays, for the design pass: set
// PHASMA_VIEWER_SNAPSHOTS=<directory> to write PNGs (light and dark, fit and 400%) of every state the
// brief lists. Without it, one snapshot is drawn and checked for overlay pixels, so the path that the
// Shell's snapshot runner uses stays working.
import AppKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import PhasmaCore
import PhasmaVector
@testable import PhasmaUI

@MainActor
@Suite struct ViewerSnapshotTests {
    /// A 1920 × 1080 composition with a few layers to draw over.
    func demo() throws -> (ViewerHarness, ids: [String: UUID]) {
        let h = try ViewerHarness(size: PixelSize(width: 1920, height: 1080), viewSize: CGSize(width: 1280, height: 752))
        h.session.editComposition("Background") { $0.backgroundColor = RGBAColor(red: 0.11, green: 0.12, blue: 0.14) }
        h.view.projectDidChange(h.session.project)
        var ids: [String: UUID] = [:]
        ids["sky"] = h.add(h.solid("Sky", size: PixelSize(width: 1920, height: 520), at: Vec2(960, 260), color: RGBAColor(red: 0.86, green: 0.89, blue: 0.93)))
        var card = h.solid("Card", size: PixelSize(width: 560, height: 320), at: Vec2(700, 600), color: RGBAColor(red: 0.95, green: 0.55, blue: 0.2))
        card.transform.rotation = .number(-12)
        ids["card"] = h.add(card)
        ids["dot"] = h.add(h.solid("Dot", size: PixelSize(width: 160, height: 160), at: Vec2(1450, 300), color: RGBAColor(red: 0.2, green: 0.45, blue: 0.9)))
        var moving = h.solid("Mover", size: PixelSize(width: 120, height: 120), at: Vec2(300, 860), color: RGBAColor(red: 0.3, green: 0.75, blue: 0.5))
        var position = AnimatedProperty(.vec2(Vec2(300, 860)), isSpatial: true)
        position.keyframes = [Keyframe(time: .zero, value: .vec2(Vec2(300, 860)), spatialOut: Vec3(220, -260, 0)),
                              Keyframe(time: MediaTime(seconds: 1), value: .vec2(Vec2(1000, 760)), spatialIn: Vec3(-200, -120, 0), spatialOut: Vec3(200, 120, 0)),
                              Keyframe(time: MediaTime(seconds: 2), value: .vec2(Vec2(1600, 880)), spatialIn: Vec3(-160, 100, 0))]
        moving.transform.position = position
        ids["mover"] = h.add(moving)
        ids["title"] = h.add(Layer.text(TextDocument(text: "Phasma Motion", style: TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 120)),
                                        position: Vec2(560, 200), in: h.composition))
        h.session.preview.seek(to: MediaTime(seconds: 0.5))
        return (h, ids)
    }

    func select(_ h: ViewerHarness, _ ids: [UUID]) {
        var s = Selection()
        s.layerIDs = Set(ids)
        h.session.selection = s
        h.controller.refresh()
    }

    /// Draws the viewer (with the current frame) to an image.
    func render(_ h: ViewerHarness, dark: Bool) async throws -> CGImage {
        h.view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        h.view.viewDidChangeEffectiveAppearance()
        h.view.layout()
        let frame = try await h.session.preview.frame(at: h.session.currentTime)
        h.view.viewer.display(frame)
        return try #require(try await h.view.snapshotImage())
    }

    func write(_ image: CGImage, _ name: String, to directory: URL) throws {
        let url = directory.appendingPathComponent(name + ".png")
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }

    @Test func snapshotDrawsThePictureAndOverlays() async throws {
        let (h, ids) = try demo()
        select(h, [ids["card"]!])
        let image = try await render(h, dark: true)
        #expect(image.width == 2560 && image.height == 1504)
        // The card's box is drawn in its label colour somewhere along its top edge.
        let bounds = h.session.preview.evaluator.contentBounds(of: ids["card"]!, in: h.composition.id, at: h.session.currentTime)
        let corner = h.controller.mapping.view(h.world(ids["card"]!, Vec2(bounds.minX, bounds.minY)))
        let pixel = try #require(Self.pixel(image, x: Int(corner.x * 2), y: Int(corner.y * 2)))
        // A handle sits on the corner: its fill is the label colour (rose), not the orange card.
        #expect(pixel.r > 0.6 && pixel.b > 0.35)
    }

    static func pixel(_ image: CGImage, x: Int, y: Int) -> (r: Double, g: Double, b: Double)? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
        guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        return (Double(data[0]) / 255, Double(data[1]) / 255, Double(data[2]) / 255)
    }

    @Test func designPassSnapshots() async throws {
        guard let path = ProcessInfo.processInfo.environment["PHASMA_VIEWER_SNAPSHOTS"] else { return }
        let directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for dark in [true, false] {
            let theme = dark ? "dark" : "light"
            for zoom in ["fit", "400"] {
                func viewport(_ h: ViewerHarness, about p: Vec2) {
                    if zoom == "400" {
                        h.controller.setViewport(Viewport(zoom: .percent(4)))
                        let v = h.controller.mapping.view(p)
                        var vp = h.controller.viewport
                        vp.pan.x -= v.x - h.view.overlay.bounds.midX
                        vp.pan.y -= v.y - h.view.overlay.bounds.midY
                        h.controller.setViewport(vp)
                    }
                }
                // 1. A selected rotated layer.
                do {
                    let (h, ids) = try demo()
                    select(h, [ids["card"]!])
                    viewport(h, about: h.world(ids["card"]!, Vec2(0, 0)))
                    try write(try await render(h, dark: dark), "1-rotated-\(zoom)-\(theme)", to: directory)
                }
                // 2. Three layers selected, rulers, guides and the grid on.
                do {
                    let (h, ids) = try demo()
                    select(h, [ids["card"]!, ids["dot"]!, ids["title"]!])
                    h.session.viewerState.showsRulers = true
                    h.session.viewerState.showsGrid = true
                    h.session.viewerState.setGuides([ViewerGuide(axis: .vertical, position: 960), ViewerGuide(axis: .horizontal, position: 400)],
                                                    in: h.composition.id)
                    h.view.layout()
                    viewport(h, about: Vec2(1450, 300))
                    try write(try await render(h, dark: dark), "2-three-\(zoom)-\(theme)", to: directory)
                }
                // 3. A motion path with tangents.
                do {
                    let (h, ids) = try demo()
                    select(h, [ids["mover"]!])
                    viewport(h, about: Vec2(1000, 760))
                    try write(try await render(h, dark: dark), "3-motion-\(zoom)-\(theme)", to: directory)
                }
                // 4. A mask being edited (a vertex selected, its tangents showing).
                do {
                    let (h, ids) = try demo()
                    let card = ids["card"]!
                    let mask = Mask(path: ShapeTools.polystar(center: Vec2(280, 160), points: 5, outer: 140, inner: 60, rotation: 0, star: true))
                    h.session.editComposition("Mask") { $0.addMask(mask, to: card) }
                    select(h, [card])
                    h.session.editComposition("Smooth") { c in
                        c = PathEditing.convertVertex(VertexRef(layerID: card, property: PropertyPath(["masks", mask.id.uuidString, "path"]),
                                                                contour: 0, vertex: 2), in: c, at: h.session.currentTime)
                    }
                    h.controller.selectedVertices = [VertexRef(layerID: card, property: PropertyPath(["masks", mask.id.uuidString, "path"]), contour: 0, vertex: 2)]
                    viewport(h, about: h.world(card, Vec2(280, 160)))
                    try write(try await render(h, dark: dark), "4-mask-\(zoom)-\(theme)", to: directory)
                }
                // 5. A shape being drawn (mid-drag) and a pen path in progress.
                do {
                    let (h, _) = try demo()
                    h.session.selection = Selection()
                    h.session.tool = .star
                    h.drag(Vec2(1500, 750), Vec2(1560, 640), release: false)
                    viewport(h, about: Vec2(1500, 750))
                    try write(try await render(h, dark: dark), "5-shape-\(zoom)-\(theme)", to: directory)
                    h.controller.mouseUp(h.event(Vec2(1560, 640)))
                    h.session.selection = Selection()
                    h.session.tool = .pen
                    h.click(Vec2(200, 300))
                    h.drag(Vec2(500, 240), Vec2(600, 300))
                    h.click(Vec2(420, 470))
                    viewport(h, about: Vec2(420, 300))
                    try write(try await render(h, dark: dark), "5-pen-\(zoom)-\(theme)", to: directory)
                }
                // 6. Text being edited with a selection.
                do {
                    let (h, ids) = try demo()
                    h.controller.beginEditing(layerID: ids["title"]!)
                    h.controller.textController?.select(7..<13)
                    viewport(h, about: Vec2(1180, 160))
                    try write(try await render(h, dark: dark), "6-text-\(zoom)-\(theme)", to: directory)
                }
                // 7. Snap lines while dragging.
                do {
                    let (h, ids) = try demo()
                    h.session.isSnappingEnabled = true
                    select(h, [ids["dot"]!])
                    h.drag(Vec2(1450, 300), Vec2(961.5, 520.5), release: false)
                    viewport(h, about: Vec2(960, 520))
                    try write(try await render(h, dark: dark), "7-snap-\(zoom)-\(theme)", to: directory)
                    h.controller.cancel()
                }
            }
        }
    }
}
