import Dispatch
import Foundation
import PhasmaCore
import PhasmaExpressions
import Testing

@Suite struct ExpressionExecutionTests {
    @Test func randomAndWiggleAreStableAcrossSeekOrderAndThreads() throws {
        let program = try ExpressionProgram(source: """
        seedRandom(42, false);
        wiggle(2.25, 30, 3) + [Math.random(), gaussRandom(-2, 2)]
        """)
        let host = ScriptedHost()
        let contexts = (0..<32).map {
            ExpressionContext(address: ScriptedHost.position, time: Double($0 - 16) / 37, value: .vec2(Vec2(120, 80)))
        }
        let expected = try contexts.map { try program.evaluate($0, host: host) }
        #expect(Set(expected).count == expected.count)
        let reversed = try contexts.reversed().map { try program.evaluate($0, host: host) }
        #expect(reversed == Array(expected.reversed()))
        DispatchQueue.concurrentPerform(iterations: contexts.count) { i in
            #expect((try? program.evaluate(contexts[i], host: host)) == expected[i])
        }
    }

    @Test func seededRandomHasTimeAndIdentityInputs() throws {
        let host = ScriptedHost()
        let seed = try ExpressionProgram(source: "seedRandom(12,true); random() + Math.random()")
        var context = ExpressionContext(address: ScriptedHost.rotation, time: 1, value: .number(0))
        let first = try seed.evaluate(context, host: host)
        context.time = 2
        #expect(try seed.evaluate(context, host: host) == first)
        context.address.layerID = ScriptedHost.nullID
        #expect(try seed.evaluate(context, host: host) != first)
        context.address.path = .opacity
        let offset = try ExpressionProgram(source: "seedRandom(13,true); random() + Math.random()")
        #expect(try seed.evaluate(context, host: host) != offset.evaluate(context, host: host))
        let byTime = try ExpressionProgram(source: "random()")
        let at2 = try byTime.evaluate(context, host: host)
        context.time = 3
        #expect(try byTime.evaluate(context, host: host) != at2)
    }

    @Test func wiggleIsContinuousAndLiteralAndGenericPathsAgree() throws {
        let host = ScriptedHost()
        let literal = try ExpressionProgram(source: "wiggle(2,30)")
        let generic = try ExpressionProgram(source: "let f = 2; wiggle(f,30)")
        let context = ExpressionContext(address: ScriptedHost.position, time: 1.125, value: .vec2(Vec2(120, 80)))
        let point = try #require(try literal.evaluate(context, host: host).vec2)
        #expect(try generic.evaluate(context, host: host) == .vec2(point))
        #expect(abs(point.x - 120) <= 30 && abs(point.y - 80) <= 30)
        #expect(point != Vec2(120, 80))
        var left = context
        var right = context
        left.time = 1 - 1e-8
        right.time = 1 + 1e-8
        let before = try #require(try literal.evaluate(left, host: host).vec2)
        let after = try #require(try literal.evaluate(right, host: host).vec2)
        #expect(abs(after.x - before.x) < 1e-5)
        #expect(abs(after.y - before.y) < 1e-5)
        let seeded = try ExpressionProgram(source: "seedRandom(3,true); wiggle(2,30)")
        let seededWithTime = try ExpressionProgram(source: "seedRandom(3,false); wiggle(2,30)")
        #expect(try seeded.evaluate(context, host: host) != .vec2(point))
        #expect(try seeded.evaluate(context, host: host) == seededWithTime.evaluate(context, host: host))
    }

    @Test func wiggleAtTheFrameRateChangesOnWholeFrames() throws {
        let program = try ExpressionProgram(source: "wiggle(30, 40)")
        var context = ExpressionContext(address: ScriptedHost.rotation, time: 0, value: .number(50))
        let values = try (0..<30).map { frame in
            context.time = Double(frame) / 30
            return try program.evaluate(context, host: ScriptedHost())
        }
        #expect(Set(values).count > 20)
    }

