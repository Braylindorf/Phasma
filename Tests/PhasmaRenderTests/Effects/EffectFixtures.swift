import CoreVideo
import Foundation
import Metal
import PhasmaCore
import Testing
@testable import PhasmaRender

enum EffectFixtures {
    static let mapID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))
    static let cube = "LUT_1D_SIZE 2\n1 0 0\n0 1 0.45"
    static let rect = Rect(x: -32, y: -32, width: 384, height: 304)

    static func effect(_ id: String) throws -> any LayerEffect {
        try #require(LayerEffects.effect(for:id))
    }

    static func active(_ id: String, benchmark: Bool = false) -> EffectValues {
        switch id {
        case "blur.gaussian": ["radius": .number(benchmark ? 50 : 4)]
        // Energy draws along paths the evaluator supplies: give it one, with distortion moving in time.
        case "generate.energy":
            ["contours": .path(BezierPath(vertices: [PathVertex(Vec2(20, 40)), PathVertex(Vec2(300, 200))], isClosed: false)),
             "coreDistortion": .number(6), "coreNoiseSpeed": .number(2)]
        case "blur.fastBox": ["radius": .number(5)]
        case "blur.vector": ["field": .choice(1), "strength": .number(180)]
        case "distort.meshWarp", "distort.bezierWarp":
            ["point5": .vec2(Vec2(30, -22)), "point6": .vec2(Vec2(24, 21)), "point10": .vec2(Vec2(23, -16)),
             "point0": .vec2(Vec2(18, 24)), "point15": .vec2(Vec2(-8, -16))]
        case "blur.directional": ["length": .number(20)]
        case "blur.radial": ["amount": .number(24)]
        case "blur.cameraLens": ["radius": .number(7)]
        case "blur.sharpen": ["amount": .number(100), "radius": .number(3)]
        case "blur.bilateral": ["radius": .number(8)]
        case "blur.compound", "blur.cameraLensMap": ["map": .layer(mapID)]
        case "stylize.texturize": ["texture": .layer(mapID), "depth": .number(12)]
        case "color.selectiveColor": ["colors": .choice(7), "cyan": .number(42), "black": .number(14)]
        case "keying.keylight": ["screen": .color(RGBAColor(red:0.1,green:0.85,blue:0.18))]
        case "color.brightnessContrast": ["brightness": .number(20)]
        case "color.curves": ["rgb": .curve([CurvePoint(x:0,y:0),CurvePoint(x:0.5,y:0.72),CurvePoint(x:1,y:1)])]
        case "color.levels": ["rgbGamma": .number(1.6), "bInputWhite": .number(80)]
        case "color.hueSaturation": ["hue": .number(75)]
        case "color.exposure", "color.lumetri": ["exposure": .number(1.3)]
        case "color.balance": ["shadowRed": .number(35), "midBlue": .number(22)]
        case "color.vibrance": ["vibrance": .number(70)]
        case "color.gammaPedestalGain": ["gain": .vec3(Vec3(1.5,0.9,1.15))]
        case "color.channelMixer": ["red": .vec3(Vec3(0,100,0))]
        case "color.applyLUT": ["cube": .string(cube)]
        case "color.changeToColor": ["from": .color(RGBAColor(red:0.1,green:0.85,blue:0.18))]
        case "generate.particles":
            ["particlesOnly": .bool(true), "emitter": .vec2(Vec2(160, 140)), "birthRate": .number(125),
             "startSize": .number(12), "spread": .number(130)]
        case "generate.fractalNoise": ["animate": .bool(true)]
        case "generate.circle", "generate.ellipse": ["composite": .bool(false)]
        case "stylize.strobeLight": ["period": .number(2), "duration": .number(0.75)]
        case "stylize.glow": ["radius": .number(benchmark ? 12 : 6), "intensity": .number(140)]
        case "distort.transform": ["anchor": .vec2(Vec2(160,120)), "position": .vec2(Vec2(177,95)), "rotation": .number(12)]
        case "distort.cornerPin": [
            "upperLeft": .vec2(Vec2(22,12)), "upperRight": .vec2(Vec2(272,40)),
            "lowerLeft": .vec2(Vec2(45,227)), "lowerRight": .vec2(Vec2(313,214)),
        ]
        case "distort.offset": ["x": .number(36), "y": .number(14)]
        case "distort.opticsCompensation": ["fov": .number(95)]
        case "distort.displacementMap": ["map": .layer(mapID)]
        case "channel.setMatte": ["matte": .layer(mapID), "channel": .choice(4)]
        case "transition.gradientWipe": ["gradient": .layer(mapID), "completion": .number(50)]
        case "matte.simpleChoker": ["choke": .number(5)]
        case "channel.minimax": ["radius": .number(5)]
        case "channel.setChannels": ["source": .layer(mapID), "red": .choice(1)]
        case "channel.shiftChannels": ["red": .choice(2), "blue": .choice(0)]
        case "channel.removeColorMatting": ["background": .color(.white)]
        case "channel.alphaLevels": ["gamma": .number(0.5)]
        case "noise.median", "noise.dustScratches": ["radius": .number(4)]
        default:
            id.hasPrefix("transition.") ? ["completion": .number(50)] : [:]
        }
    }

    static func neutral(_ id: String) -> EffectValues {
        switch id {
        case "generate.particles": ["birthRate": .number(0)]
        case "distort.meshWarp", "distort.bezierWarp": [:]
        case "blur.unsharpMask": ["amount": .number(0)]
        case "generate.fill", "generate.stroke", "perspective.dropShadow", "perspective.radialShadow", "text.timecode", "text.numbers":
            ["opacity": .number(0)]
        case "matte.matteChoker": ["choke": .number(0), "softness": .number(0), "choke2": .number(0), "softness2": .number(0)]
        case "stylize.glow", "stylize.energyHalo": ["intensity": .number(0)]
        case "color.curves", "color.applyLUT", "blur.gaussian", "blur.fastBox", "blur.cameraLens", "channel.minimax", "matte.simpleChoker",
             "channel.setMatte", "transition.gradientWipe", "distort.displacementMap":
            [:]
        default: ["blend": .number(100)]
        }
    }

    struct Picture {
        let texture: any MTLTexture
        let size: PixelSize
        let rect: Rect
        let scale: Double

        init(_ frame: VideoFrame, device: RenderDevice, rect: Rect) throws {
            texture = try device.makeTexture(from: frame)
            size = frame.size
            self.rect = rect
            scale = 1
        }

        init(device: RenderDevice, rect: Rect, scale: Double = 1,
             pixels: (Double, Double) -> SIMD4<Float>) throws {
            let width = Int((rect.width*scale).rounded()), height = Int((rect.height*scale).rounded())
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba16Float,width:width,height:height,mipmapped:false)
            d.storageMode = .shared
            d.usage = .shaderRead
            texture = try #require(device.device.makeTexture(descriptor:d))
            size = PixelSize(width:width,height:height)
            self.rect = rect
            self.scale = scale
            let data = (0..<(width*height)).map { i in
                let p = pixels(rect.x+(Double(i%width)+0.5)/scale,rect.y+(Double(i/width)+0.5)/scale)
                return SIMD4(Float16(p.x),Float16(p.y),Float16(p.z),Float16(p.w))
            }
            let target = texture
            data.withUnsafeBytes { bytes in
                if let ptr = bytes.baseAddress {
                    target.replace(region:MTLRegionMake2D(0,0,width,height),mipmapLevel:0,withBytes:ptr,bytesPerRow:width*8)
                }
            }
        }
    }

    static func sample(x: Double, y: Double) -> SIMD4<Float> {
        guard x >= 0, x < 320, y >= 0, y < 240 else { return .zero }
        let field = Float(0.25+0.6*x/320)
        var rgb = SIMD3<Float>(0.55*field,0.8*field,field)
        var alpha: Float = 1
        if hypot(x-100,y-84) < 43 { rgb = SIMD3(0.99,0.93,0.48) }
        if x > 165 && x < 258 && y > 37 && y < 125 { rgb = SIMD3(0.1,0.85,0.18) }
        if x > 44 && x < 140 && y > 126 && y < 183 {
            rgb = Int(x/8+y/8)%2 == 0 ? SIMD3(0.95,0.23,0.13) : SIMD3(0.35,0.12,0.2)
            alpha = 0.68
        }
        if x > 170 && y > 142 && y < 209 {
            rgb = SIMD3(0.93,0.3,0.59)
            alpha = Float(min(1,(x-170)/80))
        }
        return SIMD4(rgb.x*alpha,rgb.y*alpha,rgb.z*alpha,alpha)
    }

    static func encode(_ effect: (any LayerEffect)?, input: Picture, map: Picture? = nil, params: EffectValues = [:],
                       time: MediaTime, in context: EffectContext) throws -> any MTLTexture {
        context.layerRect = input.rect
        context.layerTime = time
        context.compositionSize = input.size
        guard let effect else { return input.texture }
        if let mapped = effect as? any LayerInputEffect {
            return try mapped.render(input.texture,layerInput:map?.texture,params:params,in:context)
        }
        return try effect.render(input.texture,params:params,in:context)
    }

    static func render(_ effect: (any LayerEffect)? = nil, input: Picture, map: Picture? = nil,
                       params: EffectValues = [:], time: MediaTime = .zero, device: RenderDevice) async throws -> Image {
        let frame = try await device.renderFrame(size:input.size,renderScale:input.scale,time:time) { context in
            try encode(effect,input:input,map:map,params:params,time:time,in:context)
        }
        #expect(frame.size == input.size)
        return try Image(frame)
    }

    struct Image {
        let size: PixelSize
        let bytes: [UInt8]

        init(_ frame: VideoFrame) throws {
            let buffer = frame.pixelBuffer
            size = frame.size
            CVPixelBufferLockBaseAddress(buffer,.readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer,.readOnly) }
            let base = try #require(CVPixelBufferGetBaseAddress(buffer))
            let stride = CVPixelBufferGetBytesPerRow(buffer)
            bytes = (0..<frame.size.height).flatMap { y in
                UnsafeRawBufferPointer(start:base.advanced(by:y*stride),count:frame.size.width*4)
            }
        }

        func pixel(_ x: Int, _ y: Int) -> SIMD4<Int> {
            let i = (size.width*y+x)*4
            return SIMD4(Int(bytes[i+2]),Int(bytes[i+1]),Int(bytes[i]),Int(bytes[i+3]))
        }

        func at(_ x: Int, _ y: Int, rect: Rect = EffectFixtures.rect, scale: Double = 1) -> SIMD4<Int> {
            pixel(Int((Double(x)-rect.x)*scale),Int((Double(y)-rect.y)*scale))
        }

        func deviation(from reference: Image, reducedBy factor: Int = 1) -> Double {
            var distance = 0.0
            for y in 0..<size.height {
                for x in 0..<size.width {
                    let p = pixel(x,y)
                    var total = SIMD4<Int>.zero
                    for j in 0..<factor {
                        for i in 0..<factor { total &+= reference.pixel(x*factor+i,y*factor+j) }
                    }
                    let n = factor*factor
                    for channel in 0..<4 {
                        distance += abs(Double(p[channel])-Double(total[channel])/Double(n))
                    }
                }
            }
            return distance/Double(bytes.count)/255
        }

        func hasCleanTransparentPixels() -> Bool {
            stride(from:0,to:bytes.count,by:4).allSatisfy { i in
                bytes[i+3] != 0 || max(bytes[i],bytes[i+1],bytes[i+2]) <= 1
            }
        }
    }
}
