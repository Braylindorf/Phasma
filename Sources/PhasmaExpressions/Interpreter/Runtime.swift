import Foundation
import PhasmaCore

enum Control: Error {
    case returned(JSValue), broken(JSValue?), continued(JSValue?)
    case thrown(JSValue, Site)
}

final class Runtime {
    struct Binding {
        var value: JSValue?
        let constant: Bool
    }

    struct Scope {
        let parent: Int?
        let function: Int
        var bindings: [String: Binding] = [:]
    }

    struct Closure {
        let function: Syntax.Function
        let scope: Int
    }

    enum Target {
        case variable(Int, String), unbound(String)
        case member(JSValue, String)
    }

    static let collectionLimit = 16_384
    static let stringLimit = 65_536
    private static let storageLimit = 262_144

    let syntax: Syntax
    let context: ExpressionContext
    let host: any ExpressionHost
    let budget: ExecutionBudget
    var site = Site()
    private var storage = 0
    private var scopes = [Scope(parent: nil, function: 0)]
    private var closures: [Closure] = []
    var arrays: [[JSValue]] = []
    var objects: [[String: JSValue]] = []
    var objectKeys: [[String]] = []
    var joining: Set<Int> = []
    var currentLayerCache: ExpressionLayer?
    var layerLookedUp = false
    var currentCompCache: ExpressionComposition?
    var compLookedUp = false
    var randomState: UInt64?
    var noiseSeed: UInt64?
    var identitySeed: UInt64?

    init(_ syntax: Syntax, context: ExpressionContext, host: any ExpressionHost, budget: ExecutionBudget) {
        self.syntax = syntax
        self.context = context
        self.host = host
        self.budget = budget
    }

    func run(reentrant: Bool = false) throws -> PropertyValue {
        // A host reentry leaves a Swift call chain suspended around the nested interpreter.
        let weight = reentrant ? 3 : 1
        try budget.enter(at: site, weight: weight)
        defer { budget.leave(weight: weight) }
        do {
            initializeVars(syntax.root, in: 0)
            return try result(execute(syntax.root, in: 0, reuseScope: true) ?? .undefined)
        } catch Control.returned(let value) {
            return try result(value)
        } catch Control.thrown(let value, let at) {
            throw at.error("The expression threw \(try string(value)).")
        } catch Control.broken {
            throw error("A break needs an enclosing loop or switch.")
        } catch Control.continued {
            throw error("A continue needs an enclosing loop.")
        }
    }

    func error(_ message: String) -> ExpressionError { site.error(message) }

    func charge(_ count: Int = 1) throws { try budget.charge(count, at: site) }

    func limit(_ message: String) throws -> Never { try budget.stop(message, at: site) }

    func reserve(_ count: Int) throws {
        guard count <= Self.storageLimit - storage else {
            try limit("The expression exceeded its storage limit.")
        }
        try charge(1 + count / 16)
        storage += count
    }

    func checkCollection(_ count: Int) throws {
        if count > Self.collectionLimit { try limit("The expression exceeded its collection size limit.") }
    }

    func array(_ values: [JSValue]) throws -> JSValue {
        try checkCollection(values.count)
        try reserve(values.count + 1)
        arrays.append(values)
        return .array(arrays.count - 1)
    }

    func object(_ fields: [(String, JSValue)]) throws -> JSValue {
        try checkCollection(fields.count)
        try reserve(fields.count + 1)
        var dictionary: [String: JSValue] = [:]
        var keys: [String] = []
        for (key, value) in fields {
            if dictionary.updateValue(value, forKey: key) == nil { keys.append(key) }
        }
        objects.append(dictionary)
        objectKeys.append(keys)
        return .object(objects.count - 1)
    }

    func boundedString(_ text: String) throws -> String {
        guard text.utf8.count <= Self.stringLimit else { try limit("The expression exceeded its string size limit.") }
        return text
    }

    func concatenate(_ a: String, _ b: String) throws -> String {
        let count = a.utf8.count + b.utf8.count
        guard count <= Self.stringLimit else { try limit("The expression exceeded its string size limit.") }
        try charge(1 + count / 32)
        return a + b
    }

    private func scope(_ parent: Int, function: Bool = false) throws -> Int {
        try reserve(1)
        let index = scopes.count
        scopes.append(Scope(parent: parent, function: function ? index : scopes[parent].function))
        return index
    }

