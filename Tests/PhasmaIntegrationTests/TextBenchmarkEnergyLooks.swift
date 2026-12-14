import CoreGraphics
import Foundation
import ImageIO
import PhasmaCore
import PhasmaEval
import Testing
import UniformTypeIdentifiers
@testable import PhasmaEngine
import PhasmaRender

@Suite(.serialized)
struct TextBenchmarkEnergyLooks {
    enum Source {
        case text, openPath, mask, line, ellipse
    }

    struct Look {
        var name: String
        var source: Source
        var numbers: [String: Double] = [:]
        var choices: [String: Int] = [:]
        var ink: RGBAColor? = nil
        var glow: RGBAColor? = nil
    }

    private let looks = [
        Look(name: "neon", source: .text, numbers: [
            "coreSize": 5, "glowIntensity": 95, "glowSpread": 70, "glowBias": 0.85,
            "glow4Intensity": 135,
        ], glow: RGBAColor(red: 1, green: 0.075, blue: 0.44)),
        Look(name: "electric", source: .text, numbers: [
            "coreSize": 2.8, "coreDistortion": 17, "coreNoiseScale": 32, "coreNoiseSpeed": 1.1,
            "glowDistortion": 6, "glowNoiseScale": 34, "glowNoiseSpeed": 0.9,
            "glowIntensity": 135, "glowSpread": 49, "glowBias": 1.1, "flickerAmount": 30, "flickerSpeed": 5,
        ], choices: ["coreNoiseType": 1], glow: RGBAColor(red: 0.08, green: 0.53, blue: 1)),
        Look(name: "fire", source: .mask, numbers: [
            "coreSize": 3, "coreDistortion": 8, "coreNoiseScale": 26, "coreNoiseSpeed": 0.75,
            "glowDistortion": 63, "glowNoiseScale": 54, "glowNoiseSpeed": 0.7, "glowDistortionAngle": -90,
            "glowIntensity": 270, "glowSpread": 63, "glowBias": 1.4, "flickerAmount": 20, "flickerSpeed": 4,
        ], choices: ["coreNoiseType": 2, "glowNoiseType": 2],
             ink: RGBAColor(red: 1, green: 0.85, blue: 0.45), glow: RGBAColor(red: 1, green: 0.29, blue: 0.025)),
        Look(name: "plasma", source: .openPath, numbers: [
            "coreSize": 12, "coreDistortion": 8, "coreNoiseScale": 104, "coreNoiseSpeed": 0.45,
            "glowDistortion": 42, "glowNoiseScale": 72, "glowNoiseSpeed": 0.55,
            "glowIntensity": 165, "glowSpread": 94, "glowBias": 0.65, "startTaper": 12, "endTaper": 20,
        ], choices: ["glowNoiseType": 1], glow: RGBAColor(red: 0.51, green: 0.17, blue: 1)),
        Look(name: "laser", source: .line, numbers: [
            "coreSize": 16, "glowIntensity": 155, "glowSpread": 69, "glowBias": 1.05,
            "startTaper": 15, "endTaper": 26,
        ], glow: RGBAColor(red: 0.08, green: 1, blue: 0.38)),
        Look(name: "portal", source: .ellipse, numbers: [
            "coreSize": 4, "coreDistortion": 9, "coreNoiseScale": 50, "coreNoiseSpeed": 0.7,
            "glowDistortion": 76, "glowNoiseScale": 73, "glowNoiseSpeed": 0.65,
            "glowIntensity": 230, "glowSpread": 79, "glowBias": 0.78, "glow3Intensity": 135, "flickerAmount": 14,
        ], choices: ["coreNoiseType": 1, "glowNoiseType": 1],
             ink: RGBAColor(red: 0.76, green: 0.94, blue: 1), glow: RGBAColor(red: 0.16, green: 0.64, blue: 1)),
    ]

    @Test func energyLookPictures() async throws {
        guard let directory = ProcessInfo.processInfo.environment["PHASMA_ENERGY_PICTURES"] else { return }
        let services = try EngineServices()
        let descriptor = try #require(EffectCatalog.descriptor(for: "generate.energy"))
        let base = Look(name: "default", source: .text)
        for plate in ["black", "grey", "gradient", "display-grey"] {
            let frame = try await frames(base, descriptor: descriptor, services: services, plate: plate, times: [18])[0]
            try write(frame, name: "default-\(plate)", directory: directory)
        }
        for look in looks {
            let frame = try await frames(look, descriptor: descriptor, services: services, times: [18])[0]
            try write(frame, name: look.name, directory: directory)
            if look.name == "fire" || look.name == "electric" {
                var title = look
                title.source = look.name == "fire" ? .text : .openPath
                let variant = try await frames(title, descriptor: descriptor, services: services, times: [18])[0]
                try write(variant, name: look.name + "-alternate-source", directory: directory)
            }
        }
        for look in looks where look.numbers["glowDistortion"] != nil {
            for seed in [1, 23] {
                var variant = look
                variant.numbers["seed"] = Double(seed)
                let images = try await frames(variant, descriptor: descriptor, services: services,
                                              times: Array(0..<30), scale: 0.5)
                let sheet = try contactSheet(images)
                try write(sheet, name: "\(look.name)-seed-\(seed)-30fps", directory: directory)
            }
        }
    }

