import Foundation
import PhasmaCore
import Testing
@testable import PhasmaRender

@Suite struct EffectsPixelTests {
    typealias F = EffectFixtures

    @Test func descriptorDefaultsAndRanges() throws {
        #expect(LayerEffects.all.count >= 70)
        LayerEffects.registerDescriptors()
        for d in LayerEffects.descriptors {
            let id = d.id
            #expect(id.split(separator:".").count == 2, "\(id)")
            #expect(!d.name.isEmpty && !d.category.isEmpty && d.kind == .picture, "\(id)")
            #expect(Set(d.parameters.map(\.id)).count == d.parameters.count, "\(id)")
            #expect(EffectCatalog.descriptor(for:id) == d)
            for p in d.parameters {
                #expect(p.defaultValue.kind == p.kind && !p.name.isEmpty && p.isAnimatable, "\(id).\(p.id)")
                if let range = p.range, let value = p.defaultValue.number {
                    #expect(range.contains(value), "\(id).\(p.id)")
                    if let slider = p.sliderRange {
                        #expect(range.contains(slider.lowerBound) && range.contains(slider.upperBound), "\(id).\(p.id)")
                    }
                }
                if let value = p.defaultValue.choice { #expect(p.choices.indices.contains(value), "\(id).\(p.id)") }
                #expect(d.makeInstance().params[p.id]?.base == p.defaultValue, "\(id).\(p.id)")
            }
        }
    }

    @Test func everyEffectRendersIdentitiesAndScales() async throws {
        let device = try RenderDevice.shared()
        let full = try F.Picture(device:device,rect:F.rect,pixels:F.sample)
        let half = try F.Picture(device:device,rect:F.rect,scale:0.5,pixels:F.sample)
        let quarter = try F.Picture(device:device,rect:F.rect,scale:0.25,pixels:F.sample)
        let fullMap = try F.Picture(device:device,rect:F.rect) { x,_ in
            let v = Float(min(max(x/320,0),1))
            return SIMD4(v,v,v,1)
        }
        let halfMap = try F.Picture(device:device,rect:F.rect,scale:0.5) { x,_ in
            let v = Float(min(max(x/320,0),1))
            return SIMD4(v,v,v,1)
        }
        let quarterMap = try F.Picture(device:device,rect:F.rect,scale:0.25) { x,_ in
            let v = Float(min(max(x/320,0),1))
            return SIMD4(v,v,v,1)
        }
        let base = try await F.render(input:full,device:device)
        let time = MediaTime(seconds:0.375)
        var sheet: [(String,F.Image)] = [("Source",base)]
        let writeSheet = ProcessInfo.processInfo.environment["PHASMA_EFFECT_CONTACT_SHEET"] == "1"
        for effect in LayerEffects.all {
            let id = effect.descriptor.id
            do {
                let neutral = F.neutral(id), active = F.active(id)
                #expect(effect.isIdentity(neutral), "\(id) identity predicate")
                #expect(!effect.isIdentity(active), "\(id) active predicate")
                let passthrough = try await F.render(effect,input:full,map:fullMap,params:neutral,time:time,device:device)
                #expect(passthrough.bytes == base.bytes, "\(id) pixel identity")
                let result = try await F.render(effect,input:full,map:fullMap,params:active,time:time,device:device)
                let second = try await F.render(effect,input:full,map:fullMap,params:active,time:time,device:device)
                #expect(result.deviation(from:base) > 0.0001, "\(id) active result")
                #expect(result.bytes == second.bytes, "\(id) repeatability")
                #expect(result.hasCleanTransparentPixels(), "\(id) clean alpha-zero pixels")
                let reduced = try await F.render(effect,input:half,map:halfMap,params:active,time:time,device:device)
                let small = try await F.render(effect,input:quarter,map:quarterMap,params:active,time:time,device:device)
                let error = reduced.deviation(from:result,reducedBy:2), quarterError = small.deviation(from:result,reducedBy:4)
                #expect(error < 0.045, "\(id) half-size deviation \(error)")
                #expect(quarterError < 0.075, "\(id) quarter-size deviation \(quarterError)")
                if effect.descriptor.usesTime {
                    let later = try await F.render(effect,input:full,map:fullMap,params:active,
                                                   time:MediaTime(seconds:1.425),device:device)
                    #expect(later.bytes != result.bytes, "\(id) layer-time dependence")
                }
                if writeSheet { sheet.append((effect.descriptor.name,result)) }
            } catch {
                Issue.record("\(id): \(error)")
            }
        }
        if writeSheet { try EffectContactSheet.save(sheet) }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["PHASMA_BLEND_CONTACT_SHEET"] == "1"))
    func blendedSourceContactSheet() async throws {
        let device = try RenderDevice.shared()
        let compositor = try Compositor()
        let pair = FrameBlendFixture()
        let size = PixelSize(width: Int(F.rect.width), height: Int(F.rect.height))
        let a = try pair.rgba(size: size) { x, y in F.sample(x: Double(x) + F.rect.x, y: Double(y) + F.rect.y) }
        let b = try pair.rgba(size: size) { x, y in
            let p = F.sample(x: 319 - Double(x) - F.rect.x, y: Double(y) + F.rect.y)
            return SIMD4(p.z, p.y, p.x, p.w)
        }
        let plan = RenderFixture.plan([pair.layer(size: size)], size: size)
        let mixed = try await compositor.render(plan, sources: pair.sources(a, b), options: .init(highPrecision: true))
        let input = try F.Picture(mixed, device: device, rect: F.rect)
        let map = try F.Picture(device: device, rect: F.rect) { x, _ in
            let v = Float(min(max(x / 320, 0), 1))
            return SIMD4(v, v, v, 1)
        }
        let base = try await F.render(input: input, device: device)
        var tiles = [("Blended source", base)]
        for effect in LayerEffects.all {
            let image = try await F.render(effect, input: input, map: map, params: F.active(effect.descriptor.id),
                                           time: MediaTime(seconds: 0.375), device: device)
            tiles.append((effect.descriptor.name, image))
        }
        try EffectContactSheet.save(tiles, name: "blended-effects-contact-sheet")
    }

