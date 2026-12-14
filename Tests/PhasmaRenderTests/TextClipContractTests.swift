// OWNER: lead (contract). Pins what `DrawNode.clipped` draws. Don't edit; if it is wrong, say so in
// your report.
import Foundation
import PhasmaCore
import PhasmaTestSupport
import Testing
@testable import PhasmaRender

@Suite struct ClippedNodeContract {
    private func pixel(_ frame: VideoFrame, _ x: Int, _ y: Int) throws -> (r: Int, g: Int, b: Int, a: Int) {
        let buffer = try ContractSupport.bgra(frame)
        let p = try #require(PixelBuffers.pixel(in: buffer, x: x, y: y))
        return (Int(p.r), Int(p.g), Int(p.b), Int(p.a))
    }

    @Test func aClipCutsItsChildrenToAStationaryRectangleWithFractionalEdges() async throws {
        let compositor = try Compositor()
        let green = DrawFill(path: .rectangle(Rect(x: 10, y: 10, width: 60, height: 60)), paint: .solid(RGBAColor(red: 0, green: 1, blue: 0)))
        let red = DrawFill(path: .rectangle(Rect(x: 80, y: 10, width: 20, height: 20)), paint: .solid(RGBAColor(red: 1, green: 0, blue: 0)))
        // The clip's right edge is half way through pixel column 40 and its bottom edge a quarter
        // of the way through row 50. The red square is outside the clip node and is not cut.
        let list = DrawList(nodes: [.clipped(rect: Rect(x: 20, y: 20, width: 20.5, height: 30.25), children: [.fill(green)]), .fill(red)],
                            bounds: Rect(x: 10, y: 10, width: 90, height: 60))
        let layer = PlannedLayer(layerID: UUID(), samples: [
            LayerSample(content: .vector(VectorContent(key: ContentKey(high: 51, low: 1), bounds: list.bounds) { list }), bounds: list.bounds),
        ])
        let frame = try await compositor.render(PlanBuilder.plan([layer]), sources: SourceFrames())
        #expect(try pixel(frame, 30, 30).a == 255 && pixel(frame, 30, 30).g >= 253)
        #expect(try pixel(frame, 15, 30).a == 0)   // inside the green square, left of the clip
        #expect(try pixel(frame, 30, 15).a == 0)   // above the clip
        #expect(try pixel(frame, 45, 30).a == 0)   // right of the clip
        #expect(try pixel(frame, 30, 55).a == 0)   // below the clip
        #expect(abs(try pixel(frame, 40, 30).a - 128) <= 2)   // half a pixel
        #expect(abs(try pixel(frame, 30, 50).a - 64) <= 2)    // a quarter of a pixel
        #expect(try pixel(frame, 90, 20).a == 255 && pixel(frame, 90, 20).r >= 253)
    }
}