    private func initializeVars(_ body: Syntax.ID, in scope: Int) {
        for name in syntax.vars[body] ?? [] where scopes[scope].bindings[name] == nil {
            scopes[scope].bindings[name] = .init(value: .undefined, constant: false)
        }
    }

    private func makeClosure(_ function: Syntax.Function, in scope: Int) throws -> JSValue {
        try reserve(1)
        closures.append(Closure(function: function, scope: scope))
        return .function(closures.count - 1)
    }

    private func prepare(_ statements: [Syntax.ID], in scope: Int) throws {
        for id in statements {
            try charge()
            switch syntax[id] {
            case .declaration(let kind, let bindings) where kind != .var:
                try reserve(bindings.count)
                for binding in bindings {
                    guard scopes[scope].bindings[binding.name] == nil else {
                        throw syntax.nodes[id].site.error("“\(binding.name)” is already declared in this scope.")
                    }
                    scopes[scope].bindings[binding.name] = .init(value: nil, constant: kind == .const)
                }
            case .functionDeclaration(let function):
                if let name = function.name {
                    scopes[scope].bindings[name] = .init(value: try makeClosure(function, in: scope), constant: false)
                }
            default:
                break
            }
        }
    }

    private func lookup(_ name: String, in scope: Int) throws -> Int? {
        var index: Int? = scope
        while let search = index {
            try charge()
            if scopes[search].bindings[name] != nil { return search }
            index = scopes[search].parent
        }
        return nil
    }

    private func local(_ name: String, in scope: Int) throws -> JSValue {
        guard let value = scopes[scope].bindings[name]?.value else {
            throw error("“\(name)” was read before its declaration.")
        }
        return value
    }

    private func load(_ name: String, in scope: Int, allowMissing: Bool = false) throws -> JSValue {
        if let existing = try lookup(name, in: scope) {
            return try local(name, in: existing)
        }
        if let global = try global(name) { return global }
        if allowMissing { return .undefined }
        throw error("The name “\(name)” is not defined in this scope.")
    }

    private func target(_ id: Syntax.ID, in scope: Int, allowUnbound: Bool = false) throws -> Target {
        switch syntax[id] {
        case .name(let name):
            if let existing = try lookup(name, in: scope) { return .variable(existing, name) }
            if allowUnbound, !knownGlobals.contains(name) { return .unbound(name) }
            throw error("“\(name)” is not a writable variable.")
        case .member(let base, let key): return .member(try eval(base, in: scope), key)
        case .subscriptValue(let base, let key):
            let receiver = try eval(base, in: scope)
            return .member(receiver, try string(eval(key, in: scope)))
        default: throw error("This value cannot be assigned to.")
        }
    }

    private func get(_ target: Target) throws -> JSValue {
        switch target {
        case .variable(let scope, let name): return try local(name, in: scope)
        case .unbound: return .undefined
        case .member(let receiver, let key): return try member(receiver, key)
        }
    }

    private func set(_ target: Target, to value: JSValue) throws {
        switch target {
        case .variable(let scope, let name):
            guard let binding = scopes[scope].bindings[name], binding.value != nil else {
                throw error("“\(name)” was assigned before its declaration.")
            }
            guard !binding.constant else { throw error("“\(name)” is a constant.") }
            scopes[scope].bindings[name]?.value = value
        case .unbound(let name):
            try reserve(1)
            scopes[0].bindings[name] = .init(value: value, constant: false)
        case .member(let receiver, let key):
            try setMember(receiver, key, to: value)
        }
    }

    private func start(_ id: Syntax.ID) throws {
        site = syntax.nodes[id].site
        try budget.enterSyntax(at: site)
    }

