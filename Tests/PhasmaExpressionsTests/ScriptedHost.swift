import Foundation
import PhasmaCore
import PhasmaExpressions

struct ScriptedHost: ExpressionHostMetadata, Sendable {
    static let mainID = UUID()
    static let altID = UUID()
    static let nullID = UUID()
    static let followerID = UUID()
    static let titleID = UUID()
    static let effectID = UUID()
    static let maskID = UUID()
    static let shapeID = UUID()
    static let rotation = address(.rotation)
    static let position = address(.position)
    static let sourceText = address(.sourceText, layer: titleID)

    static func address(_ path: PropertyPath, layer: UUID = followerID) -> PropertyAddress {
        PropertyAddress(compositionID: mainID, layerID: layer, path: path)
    }

    func composition(_ id: UUID) -> ExpressionComposition? {
        if id == Self.mainID {
            return ExpressionComposition(compositionID: id, name: "Main", width: 1920, height: 1080,
                                         duration: 12, frameDuration: 1 / 30, layerCount: 3)
        }
        if id == Self.altID {
            return ExpressionComposition(compositionID: id, name: "Alt", width: 640, height: 360,
                                         duration: 4, frameDuration: 1 / 24, layerCount: 0)
        }
        return nil
    }

    func composition(named name: String) -> ExpressionComposition? {
        switch name {
        case "Main": composition(Self.mainID)
        case "Alt": composition(Self.altID)
        default: nil
        }
    }

    func layer(in compositionID: UUID, index: Int) -> ExpressionLayer? {
        guard compositionID == Self.mainID, (1...3).contains(index) else { return nil }
        let ids = [Self.nullID, Self.followerID, Self.titleID]
        let names = ["Null 1", "Follower", "Title"]
        return ExpressionLayer(compositionID: compositionID, layerID: ids[index - 1], name: names[index - 1],
                               index: index, inPoint: 0, outPoint: 10, startTime: -1,
                               width: index == 3 ? 400 : 100, height: index == 3 ? 160 : 80, hasParent: index == 2)
    }

    func layer(in compositionID: UUID, named name: String) -> ExpressionLayer? {
        (1...3).lazy.compactMap { layer(in: compositionID, index: $0) }.first { $0.name == name }
    }

    func parent(of layer: ExpressionLayer) -> ExpressionLayer? {
        layer.hasParent ? self.layer(in: layer.compositionID, index: 1) : nil
    }

    func property(of layer: ExpressionLayer, steps: [String]) -> PropertyAddress? {
        let names = steps.map { $0.lowercased().replacingOccurrences(of: " ", with: "") }
        let path: PropertyPath
        switch names {
        case ["transform", "position"]: path = .position
        case ["transform", "scale"]: path = .scale
        case ["transform", "anchorpoint"]: path = .anchorPoint
        case ["transform", "rotation"]: path = .rotation
        case ["transform", "opacity"]: path = .opacity
        case ["timemap"], ["timeremap"]: path = .timeRemap
        case ["text", "sourcetext"] where layer.layerID == Self.titleID: path = .sourceText
        case ["effects", "glow", "radius"], ["effects", "glow", "1"],
             ["effects", "1", "1"], ["effects", "1", "radius"]:
            path = PropertyPath("effects").appending(Self.effectID).appending("radius")
        case ["masks", "mask1", "opacity"], ["masks", "1", "opacity"]:
            path = PropertyPath("masks").appending(Self.maskID).appending("opacity")
        case ["contents", "rect", "size"], ["contents", "rect", "fill", "size"]:
            path = PropertyPath("contents").appending(Self.shapeID).appending("size")
        default: return nil
        }
        return PropertyAddress(compositionID: layer.compositionID, layerID: layer.layerID, path: path)
    }

    func value(of address: PropertyAddress, at time: Double, preExpression: Bool) throws -> PropertyValue? {
        switch address.path {
        case .rotation:
            if !preExpression, address.layerID == Self.nullID { return .number(1000 + time) }
            return .number(max(0, min(60, time < 2 ? time * 10 : 20 + (time - 2) * 20)))
        case .position:
            if address.layerID == Self.nullID { return .vec2(Vec2(100 + time * 10, 200 + time * 20)) }
            return .vec2(Vec2(time * 5, time * 12))
        case .scale: return .vec2(Vec2(100, 100))
        case .anchorPoint: return .vec2(Vec2(50, 40))
        case .opacity: return .number(75)
        case .sourceText: return .text(TextDocument(text: "Original"))
        case .timeRemap: return .number(max(0, min(2, time / 2)))
        default:
            if address.path.last == "radius" { return .number(12 + time) }
            if address.path.last == "opacity" { return .number(90) }
            if address.path.last == "size" { return .vec2(Vec2(60, 80)) }
            return nil
        }
    }

    func velocity(of address: PropertyAddress, at time: Double) throws -> [Double] {
        switch address.path {
        case .position: address.layerID == Self.nullID ? [10, 20] : [5, 12]
        case .rotation: [time <= 2 ? 10 : 20]
        case .timeRemap: [0.5]
        default: [0]
        }
    }

    func keys(of address: PropertyAddress) -> [ExpressionKey] {
        switch address.path {
        case .rotation:
            [ExpressionKey(index: 1, time: 0, value: .number(0)),
             ExpressionKey(index: 2, time: 2, value: .number(20)),
             ExpressionKey(index: 3, time: 4, value: .number(60))]
        case .timeRemap:
            [ExpressionKey(index: 1, time: 0, value: .number(0)),
             ExpressionKey(index: 2, time: 4, value: .number(2))]
        default: []
        }
    }

    func layerToComposition(_ layer: ExpressionLayer, at time: Double) throws -> Matrix4 {
        Matrix4.translation(Vec3(10 + time, 20, 0)) * Matrix4.scale(Vec3(2, 3, 1))
    }

    func expressionLayerToWorld(_ layer: ExpressionLayer, at time: Double) throws -> Matrix4? {
        Matrix4.translation(Vec3(30 + time, 40, 5))
    }

    func sourceRect(of layer: ExpressionLayer, at time: Double) throws -> Rect {
        Rect(x: -10, y: -5, width: layer.width + time, height: layer.height)
    }

    func markers(of layer: ExpressionLayer?, in compositionID: UUID) -> [ExpressionKey] {
        if layer == nil {
            [ExpressionKey(index: 1, time: 1, value: .string("intro")),
             ExpressionKey(index: 2, time: 6, value: .string("outro"))]
        } else {
            [ExpressionKey(index: 1, time: 2, value: .string("beat"))]
        }
    }

    func expressionBackground(in compositionID: UUID) -> RGBAColor? {
        RGBAColor(red: 0.25, green: 0.5, blue: 0.75, alpha: 1)
    }

    func expressionTimeDisplay(in compositionID: UUID) -> ExpressionTimeDisplay? {
        ExpressionTimeDisplay(startTime: 1)
    }

    var expressionColorDepth: Int? { 16 }

    func expressionPropertyMetadata(in layer: ExpressionLayer, steps: [String]) -> ExpressionPropertyMetadata? {
        switch steps.last?.lowercased() {
        case "rotation": .init(name: "Rotation", index: 4)
        case "transform": .init(name: "Transform", index: 1)
        case "position": .init(name: "Position", index: 2)
        default: nil
        }
    }
}
