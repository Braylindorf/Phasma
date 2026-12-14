import Foundation
import PhasmaCore
import PhasmaExpressions
import Testing

/// Tests that `PhasmaExpressions` parses and forwards all Round 5 text animation property lookups
/// (`text.animator(...).property(...)`, `text.animator(...).selector(...).property(...)`,
/// `text.outline.*`, sequence & wiggly selector properties) to `ExpressionHost.property(of:steps:)`.
/// Real-host evaluation through `PhasmaEval.Evaluator` is also tested in
/// `Tests/PhasmaIntegrationTests/TextEdgeCaseExpressionTests.swift` because `Package.swift` gives
/// `PhasmaExpressionsTests` only `PhasmaCore` and `PhasmaExpressions`.
@Suite struct TextAnimationExpressionSyntaxTests {
    @Test func expressionInterpreterForwardsAnimatorSelectorAndOutlineSteps() throws {
        let host = TextAnimationScriptedHost()
        func eval(_ source: String, kind: PropertyValue = .number(0)) throws -> PropertyValue {
            let context = ExpressionContext(address: TextAnimationScriptedHost.probeAddress, time: 1.5, value: kind)
            return try ExpressionProgram(source: source).evaluate(context, host: host)
        }

        // Animator positionEm (both direct and AE `.property(...)` forms).
        #expect(try eval(#"thisComp.layer("Title").text.animator("Animator 1").positionEm"#, kind: .vec2(.zero)) == .vec2(Vec2(0.25, 0.8)))
        #expect(try eval(#"thisComp.layer("Title").text.animator("Animator 1").property("Position (em)")"#, kind: .vec2(.zero)) == .vec2(Vec2(0.25, 0.8)))
        #expect(try eval(#"thisComp.layer("Title").text.animator(1).property.positionEm"#, kind: .vec2(.zero)) == .vec2(Vec2(0.25, 0.8)))

        // Sequence selector properties via AE `.selector(...).property(...)` and direct member syntax.
        #expect(try eval(#"thisComp.layer("Title").text.animator("Animator 1").selector("Sequence Selector 1").property("Progress")"#) == .number(42))
        #expect(try eval(#"thisComp.layer("Title").text.animator("Animator 1").selector("Sequence Selector 1").spread"#) == .number(65))
        #expect(try eval(#"thisComp.layer("Title").text.animator("Animator 1").selector("Sequence Selector 1").amount"#) == .number(85))
        #expect(try eval(#"thisComp.layer("Title").text.animator("Animator 1").selector("Sequence Selector 1").dampingRatio"#) == .number(0.4))
        #expect(try eval(#"thisComp.layer("Title").text.animator("Animator 1").selector("Sequence Selector 1").cycles"#) == .number(2.25))

        // Wiggly selector properties.
        #expect(try eval(#"thisComp.layer("Title").text.animator("Animator 1").selector("Wiggly Selector 1").property("Wiggles/Second")"#) == .number(3.5))
        #expect(try eval(#"thisComp.layer("Title").text.animator("Animator 1").selector("Wiggly Selector 1").wigglesSecond"#) == .number(3.5))
        #expect(try eval(#"thisComp.layer("Title").text.animator("Animator 1").selector("Wiggly Selector 1").correlation"#) == .number(40))
        #expect(try eval(#"thisComp.layer("Title").text.animator("Animator 1").selector("Wiggly Selector 1").loopKnots"#) == .number(8))

        // Text outline properties.
        #expect(try eval(#"thisComp.layer("Title").text.outline.start"#) == .number(10))
        #expect(try eval(#"thisComp.layer("Title").text.outline.end"#) == .number(90))
        #expect(try eval(#"thisComp.layer("Title").text.outline.widthEm"#) == .number(0.04))
        #expect(try eval(#"thisComp.layer("Title").text.outline.property("Fill Opacity")"#) == .number(75))
    }
}

private struct TextAnimationScriptedHost: ExpressionHost {
    static let compID = UUID()
    static let titleID = UUID()
    static let probeID = UUID()
    static let animID = UUID()
    static let seqID = UUID()
    static let wigID = UUID()
    static let probeAddress = PropertyAddress(compositionID: compID, layerID: probeID, path: .rotation)

