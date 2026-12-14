import Foundation
import PhasmaCore
import PhasmaExpressions
import Testing

@Suite struct SeparateDimensionsExpressionTests {
    @Test func dimensionNamesResolveAcrossGlobalThisLayerAndCompLookups() throws {
        #expect(ExpressionProgram.supportedGlobals.contains("xPosition"))
        #expect(ExpressionProgram.supportedGlobals.contains("yPosition"))
        #expect(ExpressionProgram.supportedGlobals.contains("zPosition"))

        let host = SeparatedScriptedHost()
        let xContext = ExpressionContext(address: ScriptedHost.address(.xPosition), time: 2, value: .number(10))
        func eval(_ source: String, context: ExpressionContext = xContext) throws -> PropertyValue {
            try ExpressionProgram(source: source).evaluate(context, host: host)
        }

        // Bare own dimension reads pre-expression context.value; sibling dimensions read host.
        #expect(try eval("xPosition + yPosition + zPosition") == .number(10 + 40 + 60))
        #expect(try eval("thisLayer.transform.yPosition + thisLayer.zPosition") == .number(100))
        #expect(try eval(#"thisComp.layer("Null 1").transform.xPosition + thisComp.layer(1).yPosition"#) == .number(120 + 240))
        #expect(try eval("transform.xPosition.valueAtTime(3) + transform.yPosition.velocity + transform.yPosition.speed") == .number(35 + 20 + 20))
        #expect(try eval("numKeys + key(1).value + key(2).time") == .number(2 + 5 + 4))
        #expect(try eval("transform.position[0] + position[1]") == .number(20 + 40))
    }
}

private struct SeparatedScriptedHost: ExpressionHost {
    private let base = ScriptedHost()

    func composition(_ id: UUID) -> ExpressionComposition? { base.composition(id) }
    func composition(named name: String) -> ExpressionComposition? { base.composition(named: name) }
    func layer(in compositionID: UUID, index: Int) -> ExpressionLayer? { base.layer(in: compositionID, index: index) }
    func layer(in compositionID: UUID, named name: String) -> ExpressionLayer? { base.layer(in: compositionID, named: name) }
    func parent(of layer: ExpressionLayer) -> ExpressionLayer? { base.parent(of: layer) }
    func layerToComposition(_ layer: ExpressionLayer, at time: Double) throws -> Matrix4 { try base.layerToComposition(layer, at: time) }
    func sourceRect(of layer: ExpressionLayer, at time: Double) throws -> Rect { try base.sourceRect(of: layer, at: time) }
    func markers(of layer: ExpressionLayer?, in compositionID: UUID) -> [ExpressionKey] { base.markers(of: layer, in: compositionID) }

    func property(of layer: ExpressionLayer, steps: [String]) -> PropertyAddress? {
        let names = steps.map { $0.lowercased().replacingOccurrences(of: " ", with: "") }
        let path: PropertyPath
        switch names {
        case ["transform", "xposition"]: path = .xPosition
        case ["transform", "yposition"]: path = .yPosition
        case ["transform", "zposition"]: path = .zPosition
        default: return base.property(of: layer, steps: steps)
        }
        return PropertyAddress(compositionID: layer.compositionID, layerID: layer.layerID, path: path)
    }

    func value(of address: PropertyAddress, at time: Double, preExpression: Bool) throws -> PropertyValue? {
        switch address.path {
        case .xPosition:
            if address.layerID == ScriptedHost.nullID { return .number(100 + time * 10) }
            return .number(preExpression ? time * 5 : time * 10 + 5)
        case .yPosition:
            if address.layerID == ScriptedHost.nullID { return .number(200 + time * 20) }
            return .number(time * 20)
        case .zPosition:
            return .number(time * 30)
        case .position:
            return .vec3(Vec3(time * 10, time * 20, time * 30))
        default:
            return try base.value(of: address, at: time, preExpression: preExpression)
        }
    }

    func velocity(of address: PropertyAddress, at time: Double) throws -> [Double] {
        switch address.path {
        case .xPosition: [10]
        case .yPosition: [20]
        case .zPosition: [30]
        default: try base.velocity(of: address, at: time)
        }
    }

    func keys(of address: PropertyAddress) -> [ExpressionKey] {
        if address.path == .xPosition {
            return [ExpressionKey(index: 1, time: 0, value: .number(5)),
                    ExpressionKey(index: 2, time: 4, value: .number(25))]
        }
        return base.keys(of: address)
    }
}
