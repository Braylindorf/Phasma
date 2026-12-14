import PhasmaCore

/// Straight-line numeric expressions can run on inline storage. The general interpreter handles
/// coercion, diagnostics, mutable arrays and any expression that can reenter a host.
struct FastExpression: Sendable {
    enum Operation: String, Sendable {
        case add = "+", subtract = "-", multiply = "*", divide = "/"

        func apply(_ a: SIMD4<Double>, _ b: SIMD4<Double>) -> SIMD4<Double> {
            switch self {
            case .add: a + b
            case .subtract: a - b
            case .multiply: a * b
            case .divide: a / b
            }
        }
    }

    indirect enum Node: Sendable {
        case literal(Double), time, value
        case array(Node, Node, Node?, Node?)
        case negate(Node), binary(Operation, Node, Node)
        case wiggle(Double, Double)
    }

    struct Numeric {
        var components: SIMD4<Double>
        var count: Int

        init(_ number: Double) {
            components = SIMD4(repeating: number)
            count = 0
        }

        init(_ x: Double, _ y: Double, _ z: Double, _ w: Double, count: Int) {
            components = SIMD4(x, y, z, w)
            self.count = count
        }
    }

    let node: Node
    let cost: Int

    init?(_ syntax: Syntax) {
        guard case .block(let body) = syntax[syntax.root], body.count == 1,
              case .expression(let expression) = syntax[body[0]] else { return nil }
        var steps = 3
        guard let root = Self.compile(expression, syntax: syntax, depth: 0, steps: &steps, isRoot: true) else {
            return nil
        }
        node = root
        // Covers tree visits, value coercion and vector work in the general path.
        cost = steps * 16
    }

    private static func compile(_ id: Syntax.ID, syntax: Syntax, depth: Int, steps: inout Int, isRoot: Bool = false) -> Node? {
        guard depth < 32 else { return nil }
        steps += 1
        switch syntax[id] {
        case .number(let number): return .literal(number)
        case .name("time"): return .time
        case .name("value"): return .value
        case .unary("-", let child):
            return compile(child, syntax: syntax, depth: depth + 1, steps: &steps).map(Node.negate)
        case .binary(let op, let left, let right):
            guard let operation = Operation(rawValue: op),
                  let a = compile(left, syntax: syntax, depth: depth + 1, steps: &steps),
                  let b = compile(right, syntax: syntax, depth: depth + 1, steps: &steps) else { return nil }
            return .binary(operation, a, b)
        case .array(let items) where (2...4).contains(items.count):
            let values = items.compactMap { compile($0, syntax: syntax, depth: depth + 1, steps: &steps) }
            guard values.count == items.count else { return nil }
            return .array(values[0], values[1], values.count > 2 ? values[2] : nil, values.count > 3 ? values[3] : nil)
        case .call(let callee, let arguments) where isRoot && arguments.count == 2:
            guard case .name("wiggle") = syntax[callee],
                  case .number(let frequency) = syntax[arguments[0]],
                  case .number(let amplitude) = syntax[arguments[1]] else { return nil }
            steps += 3
            return .wiggle(frequency, amplitude)
        default: return nil
        }
    }

    func evaluate(_ context: ExpressionContext) -> PropertyValue? {
        let base: Numeric
        switch context.value {
        case .number(let number): base = Numeric(number)
        case .vec2(let v): base = Numeric(v.x, v.y, 0, 0, count: 2)
        case .vec3(let v): base = Numeric(v.x, v.y, v.z, 0, count: 3)
        case .color(let v): base = Numeric(v.red, v.green, v.blue, v.alpha, count: 4)
        default: return nil
        }
        guard let result = calculate(node, base: base, context: context) else { return nil }
        let count = result.count
        let v = result.components
        for i in 0..<max(1, count) where !v[i].isFinite { return nil }
        switch (context.value.kind, count) {
        case (.number, 0): return .number(v.x)
        case (.vec2, 2): return .vec2(Vec2(v.x, v.y))
        case (.vec2, 3) where context.address.path == .position: return .vec2(Vec2(v.x, v.y))
        case (.vec3, 3): return .vec3(Vec3(v.x, v.y, v.z))
        case (.color, 4): return .color(RGBAColor(red: v.x, green: v.y, blue: v.z, alpha: v.w))
        default: return nil
        }
    }

    private func calculate(_ node: Node, base: Numeric, context: ExpressionContext) -> Numeric? {
        switch node {
        case .literal(let number): return Numeric(number)
        case .time: return Numeric(context.time)
        case .value: return base
        case .negate(let child):
            guard var result = calculate(child, base: base, context: context) else { return nil }
            result.components = -result.components
            if result.count != 0 {
                for i in result.count..<4 { result.components[i] = 0 }
            }
            return result
        case .binary(let op, let left, let right):
            guard var a = calculate(left, base: base, context: context),
                  let b = calculate(right, base: base, context: context) else { return nil }
            a.components = op.apply(a.components, b.components)
            a.count = max(a.count, b.count)
            if a.count != 0 {
                for i in a.count..<4 { a.components[i] = 0 }
            }
            return a
        case .array(let first, let second, let third, let fourth):
            guard let x = calculate(first, base: base, context: context), x.count == 0,
                  let y = calculate(second, base: base, context: context), y.count == 0 else { return nil }
            var result = Numeric(x.components.x, y.components.x, 0, 0, count: 2)
            if let third {
                guard let component = calculate(third, base: base, context: context), component.count == 0 else { return nil }
                result.components.z = component.components.x
                result.count = 3
            }
            if let fourth {
                guard let component = calculate(fourth, base: base, context: context), component.count == 0 else { return nil }
                result.components.w = component.components.x
                result.count = 4
            }
            return result
        case .wiggle(let frequency, let amplitude):
            guard frequency.isFinite, frequency >= 0, amplitude.isFinite, context.time.isFinite else { return nil }
            if frequency == 0 || amplitude == 0 { return base }
            let seed = stableSeed(context.address)
            guard let point = noiseCoordinate(context.time * frequency + wigglePhase(seed)) else { return nil }
            var result = base
            for channel in 0..<max(1, base.count) {
                result.components[channel] += amplitude * gradientNoise1D(point, seed: channelSeed(seed, channel))
            }
            return result
        }
    }
}