    @Test func gaussianImpulseAndRepeatEdge() async throws {
        let device = try RenderDevice.shared()
        let gaussian = try F.effect("blur.gaussian")
        let rect = Rect(x:0,y:0,width:64,height:64)
        let impulse = try F.Picture(device:device,rect:rect) { x,y in
            Int(x) == 32 && Int(y) == 32 ? SIMD4(repeating:1) : .zero
        }
        let params: EffectValues = ["radius":.number(2)]
        #expect(gaussian.expansion(params) == 6)
        let blurred = try await F.render(gaussian,input:impulse,params:params,device:device)
        let center = blurred.pixel(32,32).w
        #expect(abs(center-10) <= 1)
        #expect(blurred.pixel(33,32).w == blurred.pixel(32,33).w)
        let energy = try await device.renderFrame(size:impulse.size) { context in
            let response = try F.encode(gaussian,input:impulse,params:params,time:.zero,in:context)
            let pipeline = try device.pipeline(fragment:"test_impulse_energy",source:"""
            fragment float4 test_impulse_energy(PhasmaVertex in [[stage_in]], texture2d<float,access::read> src [[texture(0)]]) {
                float energy=0.0;
                for (uint y=0; y<src.get_height(); ++y) for (uint x=0; x<src.get_width(); ++x) {
                    energy += src.read(uint2(x,y)).a;
                }
                return float4(0.0,0.0,0.0,energy*0.5);
            }
            """)
            return try context.run(pipeline,inputs:[response],width:1,height:1)
        }
        #expect(abs(try F.Image(energy).pixel(0,0).w-128) <= 1)
        #expect(blurred.pixel(32,39).w == 0)
        let uniform = try F.Picture(device:device,rect:rect) { _,_ in SIMD4(repeating:1) }
        let clamped = try await F.render(gaussian,input:uniform,params:["radius":.number(2),"repeatEdge":.bool(true)],device:device)
        let transparent = try await F.render(gaussian,input:uniform,params:params,device:device)
        #expect(clamped.pixel(0,0).w == 255 && transparent.pixel(0,0).w < 130)
    }

