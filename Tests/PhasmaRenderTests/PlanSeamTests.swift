// OWNER: lead. The parts of the plan contract added when Round 2 merged: 3D layers sort by their
// anchor, and a camera that moves while the shutter is open blurs the 3D layers that blur.
import Foundation
import PhasmaCore
import Testing
@testable import PhasmaRender

@Suite struct PlanSeamTests {
    typealias F = RenderFixture
    let renderer: Compositor

    init() throws { renderer = try Compositor() }

    /// x and y pass through; w grows with z, so depth after the divide grows with distance.
    private let camera = PlannedCamera(viewProjection: Matrix4(
        SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 1, 0.02), SIMD4(0, 0, 0, 1)
    ), position: .zero)

    @Test func threeDLayersSortByTheDepthOfTheirAnchorNotTheirOrigin() async throws {
        // Red is lower in the stack and its picture sits further away (z = 10) than blue's (z = 0),
        // so by stack order and by the picture's origin blue would be drawn on top.
        var red = F.solid(F.red)
        red.is3D = true
        red.samples[0].transform = .translation(Vec3(0, 0, 10))
        var blue = F.solid(F.blue)
        blue.is3D = true
        var plan = F.plan([red, blue])
        plan.camera = camera
        let byOrigin = try await renderer.render(plan, sources: .init())
        #expect(F.close(try F.encoded(byOrigin, 10, 10), SIMD4(0, 0, 1, 1)))

        // Blue's anchor is 30 px behind its picture: it is now the further layer, so red covers it.
        plan.layers[1].samples[0].anchor = Vec3(0, 0, 30)
        plan.key = ContentKey(high: 7, low: 7)
        let byAnchor = try await renderer.render(plan, sources: .init())
        #expect(F.close(try F.encoded(byAnchor, 10, 10), SIMD4(1, 0, 0, 1)))
    }

    @Test func aCameraThatMovesDuringTheShutterBlursAStill3DLayer() async throws {
        let flat = PlannedCamera(viewProjection: .identity, position: .zero)
        let panned = PlannedCamera(viewProjection: .translation(Vec3(16, 0, 0)), position: Vec3(-16, 0, 0))
        var bar = F.solid(.white, size: PixelSize(width: 8, height: 24))
        bar.is3D = true
        bar.samples.append(bar.samples[0])
        var plan = F.plan([bar], shutter: [.zero, FrameRate.fps30.frameDuration])
        plan.camera = flat
        let options = RenderOptions(highPrecision: true)
        let still = try await renderer.render(plan, sources: .init(), options: options)
        #expect(abs(try F.encoded(still, 4, 9).w - 1) < 0.002)
        #expect(try F.encoded(still, 20, 9).w == 0)

        plan.cameraSamples = [flat, panned]
        plan.key = ContentKey(high: 8, low: 8)
        let blurred = try await renderer.render(plan, sources: .init(), options: options)
        #expect(abs(try F.encoded(blurred, 4, 9).w - 0.5) < 0.002)
        #expect(abs(try F.encoded(blurred, 20, 9).w - 0.5) < 0.002)
        #expect(try F.encoded(blurred, 12, 9).w == 0)

        // A layer with one sample is drawn through the frame's own camera, whatever the shutter does.
        plan.layers[0].samples.removeLast()
        plan.key = ContentKey(high: 9, low: 9)
        let unblurred = try await renderer.render(plan, sources: .init(), options: options)
        #expect(abs(try F.encoded(unblurred, 4, 9).w - 1) < 0.002)
        #expect(try F.encoded(unblurred, 20, 9).w == 0)
    }
}
