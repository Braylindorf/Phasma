/// A literal lookup whose resolution can be checked against the current document snapshot.
package struct LiteralControlRead: Hashable, Sendable {
    package enum Layer: Hashable, Sendable {
        case named(String), index(Int)
    }

    package let layer: Layer
    package let effect: String
    package let parameter: String
}

/// A conservative input list for arithmetic expressions over controls. General scripts can
/// call arbitrary host operations and always use the interpreter's normal evaluation path.
package struct ControlExpressionInputs: Sendable {
    package private(set) var reads: [LiteralControlRead] = []
    package private(set) var usesTime = false

    init?(_ syntax: Syntax) {
        guard case .block(let statements) = syntax[syntax.root], statements.count == 1,
              case .expression(let root) = syntax[statements[0]],
              collect(root, in: syntax, depth: 0), !reads.isEmpty else { return nil }
    }

    private mutating func collect(_ id: Syntax.ID, in syntax: Syntax, depth: Int) -> Bool {
        guard depth < 32 else { return false }
        switch syntax[id] {
        case .number, .name("value"):
            return true
        case .name("time"):
            usesTime = true
            return true
        case .unary("-", let argument):
            return collect(argument, in: syntax, depth: depth + 1)
        case .binary(let op, let left, let right) where ["+", "-", "*", "/"].contains(op):
            return collect(left, in: syntax, depth: depth + 1) && collect(right, in: syntax, depth: depth + 1)
        case .array(let values) where (2...4).contains(values.count):
            return values.allSatisfy { collect($0, in: syntax, depth: depth + 1) }
        default:
            let lookup: Syntax.ID
            if case .member(let base, "value") = syntax[id] { lookup = base }
            else { lookup = id }
            guard let read = Self.read(lookup, in: syntax) else { return false }
            if !reads.contains(read) { reads.append(read) }
            return reads.count <= 8
        }
    }

    private static func read(_ id: Syntax.ID, in syntax: Syntax) -> LiteralControlRead? {
        guard case .call(let effectCall, let parameters) = syntax[id], parameters.count == 1,
              case .call(let effectMember, let effects) = syntax[effectCall], effects.count == 1,
              case .member(let layerCall, "effect") = syntax[effectMember],
              case .call(let layerMember, let layers) = syntax[layerCall], layers.count == 1,
              case .member(let comp, "layer") = syntax[layerMember], case .name("thisComp") = syntax[comp],
              let effect = stepName(effects[0], in: syntax), let parameter = stepName(parameters[0], in: syntax) else { return nil }
        let layer: LiteralControlRead.Layer
        switch syntax[layers[0]] {
        case .string(let name): layer = .named(name)
        case .number(let value):
            guard let index = Int(exactly: value), index > 0 else { return nil }
            layer = .index(index)
        default: return nil
        }
        return LiteralControlRead(layer: layer, effect: effect, parameter: parameter)
    }

    private static func stepName(_ id: Syntax.ID, in syntax: Syntax) -> String? {
        switch syntax[id] {
        case .string(let name): return name
        case .number(let value): return Int(exactly: value).flatMap { $0 > 0 ? String($0) : nil }
        default: return nil
        }
    }
}