    @Test func pointWipeAndShadowRespectPaddedCoordinates() async throws {
        let device = try RenderDevice.shared()
        let rect = Rect(x:-20,y:-24,width:104,height:112)
        let input = try F.Picture(device:device,rect:rect) { x,y in
            (0..<64).contains(x) && (0..<64).contains(y) ? SIMD4(repeating:1) : .zero
        }
        let ramp = try await F.render(F.effect("generate.gradientRamp"),input:input,params:[
            "start":.vec2(Vec2(0,0)),"end":.vec2(Vec2(32,0)),
        ],device:device)
        #expect(abs(ramp.at(16,24,rect:rect).x-132) <= 2)
        #expect(ramp.at(32,24,rect:rect).x == 255)
        #expect(ramp.at(-5,24,rect:rect).w == 0)
        let wipe = try await F.render(F.effect("transition.linearWipe"),input:input,
                                      params:["completion":.number(50)],device:device)
        #expect(wipe.at(29,30,rect:rect).w == 0)
        #expect(wipe.at(34,30,rect:rect).w == 255)

        let shadow = try F.effect("perspective.dropShadow")
        let p: EffectValues = ["direction":.number(90),"distance":.number(12),"softness":.number(0),
                               "opacity":.number(100),"shadowOnly":.bool(true)]
        #expect(shadow.expansion(p) >= 12)
        let shifted = try await F.render(shadow,input:input,params:p,device:device)
        #expect(shifted.at(11,32,rect:rect).w == 0)
        #expect(shifted.at(12,32,rect:rect).w == 255)
        #expect(shifted.at(75,32,rect:rect).w == 255)
        #expect(shifted.at(76,32,rect:rect).w == 0)
    }

    @Test func unpaddedBoundsDriveRepeatEdgeAndTransformExpansion() async throws {
        let device = try RenderDevice.shared()
        let rect = Rect(x:-40,y:-40,width:144,height:144)
        let content = Rect(x:0,y:0,width:64,height:64)
        let plate = try F.Picture(device:device,rect:rect) { x,y in
            (0..<64).contains(x) && (0..<64).contains(y) ? SIMD4(0.25,0.5,0.75,1) : .zero
        }
        let blur = try #require(F.effect("blur.gaussian") as? any LayerBoundsEffect)
        let params: EffectValues = ["radius":.number(10),"repeatEdge":.bool(true)]
        #expect(blur.expansion(params,sourceBounds:content) == 0)
        let frame = try await device.renderFrame(size:plate.size) { context in
            context.layerRect = rect
            return try blur.render(plate.texture,params:params,sourceBounds:content,in:context)
        }
        let clamped = try F.Image(frame)
        #expect(clamped.at(0,32,rect:rect) == SIMD4(64,128,191,255))
        #expect(clamped.at(-1,32,rect:rect) == .zero)

        let transform = try #require(F.effect("distort.transform") as? any LayerBoundsEffect)
        let scale: EffectValues = ["anchor":.vec2(Vec2(32,32)), "position":.vec2(Vec2(32,32)),
                                   "scaleX":.number(200), "scaleY":.number(150)]
        #expect(transform.expansion(scale,sourceBounds:content) == 32)
        let enlarged = try await device.renderFrame(size:plate.size) { context in
            context.layerRect = rect
            return try transform.render(plate.texture,params:scale,sourceBounds:content,in:context)
        }
        let transformed = try F.Image(enlarged)
        #expect(transformed.at(-31,32,rect:rect).w == 255)
        #expect(transformed.at(-36,32,rect:rect).w == 0)
    }

