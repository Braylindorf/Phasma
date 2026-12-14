struct Parser {
    private let tokens: [Token]
    private var cursor = 0
    private var nodes: [Syntax.Located] = []
    private var nesting = 0
    private var uses: [Syntax.ID: String] = [:]
    private var declarations: Set<String> = []
    private var functionVars: [Set<String>] = [[]]
    private var vars: [Syntax.ID: [String]] = [:]
    private var references = ExpressionReferences()

    init(_ tokens: [Token]) { self.tokens = tokens }

    mutating func parse() throws -> Syntax {
        let site = current.site
        let body = try statements(until: [])
        guard !body.isEmpty else { throw site.error("The expression is empty.") }
        let root = add(.block(body), at: site)
        vars[root] = functionVars[0].sorted()
        let globals = Set(ExpressionProgram.supportedGlobals)
        for id in uses.keys.sorted() {
            if let name = uses[id], !declarations.contains(name), !globals.contains(name) {
                throw nodes[id].site.error("The name “\(name)” is not defined.")
            }
        }
        return Syntax(nodes: nodes, root: root, vars: vars, references: references)
    }

    private var current: Token { tokens[cursor] }
    private var previous: Token { tokens[max(0, cursor - 1)] }
    private var spelling: String? {
        switch current.kind {
        case .word(let text), .punctuation(let text): text
        default: nil
        }
    }

    @discardableResult
    private mutating func advance() -> Token {
        let token = current
        if token.kind != .end { cursor += 1 }
        return token
    }

    private mutating func match(_ text: String) -> Bool {
        guard spelling == text else { return false }
        advance()
        return true
    }

    private mutating func expect(_ text: String) throws {
        guard match(text) else { throw current.site.error("Expected “\(text)” here.") }
    }

    private mutating func add(_ node: Syntax.Node, at site: Site) -> Syntax.ID {
        nodes.append(.init(node: node, site: site))
        return nodes.count - 1
    }

    private mutating func enter() throws {
        guard nesting < 40 else { throw current.site.error("The syntax nesting limit was exceeded.") }
        nesting += 1
    }

    private mutating func terminator() throws {
        if match(";") || current.kind == .end || spelling == "}" || current.site.line > previous.site.line { return }
        throw current.site.error("Expected a semicolon or a line break here.")
    }

    private mutating func statements(until endings: Set<String>) throws -> [Syntax.ID] {
        var result: [Syntax.ID] = []
        while current.kind != .end, !(spelling.map(endings.contains) ?? false) {
            result.append(try statement())
        }
        return result
    }

    private mutating func block() throws -> Syntax.ID {
        let site = current.site
        try expect("{")
        let body = try statements(until: ["}"])
        try expect("}")
        return add(.block(body), at: site)
    }

    private mutating func statement() throws -> Syntax.ID {
        try enter()
        defer { nesting -= 1 }
        let site = current.site
        switch spelling {
        case ";":
            advance()
            return add(.empty, at: site)
        case "{":
            return try block()
        case "var", "let", "const":
            let declaration = try declaration(noIn: false, allowMissing: false)
            try terminator()
            return declaration
        case "function":
            advance()
            let name = try bindingName()
            return add(.functionDeclaration(try function(name: name)), at: site)
        case "if":
            advance()
            let condition = try parenthesized()
            let body = try statement()
            let otherwise = match("else") ? try statement() : nil
            return add(.branch(condition, body, otherwise), at: site)
        case "while":
            advance()
            let condition = try parenthesized()
            return add(.whileLoop(condition, try statement()), at: site)
        case "do":
            advance()
            let body = try statement()
            try expect("while")
            let condition = try parenthesized()
            _ = match(";")
            return add(.doLoop(body, condition), at: site)
        case "for":
            advance()
            return try forStatement(at: site)
        case "switch":
            advance()
            return try switchStatement(at: site)
        case "try":
            advance()
            let body = try block()
            var binding: String?
            var handler: Syntax.ID?
            if match("catch") {
                if match("(") {
                    binding = try bindingName()
                    try expect(")")
                }
                handler = try block()
            }
            let cleanup = match("finally") ? try block() : nil
            guard handler != nil || cleanup != nil else { throw current.site.error("A try block needs a catch or finally block.") }
            return add(.tryCatch(body, binding, handler, cleanup), at: site)
        case "return":
            advance()
            let hasValue = current.site.line == site.line && current.kind != .end && spelling != ";" && spelling != "}"
            let value = hasValue ? try expression() : nil
            try terminator()
            return add(.returnValue(value), at: site)
        case "throw":
            advance()
            guard current.site.line == site.line else { throw current.site.error("A throw needs a value on the same line.") }
            let value = try expression()
            try terminator()
            return add(.throwValue(value), at: site)
        case "break", "continue":
            let isBreak = match("break")
            if !isBreak { advance() }
            try terminator()
            return add(isBreak ? .breakLoop : .continueLoop, at: site)
        case "class", "import", "export", "async", "debugger", "with":
            throw site.error("The syntax “\(spelling ?? "")” is unsupported.")
        default:
            let value = try expression()
            try terminator()
            return add(.expression(value), at: site)
        }
    }

    private mutating func parenthesized() throws -> Syntax.ID {
        try expect("(")
        let value = try expression()
        try expect(")")
        return value
    }

    private static let reserved: Set<String> = [
        "var", "let", "const", "if", "else", "while", "do", "for", "in", "switch", "case", "default",
        "try", "catch", "finally", "throw", "return", "break", "continue", "function", "true", "false",
        "null", "typeof", "void", "delete", "new", "class", "import", "export", "super", "this", "with",
        "debugger", "await", "yield", "instanceof"
    ]

    private mutating func bindingName() throws -> String {
        guard case .word(let name) = current.kind, !Self.reserved.contains(name) else {
            throw current.site.error("Expected a variable name here.")
        }
        advance()
        declarations.insert(name)
        return name
    }

    private mutating func declaration(noIn: Bool, allowMissing: Bool) throws -> Syntax.ID {
        let site = current.site
        guard let spelling, let kind = Syntax.Declaration(rawValue: spelling) else {
            throw site.error("Expected a variable declaration here.")
        }
        advance()
        var bindings: [Syntax.Binding] = []
        repeat {
            let name = try bindingName()
            if kind == .var { functionVars[functionVars.count - 1].insert(name) }
            let initializer = match("=") ? try expression(2, noIn: noIn) : nil
            if kind == .const, initializer == nil, !allowMissing {
                throw current.site.error("A constant needs an initial value.")
            }
            bindings.append(.init(name: name, initializer: initializer))
        } while match(",")
        return add(.declaration(kind, bindings), at: site)
    }

    private mutating func forStatement(at site: Site) throws -> Syntax.ID {
        try expect("(")
        let initial: Syntax.ID?
        if spelling == ";" { initial = nil }
        else if let spelling, Syntax.Declaration(rawValue: spelling) != nil {
            initial = try declaration(noIn: true, allowMissing: true)
        } else {
            let at = current.site
            initial = add(.expression(try expression(noIn: true)), at: at)
        }

        if let initial, spelling == "of" || spelling == "in" {
            let keys = spelling == "in"
            advance()
            let target: Syntax.ID
            let kind: Syntax.Declaration?
            switch nodes[initial].node {
            case .declaration(let declaration, let bindings) where bindings.count == 1 && bindings[0].initializer == nil:
                target = add(.name(bindings[0].name), at: nodes[initial].site)
                kind = declaration
            case .expression(let id) where isTarget(id):
                target = id
                kind = nil
            default:
                throw nodes[initial].site.error("The loop needs one assignable variable.")
            }
            let iterable = try expression()
            try expect(")")
            return add(.forEach(target, kind, keys, iterable, try statement()), at: site)
        }

        if let initial, case .declaration(.const, let bindings) = nodes[initial].node,
           bindings.contains(where: { $0.initializer == nil }) {
            throw nodes[initial].site.error("A constant needs an initial value.")
        }
        try expect(";")
        let condition = spelling == ";" ? nil : try expression()
        try expect(";")
        let update = spelling == ")" ? nil : try expression()
        try expect(")")
        return add(.forLoop(initial, condition, update, try statement()), at: site)
    }

    private mutating func switchStatement(at site: Site) throws -> Syntax.ID {
        let subject = try parenthesized()
        try expect("{")
        var cases: [Syntax.Case] = []
        var hasDefault = false
        while spelling != "}" {
            let condition: Syntax.ID?
            if match("case") { condition = try expression() }
            else if match("default"), !hasDefault {
                hasDefault = true
                condition = nil
            } else {
                throw current.site.error("Expected a case or a single default label here.")
            }
            try expect(":")
            cases.append(.init(condition: condition, statements: try statements(until: ["case", "default", "}"])))
        }
        try expect("}")
        return add(.switchStatement(subject, cases), at: site)
    }

    private mutating func function(name: String?) throws -> Syntax.Function {
        try expect("(")
        var parameters: [String] = []
        if !match(")") {
            repeat { parameters.append(try bindingName()) } while match(",") && spelling != ")"
            try expect(")")
        }
        return try functionBody(name: name, parameters: parameters, arrow: false)
    }

    private mutating func functionBody(name: String?, parameters: [String], arrow: Bool) throws -> Syntax.Function {
        try enter()
        defer { nesting -= 1 }
        functionVars.append([])
        let expressionBody = arrow && spelling != "{"
        let body = expressionBody ? try expression(2) : try block()
        vars[body] = functionVars.removeLast().sorted()
        return .init(name: name, parameters: parameters, body: body, expressionBody: expressionBody)
    }

    private static let precedence: [String: Int] = [
        ",": 1, "=": 2, "+=": 2, "-=": 2, "*=": 2, "/=": 2, "%=": 2, "**=": 2,
        "<<=": 2, ">>=": 2, ">>>=": 2, "&=": 2, "^=": 2, "|=": 2, "&&=": 2, "||=": 2, "??=": 2,
        "?": 3, "??": 4, "||": 4, "&&": 5, "|": 6, "^": 7, "&": 8, "==": 9, "!=": 9, "===": 9, "!==": 9,
        "<": 10, "<=": 10, ">": 10, ">=": 10, "in": 10, "instanceof": 10, "<<": 11, ">>": 11, ">>>": 11,
        "+": 12, "-": 12, "*": 13, "/": 13, "%": 13, "**": 14
    ]

    private func isTarget(_ id: Syntax.ID) -> Bool {
        switch nodes[id].node {
        case .name, .member, .subscriptValue: true
        default: false
        }
    }

    private mutating func expression(_ minimum: Int = 1, noIn: Bool = false) throws -> Syntax.ID {
        try enter()
        defer { nesting -= 1 }
        var left = try prefix()
        while let op = spelling, !(noIn && op == "in"),
              let precedence = Self.precedence[op], precedence >= minimum {
            let site = advance().site
            if op == "?" {
                let yes = try expression(2)
                try expect(":")
                left = add(.ternary(left, yes, try expression(2, noIn: noIn)), at: site)
            } else if precedence == 2 {
                guard isTarget(left) else { throw site.error("This assignment needs an assignable value.") }
                if op == "=", case .name(let name) = nodes[left].node {
                    // Unqualified assignment is common in After Effects' non-strict scripts.
                    declarations.insert(name)
                }
                left = add(.assign(op, left, try expression(precedence, noIn: noIn)), at: site)
            } else {
                let right = try expression(precedence + (op == "**" ? 0 : 1), noIn: noIn)
                left = add(.binary(op, left, right), at: site)
            }
        }
        return left
    }

    private mutating func prefix() throws -> Syntax.ID {
        try enter()
        defer { nesting -= 1 }
        let site = current.site
        if let op = spelling, ["+", "-", "!", "~", "typeof", "void", "delete"].contains(op) {
            advance()
            let child = try prefix()
            if op == "typeof", case .name = nodes[child].node { uses.removeValue(forKey: child) }
            return add(.unary(op, child), at: site)
        }
        if spelling == "++" || spelling == "--" {
            let delta: Double = match("++") ? 1 : -1
            if delta < 0 { advance() }
            let target = try postfix()
            guard isTarget(target) else { throw site.error("The update needs an assignable value.") }
            return add(.update(target, delta: delta, prefix: true), at: site)
        }
        return try postfix()
    }

    private mutating func postfix() throws -> Syntax.ID {
        var left = try primary()
        while true {
            let site = current.site
            if match(".") {
                guard case .word(let member) = advance().kind else { throw site.error("Expected a member name after the dot.") }
                left = add(.member(left, member), at: site)
            } else if match("[") {
                let index = try expression()
                try expect("]")
                left = add(.subscriptValue(left, index), at: site)
            } else if match("(") {
                var arguments: [Syntax.ID] = []
                if !match(")") {
                    repeat { arguments.append(try expression(2)) } while match(",") && spelling != ")"
                    try expect(")")
                }
                if let first = arguments.first, case .string(let literal) = nodes[first].node {
                    let name: String?
                    switch nodes[left].node {
                    case .name(let key), .member(_, let key): name = key
                    default: name = nil
                    }
                    if name == "layer" { references.layers.insert(literal) }
                    if name == "effect" { references.effects.insert(literal) }
                }
                left = add(.call(left, arguments), at: site)
            } else if current.site.line == previous.site.line && (spelling == "++" || spelling == "--") {
                guard isTarget(left) else { throw site.error("The update needs an assignable value.") }
                let delta: Double = match("++") ? 1 : -1
                if delta < 0 { advance() }
                return add(.update(left, delta: delta, prefix: false), at: site)
            } else {
                return left
            }
        }
    }

    private func startsArrow() -> Bool {
        var index = cursor
        while index < tokens.count {
            switch tokens[index].kind {
            case .word, .punctuation(","): index += 1
            case .punctuation(")"):
                return index + 1 < tokens.count && tokens[index + 1].kind == .punctuation("=>")
                    && tokens[index + 1].site.line == tokens[index].site.line
            default: return false
            }
        }
        return false
    }

    private mutating func primary() throws -> Syntax.ID {
        let token = advance()
        let site = token.site
        switch token.kind {
        case .number(let value): return add(.number(value), at: site)
        case .string(let value): return add(.string(value), at: site)
        case .regex(let source, let flags): return add(.regex(try RegexProgram(source, flags: flags, site: site)), at: site)
        case .templateStart:
            var parts: [Syntax.ID] = []
            while case .templatePart(let part) = current.kind {
                parts.append(add(.string(part), at: advance().site))
                if current.kind == .templateEnd {
                    advance()
                    return add(.template(parts), at: site)
                }
                guard advance().kind == .templateExpression else { break }
                parts.append(try expression())
                try expect("}")
            }
            throw site.error("The template string is incomplete.")
        case .word("true"): return add(.bool(true), at: site)
        case .word("false"): return add(.bool(false), at: site)
        case .word("null"): return add(.null, at: site)
        case .word("new"):
            let constructor = spelling ?? ""
            guard (constructor == "Error" || constructor == "RegExp"), match(constructor), spelling == "(" else {
                throw site.error("Only Error and RegExp can be called with new.")
            }
            return add(.name(constructor), at: site)
        case .word("function"):
            let name: String? = spelling == "(" ? nil : try bindingName()
            return add(.function(try function(name: name)), at: site)
        case .word(let name) where !Self.reserved.contains(name):
            if current.site.line == site.line, match("=>") {
                declarations.insert(name)
                return add(.function(try functionBody(name: nil, parameters: [name], arrow: true)), at: site)
            }
            let id = add(.name(name), at: site)
            uses[id] = name
            return id
        case .punctuation("("):
            if startsArrow() {
                var parameters: [String] = []
                if !match(")") {
                    repeat { parameters.append(try bindingName()) } while match(",") && spelling != ")"
                    try expect(")")
                }
                try expect("=>")
                return add(.function(try functionBody(name: nil, parameters: parameters, arrow: true)), at: site)
            }
            let value = try expression()
            try expect(")")
            return value
        case .punctuation("["):
            var items: [Syntax.ID] = []
            while spelling != "]" {
                let item = spelling == "," ? add(.hole, at: current.site) : try expression(2)
                items.append(item)
                if !match(",") { break }
            }
            try expect("]")
            return add(.array(items), at: site)
        case .punctuation("{"):
            var fields: [(String, Syntax.ID)] = []
            while spelling != "}" {
                let key = advance()
                let name: String
                switch key.kind {
                case .word(let value), .string(let value): name = value
                case .number(let value): name = numberText(value)
                default: throw key.site.error("Expected an object member name here.")
                }
                let value: Syntax.ID
                if match(":") { value = try expression(2) }
                else if case .word = key.kind {
                    value = add(.name(name), at: key.site)
                    uses[value] = name
                } else { throw current.site.error("Expected a colon after the object member name.") }
                fields.append((name, value))
                if !match(",") { break }
            }
            try expect("}")
            return add(.object(fields), at: site)
        case .punctuation("/"):
            throw site.error("Regular expression literals are unsupported.")
        case .word(let word):
            throw site.error("The syntax “\(word)” is unsupported here.")
        default:
            throw site.error("Expected a value here.")
        }
    }
}
