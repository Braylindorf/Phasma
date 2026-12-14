// OWNER: lead (contract). These pin what the Render contract means. Don't edit; if one is wrong, say so
// in your report.
import CoreVideo
import Foundation
import Testing
import PhasmaCore
import PhasmaTestSupport
@testable import PhasmaRender

/// Plans are built by hand here: Render never sees the document.
enum PlanBuilder {
    static let size = PixelSize(width: 200, height: 100)

    static func solid(_ color: RGBAColor, _ rect: Rect, opacity: Double = 1, name: String = "Solid") -> PlannedLayer {
        let size = PixelSize(width: Int(rect.width), height: Int(rect.height))
        var hasher = ContentHasher()
        hasher.combine(color)
        hasher.combine(size)
        let key = hasher.finalize()
        hasher.combine(rect)
        hasher.combine(opacity)
        return PlannedLayer(layerID: UUID(), name: name, samples: [
            LayerSample(content: .solid(color, size: size), bounds: Rect(x: 0, y: 0, width: rect.width, height: rect.height),
                        transform: .translation(Vec3(rect.x, rect.y, 0)), opacity: opacity, contentKey: key, placedKey: hasher.finalize()),
        ])
    }

    static func plan(_ layers: [PlannedLayer], scale: Double = 1, size: PixelSize = size) -> FramePlan {
        var hasher = ContentHasher()
        hasher.combine(scale)
        for layer in layers { hasher.combine(layer.centerSample.placedKey) }
        return FramePlan(compositionID: UUID(), request: RenderRequest(time: MediaTime(seconds: 1), scale: scale), size: size,
                         layers: layers, key: hasher.finalize())
    }
}

private func pixel(_ frame: VideoFrame, _ x: Int, _ y: Int) throws -> (r: Int, g: Int, b: Int, a: Int) {
    let buffer = try ContractSupport.bgra(frame)
    let p = try #require(PixelBuffers.pixel(in: buffer, x: x, y: y))
    return (Int(p.r), Int(p.g), Int(p.b), Int(p.a))
}

private func near(_ a: Int, _ b: Int, _ tolerance: Int = 2) -> Bool { abs(a - b) <= tolerance }

@Suite struct CompositorContract {
    @Test func aFrameIsTransparentWhereNothingDraws() async throws {
        let compositor = try Compositor()
        let red = PlanBuilder.solid(RGBAColor(red: 1, green: 0, blue: 0), Rect(x: 50, y: 20, width: 100, height: 40))
        let frame = try await compositor.render(PlanBuilder.plan([red]), sources: SourceFrames())
        #expect(frame.size == PlanBuilder.size && frame.time == MediaTime(seconds: 1))
        let inside = try pixel(frame, 100, 40), outside = try pixel(frame, 10, 10), below = try pixel(frame, 100, 70)
        #expect(near(inside.r, 255) && near(inside.g, 0) && near(inside.b, 0) && inside.a == 255)
        #expect(outside.a == 0 && below.a == 0)
        // y grows downward: the solid's top edge is at y = 20.
        #expect(try pixel(frame, 100, 19).a == 0)
        #expect(try pixel(frame, 100, 21).a == 255)
    }

    @Test func layersDrawBottomFirstWithPremultipliedOpacity() async throws {
        let compositor = try Compositor()
        let blue = PlanBuilder.solid(RGBAColor(red: 0, green: 0, blue: 1), Rect(x: 0, y: 0, width: 200, height: 100))
        let half = PlanBuilder.solid(.white, Rect(x: 100, y: 0, width: 100, height: 100), opacity: 0.5)
        let frame = try await compositor.render(PlanBuilder.plan([blue, half]), sources: SourceFrames())
        let left = try pixel(frame, 50, 50), right = try pixel(frame, 150, 50)
        #expect(near(left.b, 255) && near(left.r, 0))
        // Display-domain blending: 50% white over blue is (0.5, 0.5, 1).
        #expect(near(right.r, 128, 3) && near(right.g, 128, 3) && near(right.b, 255, 3) && right.a == 255)
        // On its own, a 50% layer leaves premultiplied half-alpha pixels.
        let alone = try await compositor.render(PlanBuilder.plan([half]), sources: SourceFrames())
        let p = try pixel(alone, 150, 50)
        #expect(near(p.a, 128, 3) && near(p.r, 128, 3))
    }

    @Test func scaleAndBackground() async throws {
        let compositor = try Compositor()
        let red = PlanBuilder.solid(RGBAColor(red: 1, green: 0, blue: 0), Rect(x: 100, y: 0, width: 100, height: 100))
        let halfSize = try await compositor.render(PlanBuilder.plan([red], scale: 0.5), sources: SourceFrames())
        #expect(halfSize.size == PixelSize(width: 100, height: 50))
        #expect(try pixel(halfSize, 75, 25).a == 255)
        #expect(try pixel(halfSize, 25, 25).a == 0)
        let opaque = try await compositor.render(PlanBuilder.plan([red]), sources: SourceFrames(),
                                                 options: RenderOptions(background: RGBAColor(red: 0, green: 1, blue: 0)))
        let backdrop = try pixel(opaque, 20, 50)
        #expect(backdrop.a == 255 && near(backdrop.g, 255) && near(backdrop.r, 0))
    }

    @Test func aLayerThatDoesNotDrawInTheStackIsLeftOut() async throws {
        let compositor = try Compositor()
        var provider = PlanBuilder.solid(.white, Rect(x: 0, y: 0, width: 200, height: 100))
        provider.drawsInStack = false
        var inactive = PlanBuilder.solid(.white, Rect(x: 0, y: 0, width: 200, height: 100))
        inactive.samples[0].isActive = false
        let frame = try await compositor.render(PlanBuilder.plan([provider, inactive]), sources: SourceFrames())
        #expect(try pixel(frame, 100, 50).a == 0)
    }

