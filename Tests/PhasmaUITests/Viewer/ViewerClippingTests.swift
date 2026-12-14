// OWNER: Viewer workstream (B1). The selection overlay stays on the viewer's stage: a layer that
// reaches past the composition, zoomed so its box runs off the stage, draws nothing into the footer,
// the rulers or the views around the viewer — offscreen (what the snapshot runner's first pass sees,
// `cacheDisplay`) and in a real window (its layer tree, as Core Animation composites it).
import AppKit
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
@Suite struct ViewerClippingTests {
    /// A viewer inside a larger container (so there is something below it), showing a 400 × 200
    /// composition at 400% about its bottom, with a solid that hangs off the composition's bottom edge.
    func scene() throws -> (ViewerHarness, container: NSView, layer: UUID) {
        let h = try ViewerHarness(viewSize: CGSize(width: 600, height: 400))
        let id = h.add(h.solid("Hanging", size: PixelSize(width: 300, height: 260), at: Vec2(200, 190)))
        h.session.viewerState.showsRulers = true
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 600))
        container.wantsLayer = true
        container.layer?.backgroundColor = CGColor(gray: 0, alpha: 1)
        h.view.frame = NSRect(x: 0, y: 200, width: 600, height: 400) // top of a y-up container: empty space below
        container.addSubview(h.view)
        h.view.layout()
        h.controller.setViewport(Viewport(zoom: .percent(4)))
        h.view.layout()
        return (h, container, id)
    }

    func pixels(_ view: NSView, name: String? = nil) throws -> (data: [UInt8], width: Int, height: Int) {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = try #require(rep.cgImage)
        // PHASMA_VIEWER_SNAPSHOTS=<dir> writes what was compared, to look at.
        if let name, let dir = ProcessInfo.processInfo.environment["PHASMA_VIEWER_SNAPSHOTS"] {
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("clipping-\(name).png"))
        }
        return try Self.read(image)
    }

    static func read(_ image: CGImage) throws -> (data: [UInt8], width: Int, height: Int) {
        let width = image.width, height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = try #require(CGContext(data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (data, width, height)
    }

    /// The rows of `image` (top first) in `rows`, as bytes.
    static func band(_ image: (data: [UInt8], width: Int, height: Int), rows: Range<Int>) -> ArraySlice<UInt8> {
        image.data[(rows.lowerBound * image.width * 4)..<(rows.upperBound * image.width * 4)]
    }

    @Test func offscreenTheOverlayDrawsNothingOutsideTheStage() throws {
        let (h, container, id) = try scene()
        // The box must really run past the stage for this to test anything.
        h.session.selection.layerIDs = [id]
        h.view.sessionDidChangeForTests()
        let box = try #require(h.controller.scene.boxes.first)
        let stage = h.view.overlay.frame
        let bottom = box.corners.map { h.controller.mapping.view($0).y }.max() ?? 0
        #expect(bottom > stage.height + 40)
        let with = try pixels(container, name: "selected")
        h.session.selection = Selection()
        h.view.sessionDidChangeForTests()
        let without = try pixels(container)
        // Below the stage: the viewer's footer and the container's empty space (image rows are top first;
        // the container is y-up with the viewer in its top 400 points).
        let scale = with.height / Int(container.bounds.height)
        let below = (Int(stage.maxY) * scale)..<with.height
        #expect(Self.band(with, rows: below) == Self.band(without, rows: below))
    }

    @Test func inAWindowTheOverlayIsClippedToTheStage() throws {
        let (h, container, id) = try scene()
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 600, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        defer { window.close() }
        h.view.layout()
        #expect(h.view.overlay.clipsToBounds && h.view.clipsToBounds)
        h.session.selection.layerIDs = [id]
        h.view.sessionDidChangeForTests()
        h.view.overlay.displayIfNeeded()
        // Core Animation's own composite of the window's layer tree.
        func render() throws -> (data: [UInt8], width: Int, height: Int) {
            let layer = try #require(container.layer)
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            let context = try #require(CGContext(data: nil, width: 600, height: 600, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            layer.render(in: context)
            return try Self.read(try #require(context.makeImage()))
        }
        let with = try render()
        h.session.selection = Selection()
        h.view.sessionDidChangeForTests()
        h.view.overlay.displayIfNeeded()
        let without = try render()
        let stage = h.view.overlay.frame
        let below = Int(stage.maxY)..<600
        #expect(Self.band(with, rows: below) == Self.band(without, rows: below))
    }
}