    func eval(_ id: Syntax.ID, in scope: Int) throws -> JSValue {
        let caller = site
        try start(id)
        defer {
            budget.leaveSyntax()
            site = caller
        }
        switch syntax[id] {
        case .number(let value): return .number(value)
        case .string(let value): return .string(value)
        case .regex(let program): return .regex(RegexValue(program))
        case .bool(let value): return .bool(value)
        case .null: return .null
        case .hole: return .hole
        case .name(let name): return try load(name, in: scope)
        case .array(let items):
            try checkCollection(items.count)
            return try array(items.map { try eval($0, in: scope) })
        case .object(let items):
            try checkCollection(items.count)
            return try object(items.map { (key, value) in (key, try eval(value, in: scope)) })
        case .template(let items):
            var text = ""
            for item in items { text = try concatenate(text, string(eval(item, in: scope))) }
            return .string(text)
        case .member(let base, let key): return try member(eval(base, in: scope), key)
        case .subscriptValue(let base, let key):
            let receiver = try eval(base, in: scope)
            return try member(receiver, string(eval(key, in: scope)))
        case .call(let callee, let arguments):
            return try evalCall(callee, arguments, in: scope)
        case .function(let function): return try makeClosure(function, in: scope)
        case .ternary(let condition, let yes, let no):
            return try eval(truth(eval(condition, in: scope)) ? yes : no, in: scope)
        case .unary(let op, let child):
            return try evalUnary(op, child, in: scope)
        case .binary(let op, let left, let right):
            return try evalBinary(op, left, right, in: scope)
        case .assign(let op, let left, let right):
            return try evalAssignment(op, left, right, in: scope)
        case .update(let child, let delta, let prefix):
            let destination = try target(child, in: scope)
            let old = try number(get(destination))
            let new = JSValue.number(old + delta)
            try set(destination, to: new)
            return prefix ? new : .number(old)
        default: throw error("Expected an expression here.")
        }
    }

    private func evalCall(_ callee: Syntax.ID, _ arguments: [Syntax.ID], in scope: Int) throws -> JSValue {
        try checkCollection(arguments.count)
        let callable = try eval(callee, in: scope)
        return try call(callable, arguments.map { try eval($0, in: scope) })
    }

    private func evalUnary(_ op: String, _ child: Syntax.ID, in scope: Int) throws -> JSValue {
        if op == "typeof", case .name(let name) = syntax[child] {
            return .string(try read(load(name, in: scope, allowMissing: true)).type)
        }
        if op == "delete" {
            switch syntax[child] {
            case .member, .subscriptValue:
                if case .member(let receiver, let key) = try target(child, in: scope) {
                    return .bool(try deleteMember(receiver, key))
                }
            case .name: return .bool(false)
            default: break
            }
            _ = try eval(child, in: scope)
            return .bool(true)
        }
        let value = try eval(child, in: scope)
        switch op {
        case "+": return .number(try number(value))
        case "-":
            let scalar = try read(value)
            if isArray(scalar) { return try vectorBinary("*", scalar, .number(-1)) }
            return .number(try -number(scalar))
        case "!": return .bool(try !truth(value))
        case "~": return .number(Double(try ~int32(value)))
        case "void": _ = try read(value); return .undefined
        default: return .string(try read(value).type)
        }
    }

    private func evalBinary(_ op: String, _ left: Syntax.ID, _ right: Syntax.ID, in scope: Int) throws -> JSValue {
        let first = try read(eval(left, in: scope))
        if ["&&", "||", "??"].contains(op) {
            return try shortCircuit(op, first) ? first : eval(right, in: scope)
        }
        return try binary(op, first, eval(right, in: scope))
    }

    private func evalAssignment(_ op: String, _ left: Syntax.ID, _ right: Syntax.ID, in scope: Int) throws -> JSValue {
        let destination = try target(left, in: scope, allowUnbound: op == "=")
        let value: JSValue
        if op == "=" {
            value = try eval(right, in: scope)
        } else {
            let old = try read(get(destination))
            let operation = String(op.dropLast())
            if ["&&", "||", "??"].contains(operation) {
                if try shortCircuit(operation, old) { return old }
                value = try eval(right, in: scope)
            } else {
                value = try binary(operation, old, eval(right, in: scope))
            }
        }
        try set(destination, to: value)
        return value
    }

    private func shortCircuit(_ op: String, _ value: JSValue) throws -> Bool {
        switch op {
        case "&&": return try !truth(value)
        case "||": return try truth(value)
        default: return !value.isNullish
        }
    }

