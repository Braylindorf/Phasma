struct Syntax: Sendable {
    typealias ID = Int

    enum Declaration: String, Sendable {
        case `var`, `let`, `const`
    }

    struct Binding: Sendable {
        let name: String
        let initializer: ID?
    }

    struct Function: Sendable {
        let name: String?
        let parameters: [String]
        let body: ID
        let expressionBody: Bool
    }

    struct Case: Sendable {
        let condition: ID?
        let statements: [ID]
    }

    enum Node: Sendable {
        case number(Double), string(String), bool(Bool), null, hole, name(String)
        case regex(RegexProgram)
        case array([ID]), object([(String, ID)]), template([ID])
        case unary(String, ID), binary(String, ID, ID), ternary(ID, ID, ID)
        case assign(String, ID, ID), update(ID, delta: Double, prefix: Bool)
        case member(ID, String), subscriptValue(ID, ID), call(ID, [ID]), function(Function)
        case empty, expression(ID), block([ID]), declaration(Declaration, [Binding])
        case functionDeclaration(Function)
        case branch(ID, ID, ID?), whileLoop(ID, ID), doLoop(ID, ID)
        case forLoop(ID?, ID?, ID?, ID), forEach(ID, Declaration?, Bool, ID, ID)
        case switchStatement(ID, [Case]), tryCatch(ID, String?, ID?, ID?)
        case returnValue(ID?), throwValue(ID), breakLoop, continueLoop
    }

    struct Located: Sendable {
        let node: Node
        let site: Site
    }

    let nodes: [Located]
    let root: ID
    let vars: [ID: [String]]
    let references: ExpressionReferences

    subscript(_ id: ID) -> Node { nodes[id].node }
}
