// OWNER: Viewer workstream (B1). Editing text that runs along a mask path: the caret and the selection
// are drawn along the path, and a click on a character drawn there puts the caret by it.
import AppKit
import Foundation
import Testing
import simd
import PhasmaCore
@testable import PhasmaUI

@MainActor
@Suite struct ViewerTextOnPathTests {
    /// Text on an arc (the top of an ellipse), the mask used as a path only.
    func scene() throws -> (ViewerHarness, UUID) {
        let h = try ViewerHarness(size: PixelSize(width: 800, height: 600), viewSize: CGSize(width: 1000, height: 780))
        var layer = Layer.text(TextDocument(text: "Along the arc", style: TextStyle(fontName: "HelveticaNeue", fontSize: 40)),
                               position: Vec2(400, 300), in: h.composition)
        let mask = Mask(name: "Arc", path: .ellipse(in: Rect(x: -250, y: -150, width: 500, height: 300)), mode: .none)
        layer.masks = [mask]
        if case .text(var data) = layer.source {
            data.pathOptions = TextPathOptions(maskID: mask.id)
            layer.source = .text(data)
        }
        let id = h.add(layer)
        return (h, id)
    }

    @Test func theCaretAndSelectionFollowThePath() throws {
        let (h, id) = try scene()
        h.controller.beginEditing(layerID: id)
        let edit = try #require(h.controller.textController)
        let mapping = try #require(h.controller.textPathMapping(edit, in: h.composition))
        let world = Affine2(h.session.preview.evaluator.worldMatrix(of: id, in: h.composition.id, at: .zero))
        // The caret after the 5th character, where the renderer would put that column.
        edit.setSelection(anchor: 5, head: 5)
        h.controller.refresh()
        let caret = try #require(h.controller.scene.text?.caret)
        let r = edit.caretRect
        #expect(near(caret[1], mapping.point(Vec2(r.minX, r.maxY)), 1e-6))
        // It is on the path, not on the straight line: its foot is near the ellipse.
        let foot = mapping.point(Vec2(r.minX, edit.layout.lines[0].baseline))
        #expect(abs(pow(foot.x / 250, 2) + pow(foot.y / 150, 2) - 1) < 0.02)
        // The selection is many thin quads along the path.
        edit.setSelection(anchor: 0, head: 8)
        h.controller.refresh()
        let selection = try #require(h.controller.scene.text?.selection)
        #expect(selection.count > 8)
        // A click on a character drawn on the path puts the caret by it.
        h.session.tool = .text
        for index in [2, 9] {
            let c = edit.layout.caret(at: index, style: edit.style(at: index))
            let drawn = world.apply(mapping.point(Vec2(c.minX + 1, c.minY + c.height / 2)))
            h.click(drawn)
            #expect(edit.selection == index..<index, "clicked by \(index), got \(edit.selection)")
        }
        if let dir = ProcessInfo.processInfo.environment["PHASMA_VIEWER_SNAPSHOTS"] {
            edit.setSelection(anchor: 3, head: 9)
            h.controller.refresh()
            let ctx = CGContext(data: nil, width: 2000, height: 1560, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(gray: 0.15, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 2000, height: 1560))
            ctx.translateBy(x: 0, y: 1560); ctx.scaleBy(x: 2, y: -2)
            OverlayRenderer.draw(h.controller.scene, in: ctx, bounds: CGRect(x: 0, y: 0, width: 1000, height: 780))
            try NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("text-on-path.png"))
        }
        h.controller.endTextEditing(commit: false)
    }
}