    func call(_ callee: JSValue, _ arguments: [JSValue]) throws -> JSValue {
        try charge()
        switch callee {
        case .function(let id):
            try budget.enter(at: site)
            defer { budget.leave() }
            let closure = closures[id]
            let function = closure.function
            let call = try scope(closure.scope, function: true)
            try reserve(function.parameters.count + (syntax.vars[function.body]?.count ?? 0))
            if let name = function.name {
                scopes[call].bindings[name] = .init(value: callee, constant: false)
            }
            for (index, name) in function.parameters.enumerated() {
                scopes[call].bindings[name] = .init(value: arguments.at(index), constant: false)
            }
            initializeVars(function.body, in: call)
            if function.expressionBody { return try eval(function.body, in: call) }
            do {
                _ = try execute(function.body, in: call, reuseScope: true)
                return .undefined
            } catch Control.returned(let value) {
                return value
            } catch Control.broken {
                throw error("A break needs an enclosing loop or switch in this function.")
            } catch Control.continued {
                throw error("A continue needs an enclosing loop in this function.")
            }
        case .builtin(let method): return try invoke(method, arguments)
        case .property(let proxy):
            guard arguments.count == 1 else { throw error("A property group needs one member name or index.") }
            return try proxyMember(proxy, stepName(arguments[0]))
        case .namespace(let name): return try staticCall(name, method: "", arguments)
        default: throw error("This value is not callable.")
        }
    }

    private func sequence(_ statements: [Syntax.ID], in scope: Int) throws -> JSValue? {
        var last: JSValue?
        for id in statements {
            do {
                last = try execute(id, in: scope) ?? last
            } catch Control.broken(let result) {
                throw Control.broken(result ?? last)
            } catch Control.continued(let result) {
                throw Control.continued(result ?? last)
            }
        }
        return last
    }

    private func execute(_ id: Syntax.ID, in enclosing: Int, reuseScope: Bool = false) throws -> JSValue? {
        let caller = site
        try start(id)
        defer {
            budget.leaveSyntax()
            site = caller
        }
        switch syntax[id] {
        case .empty, .functionDeclaration: return nil
        case .expression(let value): return try eval(value, in: enclosing)
        case .block(let statements):
            let local = reuseScope || !needsScope(statements) ? enclosing : try scope(enclosing)
            try prepare(statements, in: local)
            return try sequence(statements, in: local)
        case .declaration(let kind, let bindings):
            let destination = kind == .var ? scopes[enclosing].function : enclosing
            for binding in bindings {
                if kind == .var && binding.initializer == nil { continue }
                let value = try binding.initializer.map { try eval($0, in: enclosing) } ?? .undefined
                scopes[destination].bindings[binding.name] = .init(value: value, constant: kind == .const)
            }
            return nil
        case .branch(let condition, let yes, let no):
            if try truth(eval(condition, in: enclosing)) { return try execute(yes, in: enclosing) }
            if let no { return try execute(no, in: enclosing) }
            return nil
        case .whileLoop(let condition, let body):
            return try loop(body, in: enclosing) { try self.truth(self.eval(condition, in: enclosing)) }
        case .doLoop(let body, let condition):
            var first = true
            return try loop(body, in: enclosing) {
                if first { first = false; return true }
                return try self.truth(self.eval(condition, in: enclosing))
            }
        case .forLoop(let initial, let condition, let update, let body):
            return try runFor(initial, condition, update, body, in: enclosing)
        case .forEach(let target, let kind, let keys, let iterable, let body):
            return try runForEach(target, kind, keys, iterable, body, in: enclosing)
        case .switchStatement(let subject, let cases):
            let value = try read(eval(subject, in: enclosing))
            let local = try scope(enclosing)
            try prepare(cases.flatMap(\.statements), in: local)
            var start: Int?
            var defaultCase: Int?
            for (index, entry) in cases.enumerated() {
                try charge()
                if let condition = entry.condition {
                    if try strictEqual(value, read(eval(condition, in: local))) {
                        start = index
                        break
                    }
                } else { defaultCase = index }
            }
            guard let start = start ?? defaultCase else { return nil }
            do {
                return try sequence(cases[start...].flatMap(\.statements), in: local)
            } catch Control.broken(let result) {
                return result
            }
        case .tryCatch(let body, let binding, let handler, let cleanup):
            return try runTry(body, binding, handler, cleanup, in: enclosing)
        case .returnValue(let id):
            throw Control.returned(try id.map { try eval($0, in: enclosing) } ?? .undefined)
        case .throwValue(let id):
            throw Control.thrown(try read(eval(id, in: enclosing)), site)
        case .breakLoop: throw Control.broken(nil)
        case .continueLoop: throw Control.continued(nil)
        default: throw error("Expected a statement here.")
        }
    }

    private func needsScope(_ statements: [Syntax.ID]) -> Bool {
        statements.contains { id in
            switch syntax[id] {
            case .declaration(let kind, _): kind != .var
            case .functionDeclaration: true
            default: false
            }
        }
    }