    func composition(_ id: UUID) -> ExpressionComposition? {
        id == Self.compID ? ExpressionComposition(compositionID: id, name: "Main", width: 1920, height: 1080, duration: 5, frameDuration: 1 / 30, layerCount: 2) : nil
    }
    func composition(named name: String) -> ExpressionComposition? { name == "Main" ? composition(Self.compID) : nil }

    func layer(in compositionID: UUID, index: Int) -> ExpressionLayer? {
        guard compositionID == Self.compID else { return nil }
        switch index {
        case 1: return ExpressionLayer(compositionID: compositionID, layerID: Self.titleID, name: "Title", index: 1, inPoint: 0, outPoint: 5, startTime: 0, width: 400, height: 100, hasParent: false)
        case 2: return ExpressionLayer(compositionID: compositionID, layerID: Self.probeID, name: "Probe", index: 2, inPoint: 0, outPoint: 5, startTime: 0, width: 100, height: 100, hasParent: false)
        default: return nil
        }
    }

    func layer(in compositionID: UUID, named name: String) -> ExpressionLayer? {
        (1...2).compactMap { layer(in: compositionID, index: $0) }.first { $0.name == name }
    }

    func parent(of layer: ExpressionLayer) -> ExpressionLayer? { nil }
    func layerToComposition(_ layer: ExpressionLayer, at time: Double) throws -> Matrix4 { .identity }
    func sourceRect(of layer: ExpressionLayer, at time: Double) throws -> Rect { .zero }
    func markers(of layer: ExpressionLayer?, in compositionID: UUID) -> [ExpressionKey] { [] }
    func velocity(of address: PropertyAddress, at time: Double) throws -> [Double] { [0] }
    func keys(of address: PropertyAddress) -> [ExpressionKey] { [] }

    func property(of layer: ExpressionLayer, steps: [String]) -> PropertyAddress? {
        let normalized = steps.map { $0.lowercased().filter { !$0.isWhitespace } }
        let filtered = normalized.filter { $0 != "property" && $0 != "properties" }
        let path: PropertyPath
        if filtered == ["text", "animator", "animator1", "positionem"]
            || filtered == ["text", "animator", "animator1", "position(em)"]
            || filtered == ["text", "animator", "1", "positionem"] {
            path = PropertyPath(["text", "animators"]).appending(Self.animID).appending("positionEm")
        } else if filtered.count == 6, Array(filtered.prefix(5)) == ["text", "animator", "animator1", "selector", "sequenceselector1"] {
            path = PropertyPath(["text", "animators"]).appending(Self.animID).appending("selectors").appending(Self.seqID).appending(filtered[5])
        } else if filtered.count == 6, Array(filtered.prefix(5)) == ["text", "animator", "animator1", "selector", "wigglyselector1"] {
            let prop = filtered[5]
            let mapped = (prop == "wiggles/second" || prop == "wigglessecond") ? "wigglespersecond" : prop
            path = PropertyPath(["text", "animators"]).appending(Self.animID).appending("selectors").appending(Self.wigID).appending(mapped)
        } else if filtered.count == 3, filtered[0] == "text", filtered[1] == "outline" {
            path = PropertyPath(["text", "outline", filtered[2]])
        } else {
            return nil
        }
        return PropertyAddress(compositionID: layer.compositionID, layerID: layer.layerID, path: path)
    }

    func value(of address: PropertyAddress, at time: Double, preExpression: Bool) throws -> PropertyValue? {
        switch address.path.last {
        case "positionEm": .vec2(Vec2(0.25, 0.8))
        case "progress": .number(42)
        case "spread": .number(65)
        case "amount": .number(85)
        case "dampingratio": .number(0.4)
        case "cycles": .number(2.25)
        case "wigglespersecond": .number(3.5)
        case "correlation": .number(40)
        case "loopknots": .number(8)
        case "start": .number(10)
        case "end": .number(90)
        case "widthem": .number(0.04)
        case "fillopacity": .number(75)
        default: nil
        }
    }
}
