// OWNER: lead (contract). These pin what the Expressions contract means. Don't edit; if one is wrong, say
// so in your report.
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaExpressions

/// A host with nothing in it: these tests only use what an expression can do on its own.
struct EmptyHost: ExpressionHost {
    func composition(_ id: UUID) -> ExpressionComposition? { nil }
    func composition(named name: String) -> ExpressionComposition? { nil }
    func layer(in compositionID: UUID, index: Int) -> ExpressionLayer? { nil }
    func layer(in compositionID: UUID, named name: String) -> ExpressionLayer? { nil }
    func parent(of layer: ExpressionLayer) -> ExpressionLayer? { nil }
    func property(of layer: ExpressionLayer, steps: [String]) -> PropertyAddress? { nil }
    func value(of address: PropertyAddress, at time: Double, preExpression: Bool) throws -> PropertyValue? { nil }
    func velocity(of address: PropertyAddress, at time: Double) throws -> [Double] { [] }
    func keys(of address: PropertyAddress) -> [ExpressionKey] { [] }
    func layerToComposition(_ layer: ExpressionLayer, at time: Double) throws -> Matrix4 { .identity }
    func sourceRect(of layer: ExpressionLayer, at time: Double) throws -> Rect { .zero }
    func markers(of layer: ExpressionLayer?, in compositionID: UUID) -> [ExpressionKey] { [] }
}

@Suite struct ExpressionContract {
    private let address = PropertyAddress(compositionID: UUID(), layerID: UUID(), path: .rotation)

    private func run(_ source: String, time: Double = 0, value: Double = 0) throws -> Double? {
        try ExpressionProgram(source: source).evaluate(ExpressionContext(address: address, time: time, value: .number(value)), host: EmptyHost()).number
    }

    @Test func arithmeticOnTimeAndValue() throws {
        #expect(try run("time * 90", time: 2) == 180)
        #expect(try run("value + 10", value: 5) == 15)
        #expect(try run("(value - 1) / 2 + time", time: 1, value: 7) == 4)
        #expect(try run("-value * 2", value: 3) == -6)
        #expect(try run("42;") == 42)
    }

    @Test func errorsAreExpressionErrorsWithASentence() {
        #expect(throws: ExpressionError.self) { try ExpressionProgram(source: "") }
        #expect(throws: ExpressionError.self) { try ExpressionProgram(source: "(1 + 2") }
        #expect(throws: ExpressionError.self) { try ExpressionProgram(source: "1 +") }
        do {
            _ = try ExpressionProgram(source: "thisNameDoesNotExist + 1")
            Issue.record("An unknown name must not compile or must fail when run.")
        } catch {
            #expect(!error.message.isEmpty)
        }
    }

    @Test func aProgramIsReusableAndDeterministic() throws {
        let program = try ExpressionProgram(source: "time * value")
        let first = try program.evaluate(ExpressionContext(address: address, time: 3, value: .number(4)), host: EmptyHost())
        let second = try program.evaluate(ExpressionContext(address: address, time: 3, value: .number(4)), host: EmptyHost())
        #expect(first == .number(12) && first == second)
        #expect(program.source == "time * value")
    }
}