    private func loop(_ body: Syntax.ID, in scope: Int, condition: () throws -> Bool) throws -> JSValue? {
        var last: JSValue?
        while try condition() {
            try charge()
            do {
                last = try execute(body, in: scope) ?? last
            } catch Control.continued(let result) {
                last = result ?? last
            } catch Control.broken(let result) {
                return result ?? last
            }
        }
        return last
    }

    private func runFor(_ initial: Syntax.ID?, _ condition: Syntax.ID?, _ update: Syntax.ID?,
                        _ body: Syntax.ID, in enclosing: Int) throws -> JSValue? {
        let lexical = initial.map { needsScope([$0]) } ?? false
        var local = lexical ? try scope(enclosing) : enclosing
        if let initial {
            try prepare([initial], in: local)
            _ = try execute(initial, in: local)
        }
        var last: JSValue?
        while try condition.map({ try truth(eval($0, in: local)) }) ?? true {
            try charge()
            do {
                last = try execute(body, in: local) ?? last
            } catch Control.continued(let value) {
                last = value ?? last
            } catch Control.broken(let value) {
                return value ?? last
            }
            if lexical {
                let next = try scope(enclosing)
                try reserve(scopes[local].bindings.count)
                scopes[next].bindings = scopes[local].bindings
                local = next
            }
            if let update { _ = try read(eval(update, in: local)) }
        }
        return last
    }

    private func runForEach(_ target: Syntax.ID, _ kind: Syntax.Declaration?, _ keys: Bool,
                            _ iterable: Syntax.ID, _ body: Syntax.ID, in enclosing: Int) throws -> JSValue? {
        let value = try read(eval(iterable, in: enclosing))
        var last: JSValue?
        let entries = try iteration(value, keys: keys)
        var index = 0
        while index < entries.count || (!keys && liveArrayCount(value) > index) {
            try charge()
            let item: JSValue
            if !keys, case .array(let id) = value {
                guard index < arrays[id].count else { break }
                item = arrays[id].at(index)
            } else {
                item = entries[index]
            }
            index += 1
            let local = kind == .let || kind == .const ? try scope(enclosing) : enclosing
            if let kind, case .name(let name) = syntax[target] {
                let destination = kind == .var ? scopes[local].function : local
                scopes[destination].bindings[name] = .init(value: item, constant: kind == .const)
            } else {
                try set(self.target(target, in: local), to: item)
            }
            do {
                last = try execute(body, in: local) ?? last
            } catch Control.continued(let value) {
                last = value ?? last
            } catch Control.broken(let value) {
                return value ?? last
            }
        }
        return last
    }

    private func liveArrayCount(_ value: JSValue) -> Int {
        if case .array(let id) = value { return arrays[id].count }
        return 0
    }

    private func runTry(_ body: Syntax.ID, _ binding: String?, _ handler: Syntax.ID?, _ cleanup: Syntax.ID?,
                        in enclosing: Int) throws -> JSValue? {
        let pending: Result<JSValue?, any Error>
        do {
            pending = .success(try execute(body, in: enclosing))
        } catch let failure as ExecutionLimit {
            throw failure
        } catch {
            try charge(0)
            if let handler {
                switch error {
                case Control.thrown(let value, _):
                    pending = Result { try self.handle(handler, binding, value, in: enclosing) }
                case let diagnostic as ExpressionError:
                    pending = Result {
                        let value = try self.object([("message", .string(diagnostic.message)), ("name", .string("Error"))])
                        return try self.handle(handler, binding, value, in: enclosing)
                    }
                default:
                    pending = .failure(error)
                }
            } else { pending = .failure(error) }
        }
        try charge(0)
        if let cleanup { _ = try execute(cleanup, in: enclosing) }
        return try pending.get()
    }

    private func handle(_ handler: Syntax.ID, _ name: String?, _ value: JSValue, in enclosing: Int) throws -> JSValue? {
        let local = try scope(enclosing)
        if let name { scopes[local].bindings[name] = .init(value: value, constant: false) }
        return try execute(handler, in: local, reuseScope: true)
    }
}

extension Array where Element == JSValue {
    func at(_ index: Int) -> JSValue {
        guard indices.contains(index), !self[index].isHole else { return .undefined }
        return self[index]
    }
}