    @Test func lookAtUsesTheCoreOrientationOrder() throws {
        let program = try ExpressionProgram(source: "lookAt([2,3,4], [5,11,15])")
        let context = ExpressionContext(address: ScriptedHost.address(.orientation), time: 0, value: .vec3(.zero))
        let angles = try #require(try program.evaluate(context, host: ScriptedHost()).vec3)
        let direction = (Matrix4.rotationX(degrees: angles.x) * Matrix4.rotationY(degrees: angles.y)).apply(Vec3(0, 0, 1))
        let target = Vec3(3, 8, 11) / sqrt(194)
        #expect(abs(direction.x - target.x) < 1e-12)
        #expect(abs(direction.y - target.y) < 1e-12)
        #expect(abs(direction.z - target.z) < 1e-12)
    }

    @Test(arguments: [
        ("while(true) {}", 100, "step budget"),
        ("try { while(true){} } catch(e) { 4 }", 100, "step budget"),
        ("function f(){return f()}; f()", 200_000, "call depth"),
        ("let a=[1]; while(true){ a=a.concat(a) }; a.length", 200_000, "collection size"),
        ("let a=[]; a[10000000]=1; 4", 200_000, "array size"),
        ("'x'.repeat(10000000)", 200_000, "string size"),
        ("let s='xx'; while(true) s+=s", 200_000, "string size"),
        ("smooth(1,100000)", 200_000, "sample limit"),
        ("wiggle(2,3,1000)", 200_000, "octave limit"),
        ("time * 90", 1, "step budget"),
    ])
    func boundsStopEvaluation(source: String, budget: Int, message: String) throws {
        let program = try ExpressionProgram(source: source)
        let context = ExpressionContext(address: ScriptedHost.rotation, time: 1, value: .number(10), stepBudget: budget)
        do {
            _ = try program.evaluate(context, host: ScriptedHost())
            Issue.record("Expected an execution limit.")
        } catch {
            #expect(error.message.contains(message))
            #expect(error.line != nil && error.column != nil)
        }
    }

    @Test func nestedReadsUseTheOuterBudgetEvenWhenTheHostCatchesErrors() throws {
        let source = "thisComp.layer(1).rotation.valueAtTime(time + 1)"
        let program = try ExpressionProgram(source: source)
        let host = ReentrantHost(program: program)
        let context = ExpressionContext(address: ScriptedHost.rotation, time: 0, value: .number(0), stepBudget: 65)
        do {
            _ = try program.evaluate(context, host: host)
            Issue.record("Expected nested reads to share the step budget.")
        } catch {
            #expect(error.message.contains("step budget"))
        }
        var deep = context
        deep.stepBudget = 200_000
        do {
            _ = try program.evaluate(deep, host: host)
            Issue.record("Expected nested reads to share the call depth limit.")
        } catch {
            #expect(error.message.contains("call depth"))
        }
    }

    @Test func diagnosticsIncludeSourcePositions() throws {
        do {
            _ = try ExpressionProgram(source: "let x = 1;\n  missing + x")
            Issue.record("Expected an unknown identifier diagnostic.")
        } catch {
            #expect(error.line == 2 && error.column == 3)
        }
        let program = try ExpressionProgram(source: "let x = null;\n  x.foo")
        do {
            _ = try program.evaluate(.init(address: ScriptedHost.rotation, time: 0, value: .number(0)), host: ScriptedHost())
            Issue.record("Expected a null member diagnostic.")
        } catch {
            #expect(error.line == 2 && error.column == 4)
        }
    }