    @Test func declaredExpansionContainsTestedSupport() async throws {
        let device = try RenderDevice.shared()
        let source = Rect(x:0,y:0,width:320,height:240)
        var checked = 0
        for effect in LayerEffects.all {
            let id = effect.descriptor.id
            var params = F.active(id)
            switch id {
            case "generate.circle", "generate.ellipse": params["center"] = .vec2(Vec2(4,20))
            case "generate.beam": params["start"] = .vec2(Vec2(0,0))
            case "distort.cornerPin": params["upperLeft"] = .vec2(Vec2(-24,-12))
            default: break
            }
            let geometry = effect as? any LayerBoundsEffect
            let expansion = geometry?.expansion(params,sourceBounds:source) ?? effect.expansion(params)
            if expansion <= 0 { continue }
            checked += 1
            let border = Int(ceil(expansion))+12
            let area = Rect(x:-Double(border),y:-Double(border),
                            width:source.width+2*Double(border),height:source.height+2*Double(border))
            let plate = try F.Picture(device:device,rect:area,pixels:F.sample)
            let time = MediaTime(seconds:0.375)
            let frame = try await device.renderFrame(size:plate.size,time:time) { context in
                context.layerRect = area
                context.layerTime = time
                if let geometry {
                    return try geometry.render(plate.texture,params:params,sourceBounds:source,in:context)
                }
                if let mapped = effect as? any LayerInputEffect {
                    let map = try F.Picture(device:device,rect:area) { x,_ in
                        let value = Float(min(max(x/source.width,0),1))
                        return SIMD4(value,value,value,1)
                    }
                    return try mapped.render(plate.texture,layerInput:map.texture,params:params,in:context)
                }
                return try effect.render(plate.texture,params:params,in:context)
            }
            let image = try F.Image(frame)
            var alpha = 0
            // The first outer pixel allows for texel-center reconstruction of fractional bounds.
            for y in 0..<image.size.height {
                for x in 0..<image.size.width
                    where x < 11 || y < 11 || x >= image.size.width-11 || y >= image.size.height-11 {
                    alpha = max(alpha,image.pixel(x,y).w)
                }
            }
            #expect(alpha <= 1,"\(id) draws outside the declared \(expansion) px by alpha \(alpha)")
        }
        #expect(checked >= 20)
    }

    @Test func keyerAndLevelsOnKnownPremultipliedValues() async throws {
        let device = try RenderDevice.shared()
        let rect = Rect(x:0,y:0,width:48,height:8)
        let picture = try F.Picture(device:device,rect:rect) { x,_ in
            if x < 16 { return SIMD4(0,1,0,1) }
            if x < 32 { return SIMD4(0.35,0.1,0.05,0.5) }
            return SIMD4(0.125,0.125,0.125,0.5)
        }
        let keyed = try await F.render(F.effect("keying.keylight"),input:picture,device:device)
        #expect(keyed.pixel(8,4) == .zero)
        #expect(abs(keyed.pixel(24,4).x-89) <= 1 && keyed.pixel(24,4).w == 128)
        let levels = try await F.render(F.effect("color.levels"),input:picture,params:["rgbGamma":.number(2)],device:device)
        #expect(abs(levels.pixel(40,4).x-64) <= 1 && levels.pixel(40,4).w == 128)
        let redMapped = try await F.render(F.effect("color.levels"),input:picture,
                                          params:["rInputWhite":.number(50)],device:device)
        let p = redMapped.pixel(40,4)
        #expect(abs(p.x-64) <= 1 && abs(p.y-32) <= 1 && p.w == 128)
        let grayOverBlack = Double(p.x)/255
        let grayOverWhite = grayOverBlack + (1.0-Double(p.w)/255)
        #expect(abs(grayOverBlack-0.25) < 0.006 && abs(grayOverWhite-0.75) < 0.006)
    }

    @Test func removesKnownBackingAndKeepsOriginalAlpha() async throws {
        let device = try RenderDevice.shared()
        let plate = try F.Picture(device:device,rect:Rect(x:0,y:0,width:8,height:8)) { _,_ in
            // Half-covered red photographed against white, stored with coverage alpha.
            SIMD4(0.5,0.25,0.25,0.5)
        }
        let result = try await F.render(F.effect("channel.removeColorMatting"),input:plate,
                                        params:["background":.color(.white)],device:device)
        #expect(result.pixel(4,4) == SIMD4(128,0,0,128))
    }

