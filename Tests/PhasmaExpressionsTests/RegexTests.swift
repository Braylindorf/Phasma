import PhasmaCore
import PhasmaExpressions
import Testing

@Suite struct RegexTests {
    @Test(arguments: [
        (#""FOO_42".replace(/^([a-z]+)_(\d{2})$/i, "$2:$1")"#, "42:FOO"),
        (#""a1 b2".replace(/([a-z])(\d)/g, (_, a, b, n) => b + a + n)"#, "1a0 2b3"),
        (#""day-7 day-18".match(/\d+/g).join("/")"#, "7/18"),
        (#""abc".match(/a(.+?)/)[1]"#, "b"),
        (#""xy".replace(/(?:)/g, "-")"#, "-x-y-"),
        (#""A--B:C".split(/(-+|:)/).join("|")"#, "A|--|B|:|C"),
        (#"let r = new RegExp("^[^0-9]+$", "i"); r.test("AbC") && !r.test("abc3") ? "ok" : "bad""#, "ok"),
        (#"let r = /a/g; r.lastIndex = 1; r.test("aa") && r.lastIndex === 2 && !r.test("aa") ? "ok" : "bad""#, "ok"),
        (#"String(12 / 3) + "a/b".replace(/[/]/, ":")"#, "4a:b"),
    ])
    func capturesAnchorsClassesAndMatches(source: String, expected: String) throws {
        let program = try ExpressionProgram(source: source)
        let value = try program.evaluate(.init(address: ScriptedHost.rotation, time: 0, value: .string("")), host: ScriptedHost())
        #expect(value == .string(expected))
    }

    @Test func matchingSharesTheExpressionStepBudget() throws {
        let program = try ExpressionProgram(source: #""aaaaaaaaaaaaaaaaaaaaaaaaaaaa!".replace(/^(a+)+$/, "match")"#)
        var context = ExpressionContext(address: ScriptedHost.rotation, time: 0, value: .string(""), stepBudget: 60)
        do {
            _ = try program.evaluate(context, host: ScriptedHost())
            Issue.record("Expected the match to reach the step budget.")
        } catch {
            #expect(error.message.contains("step budget"))
        }
        context.stepBudget = 6000
        #expect(try program.evaluate(context, host: ScriptedHost()) == .string("aaaaaaaaaaaaaaaaaaaaaaaaaaaa!"))
    }

    @Test(arguments: ["/[z-a]/", "/[a-z/", "/(a)\\1/", "/a{3,1}/", "/a/ii", "/(?:(?:(?:){256}){256}){256}/"])
    func invalidPatternsFailAtCompileTime(source: String) {
        #expect(throws: ExpressionError.self) { try ExpressionProgram(source: source) }
    }
}
