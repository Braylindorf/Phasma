import Synchronization

/// A host can synchronously reenter ExpressionProgram without extending the protocol.
enum ExpressionExecution {
    @TaskLocal static var budget: ExecutionBudget?
}

struct ExecutionLimit: Error {
    let diagnostic: ExpressionError
}

final class ExecutionBudget: Sendable {
    private struct State {
        var remaining: Int
        var calls = 0
        var syntaxDepth = 0
        var failure: ExpressionError?
    }

    private let state: Mutex<State>
    init(_ steps: Int) { state = Mutex(State(remaining: max(0, steps))) }

    func charge(_ count: Int, at site: Site) throws {
        try state.withLock { state in
            try Self.charge(count, at: site, state: &state)
        }
    }

    private static func charge(_ count: Int, at site: Site, state: inout State) throws {
        if let diagnostic = state.failure { throw ExecutionLimit(diagnostic: diagnostic) }
        guard count <= state.remaining else {
            let diagnostic = site.error("The expression exceeded its step budget.")
            state.failure = diagnostic
            throw ExecutionLimit(diagnostic: diagnostic)
        }
        state.remaining -= count
    }

    func enterSyntax(at site: Site) throws {
        try state.withLock { state in
            try Self.charge(1, at: site, state: &state)
            guard state.syntaxDepth < 64 else {
                let nesting = state.calls > 12 ? "call depth" : "evaluation depth"
                let diagnostic = site.error("The expression exceeded its \(nesting) limit.")
                state.failure = diagnostic
                throw ExecutionLimit(diagnostic: diagnostic)
            }
            state.syntaxDepth += 1
        }
    }

    func leaveSyntax() { state.withLock { $0.syntaxDepth -= 1 } }

    func enter(at site: Site, weight: Int = 1) throws {
        try state.withLock { state in
            if let diagnostic = state.failure { throw ExecutionLimit(diagnostic: diagnostic) }
            // Include calls through the host, whose Swift stack frames are outside the interpreter.
            guard state.calls <= 24 - weight else {
                let diagnostic = site.error("The expression exceeded its call depth limit.")
                state.failure = diagnostic
                throw ExecutionLimit(diagnostic: diagnostic)
            }
            state.calls += weight
        }
    }

    func leave(weight: Int = 1) { state.withLock { $0.calls -= weight } }

    func stop(_ message: String, at site: Site) throws -> Never {
        let error = state.withLock { state in
            let diagnostic = state.failure ?? site.error(message)
            state.failure = diagnostic
            return diagnostic
        }
        throw ExecutionLimit(diagnostic: error)
    }
}