    @Test func cubeDomainAndLayerInputFallback() async throws {
        let device = try RenderDevice.shared()
        let rect = Rect(x:0,y:0,width:12,height:12)
        let picture = try F.Picture(device:device,rect:rect) { _,_ in SIMD4(0.15,0.4,0.2,0.5) }
        let cube = """
        DOMAIN_MIN 0 0 0
        DOMAIN_MAX 0.5 1.0 1.0
        LUT_1D_SIZE 2
        1 0 0
        0 1 0.5
        """
        let mapped = try await F.render(F.effect("color.applyLUT"),input:picture,params:["cube":.string(cube)],device:device)
        let p = mapped.pixel(4,4)
        #expect(abs(p.x-51) <= 1 && abs(p.y-102) <= 1 && abs(p.z-26) <= 1 && p.w == 128)
        let color = try F.effect("color.applyLUT")
        let entries = (0..<8).map { i in "\(i>>2) \((i>>1)&1) \(i&1)" }.joined(separator:"\n")
        let volume = try await F.render(color,input:picture,params:["cube":.string("LUT_3D_SIZE 2\n"+entries)],device:device)
        let v = volume.pixel(4,4)
        #expect(abs(v.x-51) <= 1 && abs(v.y-102) <= 1 && abs(v.z-38) <= 1 && v.w == 128)
        // A shaper inverts straight RGB before the cube swaps red and blue.
        let combined = "LUT_1D_SIZE 2\nLUT_3D_SIZE 2\n1 1 1\n0 0 0\n" + entries
        let shaped = try await F.render(color, input: picture, params: ["cube": .string(combined)], device: device)
        let q = shaped.pixel(4, 4)
        #expect(abs(q.x-77) <= 1 && abs(q.y-26) <= 1 && abs(q.z-89) <= 1 && q.w == 128)
        #expect(throws: PhasmaError.self) { try CubeTable("LUT_3D_SIZE 2\n0 0 nan") }
        #expect(throws: PhasmaError.self) { try CubeTable("LUT_1D_SIZE 3\n0 0 0\n1 1 1") }

        let base = try await F.render(input:picture,device:device)
        for effect in [try F.effect("distort.displacementMap"),try F.effect("channel.setMatte"),try F.effect("transition.gradientWipe")] {
            let fallback = try await F.render(effect,input:picture,params:F.active(effect.descriptor.id),device:device)
            #expect(fallback.bytes == base.bytes)
        }
    }

    @Test func fractalEvolutionCycleCloses() async throws {
        let device = try RenderDevice.shared()
        let image = try F.Picture(device:device,rect:Rect(x:0,y:0,width:64,height:64)) { _,_ in SIMD4(repeating:1) }
        let effect = try F.effect("generate.fractalNoise")
        let params: EffectValues = ["cycle":.bool(true),"cycleRevolutions":.number(3),"evolution":.number(90)]
        let a = try await F.render(effect,input:image,params:params,device:device)
        var later = params
        later["evolution"] = .number(1170)
        let b = try await F.render(effect,input:image,params:later,device:device)
        #expect(a.deviation(from:b) < 0.0003)
    }
    @Test func medianRanksTheWholeLargeWindow() async throws {
        let device = try RenderDevice.shared()
        let size = Rect(x: 0, y: 0, width: 16, height: 16)
        let picture = try F.Picture(device: device, rect: size) { x, y in
            let sparse = [4, 8, 12]
            let value: Float = sparse.contains(Int(x)) && sparse.contains(Int(y)) ? 0 : 1
            return SIMD4(value, value, value, 1)
        }
        let output = try await F.render(F.effect("noise.median"), input: picture,
                                        params: ["radius": .number(4)], device: device)
        #expect(output.pixel(8, 8) == SIMD4(255, 255, 255, 255))
    }

    @Test func automaticLevelsIgnoreTransparentPixelsAndFitEachChannel() async throws {
        let device = try RenderDevice.shared()
        let rect = Rect(x: 0, y: 0, width: 12, height: 4)
        let picture = try F.Picture(device: device, rect: rect) { x, _ in
            if x < 3 { return .zero }
            let level = Float((Int(x) - 3) / 3)
            return SIMD4(0.25 + 0.25 * level, 0.2 + 0.2 * level, 0.1 + 0.2 * level, 1)
        }
        let effect = try F.effect("color.autoLevels")
        let values: EffectValues = ["blackClip": .number(0), "whiteClip": .number(0)]
        let graded = try await F.render(effect, input: picture, params: values, device: device)
        #expect(graded.pixel(1, 2) == .zero)
        for channel in 0..<3 {
            #expect(graded.pixel(4, 2)[channel] <= 1)
            #expect(abs(graded.pixel(7, 2)[channel] - 128) <= 2)
            #expect(graded.pixel(10, 2)[channel] >= 254)
        }
    }

}
