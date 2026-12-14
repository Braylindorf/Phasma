import Foundation
import PhasmaCore
import Testing
@testable import PhasmaRender

@Suite struct LayerInputCompositionTests {
    @Test func everyMappedEffectReceivesTheCompositedProvider() async throws {
        typealias F = RenderFixture
        let renderer = try Compositor()
        let size = PixelSize(width: 320, height: 240)
        let bounds = size.renderRect
        let colors: [RGBAColor] = [.white, F.red, F.green, F.blue, .black]
        let nodes = colors.enumerated().map { i, color in
            DrawNode.fill(DrawFill(path: .rectangle(Rect(x: 14 + Double(i) * 61, y: 40 + Double(i % 2) * 25,
                                                         width: 51, height: 142)),
                                   paint: .solid(color)))
        }
        let ink = DrawList(nodes: nodes, bounds: bounds)
        let stops = Gradient(stops: [.init(offset: 0, color: .black), .init(offset: 0.5, color: F.green),
                                     .init(offset: 1, color: .white)])
        let gradient = DrawFill(path: .rectangle(bounds), paint: .linearGradient(stops, start: .zero, end: Vec2(280, 240)))
        let map = DrawList(nodes: [.fill(gradient)], bounds: bounds)
        var provider = F.vector(map, seed: 8002, x: 4, y: 3)
        provider.drawsInStack = false
        var consumer = F.vector(ink, seed: 8001)
        var plan = F.plan([consumer, provider], size: size)
        let source = try EffectFixtures.Image(await renderer.render(plan, sources: .init()))
        var sheet = [("Source", source)]
        let mapFrame = try await renderer.render(F.plan([F.vector(map, seed: 8002, x: 4, y: 3)], size: size), sources: .init())
        sheet.append(("Hidden map", try EffectFixtures.Image(mapFrame)))
        let effects = LayerEffects.all.compactMap { $0 as? any LayerInputEffect }
        #expect(effects.count >= 7)
        for effect in effects {
            let id = effect.descriptor.id
            let effectPlan = PlannedEffect(instanceID: UUID(), typeID: id, params: EffectFixtures.active(id),
                                           layerInputs: [effect.inputParameterID: 1])
            var hash = ContentHasher()
            hash.combine(consumer.samples[0].contentKey)
            hash.combine(provider.samples[0].placedKey)
            hash.combine(id)
            consumer.samples[0].effects = [effectPlan]
            consumer.samples[0].contentKey = hash.finalize()
            plan.layers[0] = consumer
            let mapped = try EffectFixtures.Image(await renderer.render(plan, sources: .init()))
            let repeatFrame = try EffectFixtures.Image(await renderer.render(plan, sources: .init()))
            #expect(mapped.deviation(from: source) > 0.001, "\(id) changes the one-layer image")
            #expect(mapped.bytes == repeatFrame.bytes, "\(id) cache preserves exact pixels")
            sheet.append((effect.descriptor.name, mapped))
        }
        if ProcessInfo.processInfo.environment["PHASMA_EFFECT_CONTACT_SHEET"] == "1" {
            try EffectContactSheet.save(sheet, name: "mapped-effects-contact-sheet")
        }
    }
}