    @Test func aMissingSourceFrameLeavesTheLayerOut() async throws {
        let compositor = try Compositor()
        let request = MediaFrameRequest(assetID: UUID(), time: .zero)
        let media = PlannedLayer(layerID: UUID(), samples: [
            LayerSample(content: .media(request, size: PixelSize(width: 200, height: 100)), bounds: Rect(x: 0, y: 0, width: 200, height: 100)),
        ])
        let plan = PlanBuilder.plan([media])
        #expect(plan.mediaRequests == [request])
        let missing = try await compositor.render(plan, sources: SourceFrames())
        #expect(try pixel(missing, 100, 50).a == 0)
        var sources = SourceFrames()
        sources[request] = VideoFrame(pixelBuffer: try TestMedia.makeFrame(index: 5, size: PixelSize(width: 200, height: 100)), time: .zero)
        let present = try await compositor.render(plan, sources: sources)
        #expect(TestMedia.frameIndex(in: try ContractSupport.bgra(present)) == 5)
    }

    @Test func vectorContentAndNestedPlans() async throws {
        let compositor = try Compositor()
        let square = DrawList(nodes: [.fill(DrawFill(path: .rectangle(Rect(x: 10, y: 10, width: 30, height: 30)), paint: .solid(RGBAColor(red: 0, green: 1, blue: 0))))],
                              bounds: Rect(x: 10, y: 10, width: 30, height: 30))
        let vector = PlannedLayer(layerID: UUID(), samples: [
            LayerSample(content: .vector(VectorContent(key: ContentKey(high: 1, low: 2), bounds: square.bounds) { square }), bounds: square.bounds,
                        transform: .translation(Vec3(100, 0, 0))),
        ])
        let frame = try await compositor.render(PlanBuilder.plan([vector]), sources: SourceFrames())
        let inside = try pixel(frame, 125, 25)
        #expect(near(inside.g, 255) && inside.a == 255)
        #expect(try pixel(frame, 105, 25).a == 0)

        // The same picture as a nested 50 × 50 composition placed at (20, 40): cropped to its own size.
        let big = PlanBuilder.solid(RGBAColor(red: 1, green: 0, blue: 0), Rect(x: 0, y: 0, width: 500, height: 500))
        let child = PlanBuilder.plan([big], size: PixelSize(width: 50, height: 50))
        let nested = PlannedLayer(layerID: UUID(), samples: [
            LayerSample(content: .composition(child), bounds: Rect(x: 0, y: 0, width: 50, height: 50), transform: .translation(Vec3(20, 40, 0))),
        ])
        let outer = try await compositor.render(PlanBuilder.plan([nested]), sources: SourceFrames())
        #expect(try pixel(outer, 45, 65).a == 255)
        #expect(try pixel(outer, 75, 65).a == 0)
        #expect(try pixel(outer, 45, 95).a == 0)
    }
}

@Suite struct EffectContract {
    @Test func everyEffectHasAUniqueIdAndIsRegistered() {
        let ids = LayerEffects.descriptors.map(\.id)
        #expect(!ids.isEmpty && Set(ids).count == ids.count)
        LayerEffects.registerDescriptors()
        for id in ids {
            #expect(EffectCatalog.descriptor(for: id) != nil)
            #expect(LayerEffects.effect(for: id)?.descriptor.id == id)
        }
        for descriptor in LayerEffects.descriptors {
            #expect(descriptor.kind == .picture && !descriptor.name.isEmpty && !descriptor.category.isEmpty)
            #expect(Set(descriptor.parameters.map(\.id)).count == descriptor.parameters.count)
        }
    }

    @Test func invertFlipsColourAndKeepsAlpha() async throws {
        let device = try RenderDevice.shared()
        let effect = try #require(LayerEffects.effect(for: "channel.invert"))
        let size = PixelSize(width: 16, height: 16)
        let input = try PixelBuffers.make(size: size)
        PixelBuffers.draw(into: input) { context in
            context.setFillColor(red: 1, green: 0.5, blue: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        let frame = try await device.renderFrame(size: size) { context in
            context.layerRect = Rect(x: 0, y: 0, width: 16, height: 16)
            let source = try device.makeTexture(from: VideoFrame(pixelBuffer: input, time: .zero))
            return try effect.render(source, params: [:], in: context)
        }
        let p = try pixel(frame, 8, 8)
        #expect(near(p.r, 0, 3) && near(p.g, 127, 4) && near(p.b, 255, 3) && p.a == 255)
        #expect(effect.isIdentity(["blend": .number(100)]) && !effect.isIdentity(["blend": .number(0)]))
        #expect(effect.expansion([:]) == 0)
    }

    @Test func layerPointsMapIntoThePaddedTexture() throws {
        let device = try RenderDevice.shared()
        let command = try #require(device.queue.makeCommandBuffer())
        let context = EffectContext(device: device, commandBuffer: command, frameSize: PixelSize(width: 100, height: 100), renderScale: 0.5, time: .zero)
        context.layerRect = Rect(x: -20, y: -20, width: 240, height: 140) // a 200 × 100 layer padded by 20
        #expect(context.uv(for: Vec2(100, 50)) == SIMD2<Float>(0.5, 0.5))
        #expect(context.uv(for: Vec2(-20, -20)) == SIMD2<Float>(0, 0))
        #expect(context.texels(10) == 5)
    }
}