    @Test(arguments: [
        ("[1,2]", PropertyValue.number(0), PropertyPath.rotation),
        ("1/0", .number(0), .rotation),
        ("[1,'2']", .vec2(.zero), .position),
        ("[1,2,3]", .vec2(.zero), .scale),
        ("[1,2,Infinity]", .vec2(.zero), .position),
        ("42", .text(TextDocument(text: "hello")), .sourceText),
        ("const x = 5; x++", .number(0), .rotation),
        ("thisComp.activeCamera", .number(0), .rotation),
        ("sampleImage([2,2])", .number(0), .rotation),
        ("thisComp.layer(3).text.sourceText.style", .string(""), .sourceText),
        ("valueAtTime(Infinity)", .number(0), .rotation),
    ])
    func invalidResultsAndUnsupportedFeatures(source: String, value: PropertyValue, path: PropertyPath) throws {
        let program = try ExpressionProgram(source: source)
        #expect(throws: ExpressionError.self) {
            try program.evaluate(.init(address: ScriptedHost.address(path), time: 1, value: value), host: ScriptedHost())
        }
    }

    @Test func positionDropsZAndPreservesTextBaseStyle() throws {
        let context = ExpressionContext(address: ScriptedHost.position, time: 0, value: .vec2(.zero))
        #expect(try ExpressionProgram(source: "[1,2,3]").evaluate(context, host: ScriptedHost()) == .vec2(Vec2(1, 2)))
        let original = TextDocument(text: "Original", justification: .right, boxSize: Vec2(200, 80))
        let textContext = ExpressionContext(address: ScriptedHost.sourceText, time: 0, value: .text(original))
        var expected = original
        expected.text = "NEW TEXT"
        #expect(try ExpressionProgram(source: "'new text'.toUpperCase()").evaluate(textContext, host: ScriptedHost()) == .text(expected))
    }

    @Test func referencesComeFromParsedCalls() throws {
        let references = try ExpressionProgram.references(in: """
        // layer("Ignored"); effect("Ignored");
        let note = 'layer("Also ignored")';
        let label = thisComp.layer("Null 1").name;
        let radius = effect("Glow")("Radius") + thisLayer.effect('Glow')('Radius');
        let link = `Layer ${thisComp.layer('Title').name}`;
        thisComp.layer(label).index + radius
        """)
        #expect(references.layers == ["Null 1", "Title"])
        #expect(references.effects == ["Glow"])
        #expect(ExpressionProgram.supportedGlobals.contains("wiggle"))
        #expect(!ExpressionProgram.supportedGlobals.contains("Date"))
    }

    @Test func compileDepthIsBounded() {
        let nested = String(repeating: "(", count: 200) + "1" + String(repeating: ")", count: 200)
        #expect(throws: ExpressionError.self) { try ExpressionProgram(source: nested) }
    }

    @Test func evaluationDepthIsBounded() throws {
        let chain = Array(repeating: "1", count: 300).joined(separator: "+")
        let compiled = try ExpressionProgram(source: chain)
        #expect(throws: ExpressionError.self) {
            try compiled.evaluate(.init(address: ScriptedHost.rotation, time: 0, value: .number(1)), host: ScriptedHost())
        }
    }
}

private struct ReentrantHost: ExpressionHost {
    let program: ExpressionProgram
    private let base = ScriptedHost()

    func composition(_ id: UUID) -> ExpressionComposition? { base.composition(id) }
    func composition(named name: String) -> ExpressionComposition? { base.composition(named: name) }
    func layer(in compositionID: UUID, index: Int) -> ExpressionLayer? { base.layer(in: compositionID, index: index) }
    func layer(in compositionID: UUID, named name: String) -> ExpressionLayer? { base.layer(in: compositionID, named: name) }
    func parent(of layer: ExpressionLayer) -> ExpressionLayer? { base.parent(of: layer) }
    func property(of layer: ExpressionLayer, steps: [String]) -> PropertyAddress? { base.property(of: layer, steps: steps) }
    func velocity(of address: PropertyAddress, at time: Double) throws -> [Double] { try base.velocity(of: address, at: time) }
    func keys(of address: PropertyAddress) -> [ExpressionKey] { base.keys(of: address) }
    func layerToComposition(_ layer: ExpressionLayer, at time: Double) throws -> Matrix4 { try base.layerToComposition(layer, at: time) }
    func sourceRect(of layer: ExpressionLayer, at time: Double) throws -> Rect { try base.sourceRect(of: layer, at: time) }
    func markers(of layer: ExpressionLayer?, in compositionID: UUID) -> [ExpressionKey] { base.markers(of: layer, in: compositionID) }

    func value(of address: PropertyAddress, at time: Double, preExpression: Bool) throws -> PropertyValue? {
        if preExpression { return .number(time) }
        let inner = ExpressionContext(address: address, time: time, value: .number(time), stepBudget: 200_000)
        return (try? program.evaluate(inner, host: self)) ?? .number(time)
    }
}
