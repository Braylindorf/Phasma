import Foundation
import PhasmaCore
import Testing
@testable import PhasmaRender

enum EnergyFixture {
    static func line(_ a: Vec2, _ b: Vec2) -> BezierPath {
        BezierPath(vertices: [PathVertex(a), PathVertex(b)], isClosed: false)
    }

    static let cusp = BezierPath(contours: [
        BezierPath.ellipse(in: Rect(x: 32, y: 27, width: 82, height: 77)).contours[0],
        BezierPath.ellipse(in: Rect(x: 50, y: 42, width: 46, height: 42)).contours[0],
        PathContour(vertices: [
            PathVertex(Vec2(128, 102), outTangent: Vec2(23, -45)),
            PathVertex(Vec2(220, 55), inTangent: Vec2(-50, -50)),
            PathVertex(Vec2(163, 91)),
            PathVertex(Vec2(261, 125), inTangent: Vec2(-37, 43)),
        ], isClosed: false),
    ])

    /// Original block letterforms with Bézier counters, offset in layer coordinates.
    static func title(multiplier: Double = 1) -> BezierPath {
        func shape(_ x: Double, _ y: Double, _ w: Double, _ h: Double, oval: Bool = false) -> PathContour {
            let r = Rect(x: x, y: y, width: w, height: h)
            return (oval ? BezierPath.ellipse(in: r) : BezierPath.rectangle(r)).contours[0]
        }
        func polygon(_ points: [(Double, Double)]) -> PathContour {
            PathContour(vertices: points.map { PathVertex(x: $0.0, y: $0.1) })
        }
        let contours = [
            shape(0, 0, 121, 174, oval: true), shape(28, 30, 65, 114, oval: true),
            polygon([(148, 0), (229, 0), (261, 22), (261, 81), (231, 103), (270, 174),
                     (235, 174), (197, 105), (179, 105), (179, 174), (148, 174)]),
            shape(179, 26, 51, 53),
            polygon([(295, 0), (369, 0), (402, 19), (402, 68), (383, 84), (409, 101),
                     (409, 151), (379, 174), (295, 174)]),
            shape(325, 25, 48, 45), shape(325, 102, 54, 46),
            shape(441, 0, 29, 174),
            polygon([(492, 0), (621, 0), (621, 29), (571, 29), (571, 174),
                     (541, 174), (541, 29), (492, 29)]),
        ]
        return BezierPath(contours: contours.map { contour in
            PathContour(vertices: contour.vertices.map {
                PathVertex(($0.point + Vec2(169, 184)) * multiplier,
                           inTangent: $0.inTangent * multiplier, outTangent: $0.outTangent * multiplier)
            })
        })
    }
}

@Suite(.serialized)
struct EnergyPictures {
    @Test func energyContactSheets() async throws {
        guard ProcessInfo.processInfo.environment["PHASMA_PICTURE_DIR"] != nil else { return }
        let compositor = try Compositor()
        compositor.setLayerCacheBudget(bytes: 0)
        let black = RGBAColor.black
        let grey = RGBAColor(red: 0.45, green: 0.45, blue: 0.45)
        let title = EnergyFixture.title()
        let baseSize = PixelSize(width: 960, height: 540)

        func picture(_ name: String, path: BezierPath = title, params: EffectValues = [:], background: RGBAColor = black,
                     scale: Double = 1, size: PixelSize = baseSize, bounds: Rect? = nil) async throws {
            var values = params
            values["contours"] = .path(path)
            let base = bounds ?? Rect(x: 0, y: 0, width: Double(size.width), height: Double(size.height))
            var layer = PlanBuilder.solid(.clear, base)
            layer.samples[0].contentKey = .empty
            layer.samples[0].layerTime = MediaTime(seconds: 0.74)
            layer.samples[0].effects = [PlannedEffect(instanceID: UUID(), typeID: EnergyEffect.id, params: values)]
            let plan = PlanBuilder.plan([layer], scale: scale, size: size)
            let result = try await compositor.render(plan, sources: SourceFrames(), options: RenderOptions(background: background))
            try TextRenderFixture.writePNG(result, "energy-" + name)
        }

        try await picture("default-black")
        try await picture("default-grey", background: grey)
        try await picture("neon", params: [
            "coreSize": .number(5), "glowIntensity": .number(120), "glowSpread": .number(70),
            "glowColor": .color(RGBAColor(red: 1, green: 0.24, blue: 0.61)),
        ])
        try await picture("electric", params: [
            "coreDistortion": .number(6), "coreNoiseType": .choice(1), "coreNoiseScale": .number(21),
            "glowDistortion": .number(9), "glowIntensity": .number(140), "glowSpread": .number(48),
            "glow2Intensity": .number(155), "flickerAmount": .number(23),
        ])
        try await picture("fire", params: [
            "coreSize": .number(6), "coreColor": .color(RGBAColor(red: 1, green: 0.87, blue: 0.53)),
            "glowColor": .color(RGBAColor(red: 1, green: 0.24, blue: 0.04)), "glowIntensity": .number(175),
            "coreDistortion": .number(5), "coreNoiseType": .choice(2), "glowDistortion": .number(18),
            "glowNoiseType": .choice(2), "glowNoiseScale": .number(36), "flickerAmount": .number(19),
        ])
        try await picture("plasma", params: [
            "coreSize": .number(9), "glowDistortion": .number(25), "glowNoiseType": .choice(1),
            "glowIntensity": .number(145), "glowSpread": .number(95), "glowBias": .number(0.7),
            "glowColor": .color(RGBAColor(red: 0.56, green: 0.43, blue: 1)),
        ])
        try await picture("laser", path: EnergyFixture.line(Vec2(120, 340), Vec2(810, 181)), params: [
            "coreSource": .choice(2), "coreSize": .number(9), "endTaper": .number(28), "startTaper": .number(8),
            "glowColor": .color(RGBAColor(red: 0.13, green: 1, blue: 0.5)), "glowIntensity": .number(290),
            "glowSpread": .number(55),
        ])
        for percent in [0, 30, 70, 100] {
            try await picture("trim-\(percent)", params: ["endOffset": .number(Double(percent)), "trimOrder": .choice(1)])
        }
        let tapered = BezierPath(vertices: [
            PathVertex(Vec2(143, 346), outTangent: Vec2(211, -184)),
            PathVertex(Vec2(799, 161), inTangent: Vec2(-241, 142)),
        ], isClosed: false)
        try await picture("tapers", path: tapered, params: [
            "coreSize": .number(21), "startTaper": .number(32), "endTaper": .number(43), "glowSpread": .number(84),
        ])
        try await picture("outside", path: EnergyFixture.line(Vec2(23, 105), Vec2(690, 105)),
                          params: ["coreSize": .number(6)], bounds: Rect(x: 116, y: 144, width: 80, height: 60))
        try await picture("uhd", path: EnergyFixture.title(multiplier: 4),
                          params: ["coreSize": .number(12), "glowSpread": .number(192)], size: .uhd4K)
        try await picture("half", scale: 0.5)
        try await picture("quarter", scale: 0.25)
    }
}
