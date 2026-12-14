import PhasmaCore

/// Literal layer and effect names used in expression calls.
public struct ExpressionReferences: Hashable, Sendable {
    public internal(set) var layers: Set<String> = []
    public internal(set) var effects: Set<String> = []

    public init() {}
}

/// A compiled expression. Compile once, evaluate for every frame; safe to share between threads.
public struct ExpressionProgram: Sendable {
    public let source: String
    private let syntax: Syntax
    private let fast: FastExpression?
    package let controlInputs: ControlExpressionInputs?

    /// Compiles `source`. Throws an `ExpressionError` naming the problem and where it is.
    public init(source: String) throws(ExpressionError) {
        self.source = source
        do {
            var lexer = try Lexer(source)
            var parser = Parser(try lexer.scan())
            syntax = try parser.parse()
            fast = FastExpression(syntax)
            controlInputs = ControlExpressionInputs(syntax)
        } catch let diagnostic as ExpressionError {
            throw diagnostic
        } catch {
            throw Site().error("The expression could not be compiled.")
        }
    }

    /// Runs the expression and returns the property's new value, of the same kind as
    /// `context.value` (a number result for a number property, an array of the right length for a
    /// vector or colour, a string for Source Text). Throws an `ExpressionError` on a runtime error, a
    /// result of the wrong kind, or when the step budget runs out.
    public func evaluate(_ context: ExpressionContext, host: any ExpressionHost) throws(ExpressionError) -> PropertyValue {
        let inherited = ExpressionExecution.budget
        if let fast, inherited == nil, context.stepBudget >= fast.cost,
           let result = fast.evaluate(context) { return result }
        do {
            if let inherited {
                return try Runtime(syntax, context: context, host: host, budget: inherited).run(reentrant: true)
            }
            let budget = ExecutionBudget(context.stepBudget)
            return try ExpressionExecution.$budget.withValue(budget) {
                try Runtime(syntax, context: context, host: host, budget: budget).run()
            }
        } catch let failure as ExecutionLimit {
            throw failure.diagnostic
        } catch let diagnostic as ExpressionError {
            throw diagnostic
        } catch {
            throw Site().error("The expression could not be evaluated.")
        }
    }

    /// The names After Effects' expression language defines that this interpreter supports, for the
    /// expression editor's completion list.
    public static var supportedGlobals: [String] { globals }

    /// Finds string literals passed as layer names or effect names, ignoring comments and strings
    /// that merely contain expression source. Computed names are resolved only when the expression runs.
    public static func references(in source: String) throws(ExpressionError) -> ExpressionReferences {
        try ExpressionProgram(source: source).syntax.references
    }
}