    private func frames(_ look: Look, descriptor: EffectDescriptor, services: EngineServices, plate: String = "black",
                        times: [Int], scale: Double = 1) async throws -> [CGImage] {
        var comp = Composition(name: look.name, size: .hd1080, frameRate: .fps30, duration: MediaTime(seconds: 2))
        comp.blendDomain = plate == "display-grey" ? .display : .linear
        var effect = descriptor.makeInstance()
        effect.params["composite"] = AnimatedProperty(.choice(1))
        for (id, value) in look.numbers { effect.params[id] = .number(value) }
        for (id, value) in look.choices { effect.params[id] = AnimatedProperty(.choice(value)) }
        if let ink = look.ink { effect.params["coreColor"] = .color(ink) }
        if let glow = look.glow { effect.params["glowColor"] = .color(glow) }
        let wave = BezierPath(vertices: [
            PathVertex(Vec2(-558, 115), outTangent: Vec2(189, -8)),
            PathVertex(Vec2(-230, -75), inTangent: Vec2(-147, -11), outTangent: Vec2(152, 11)),
            PathVertex(Vec2(147, 75), inTangent: Vec2(-141, -7), outTangent: Vec2(128, 7)),
            PathVertex(Vec2(534, -110), inTangent: Vec2(-168, 10)),
        ], isClosed: false)
        var subject: Layer
        switch look.source {
        case .text:
            let style = TextStyle(fontName: "HelveticaNeue-Bold", fontSize: 200, fillColor: .white)
            subject = Layer.text(TextDocument(text: "ENERGY", style: style, justification: .center),
                                 position: Vec2(960, 614), in: comp)
        case .ellipse:
            let ellipse = ShapeItem(type: .ellipse, properties: ["size": .vec2(460, 615)])
            subject = Layer.shape(.simple(ellipse, fill: .white), in: comp)
        case .openPath:
            let path = ShapeItem(type: .path, properties: ["path": AnimatedProperty(.path(wave))])
            subject = Layer.shape(.simple(path, fill: nil, stroke: .white), in: comp)
        case .mask:
            subject = Layer.solid(color: .clear, size: PixelSize(width: 160, height: 160), in: comp)
            subject.transform = LayerTransform(position: Vec2(960, 555))
            subject.masks = [Mask(path: wave, mode: .none)]
            effect.params["coreSource"] = AnimatedProperty(.choice(1))
        case .line:
            subject = Layer.solid(color: .clear, size: PixelSize(width: 160, height: 160), in: comp)
            subject.transform = LayerTransform(position: Vec2(960, 540))
            effect.params["coreSource"] = AnimatedProperty(.choice(2))
            effect.params["startPoint"] = .vec2(-615, 146)
            effect.params["endPoint"] = .vec2(607, -151)
        }
        subject.effects = [effect]
        comp.layers = [subject]

        if plate == "gradient" {
            let ramp = try #require(EffectCatalog.descriptor(for: "generate.fourColorGradient"))
            var setting = ramp.makeInstance()
            let points = [Vec2(0, 0), Vec2(1_920, 40), Vec2(580, 837), Vec2(1_815, 935)]
            let colors = [RGBAColor(red: 0.09, green: 0.17, blue: 0.26), RGBAColor(red: 0.56, green: 0.38, blue: 0.29),
                          RGBAColor(red: 0.28, green: 0.3, blue: 0.23), RGBAColor(red: 0.06, green: 0.1, blue: 0.16)]
            for i in 0..<4 {
                setting.params["point\(i + 1)"] = .vec2(points[i].x, points[i].y)
                setting.params["color\(i + 1)"] = .color(colors[i])
            }
            var solid = Layer.solid(color: .white, in: comp)
            solid.effects = [setting]
            comp.layers.append(solid)
        }

        var project = Project()
        project.compositions = [comp]
        let evaluator = services.mediaPlanning(for: project).evaluator(for: project)
        var result: [CGImage] = []
        for i in times {
            let plan = try #require(evaluator.plan(comp.id, RenderRequest(time: comp.frameRate.time(ofFrame: i), scale: scale)))
            let path = try #require(plan.layers.last?.centerSample.effects.first?.params["contours"]?.path)
            #expect(path.vertexCount > 1)
            let background = plate.hasSuffix("grey") ? RGBAColor(red: 0.45, green: 0.45, blue: 0.45) : .black
            let frame = try await services.compositor.render(plan, sources: SourceFrames(), options: RenderOptions(background: background))
            result.append(try #require(PixelBuffers.cgImage(from: frame.pixelBuffer)))
        }
        return result
    }

    private func contactSheet(_ images: [CGImage]) throws -> CGImage {
        let columns = 6, width = 256, height = 144
        let rows = (images.count + columns - 1) / columns
        let context = try #require(CGContext(data: nil, width: columns * width, height: rows * height, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.interpolationQuality = .high
        for (n, image) in images.enumerated() {
            let x = n % columns * width, y = (rows - 1 - n / columns) * height
            context.draw(image, in: CGRect(x: x, y: y, width: width, height: height))
        }
        return try #require(context.makeImage())
    }

    private func write(_ image: CGImage, name: String, directory: String) throws {
        let url = URL(fileURLWithPath: directory).appendingPathComponent(name + ".png")
        let output = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, image, nil)
        #expect(CGImageDestinationFinalize(output))
    }
}
