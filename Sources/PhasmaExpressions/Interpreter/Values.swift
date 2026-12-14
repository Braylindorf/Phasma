import Foundation
import PhasmaCore

struct PropertyProxy: Equatable, Sendable {
    let layer: ExpressionLayer?
    let steps: [String]
    let address: PropertyAddress?

    init(layer: ExpressionLayer?, steps: [String], address: PropertyAddress? = nil) {
        self.layer = layer
        self.steps = steps
        self.address = address
    }
}

enum Callable: Sendable {
    case global(String), math(String), staticMethod(String, String)
    case property(PropertyProxy, String), composition(ExpressionComposition, String)
    case layer(ExpressionLayer, String), marker(ExpressionLayer?, UUID, String)
    case style(TextDocument, String), regex(RegexValue, String)
    case array(Int, String), string(String, String), number(Double, String)
}

enum JSValue: Sendable {
    case number(Double), bool(Bool), string(String), null, undefined, hole
    case array(Int), object(Int), function(Int), namespace(String)
    // Keep numbers and array handles compact on the interpreter stack and in collection storage.
    indirect case builtin(Callable), composition(ExpressionComposition), layer(ExpressionLayer), property(PropertyProxy)
    case regex(RegexValue)
    indirect case key(ExpressionKey), markers(ExpressionLayer?, UUID), opaque(PropertyValue)

    var isNullish: Bool {
        switch self {
        case .null, .undefined, .hole: true
        default: false
        }
    }

    var type: String {
        switch self {
        case .number: "number"
        case .bool: "boolean"
        case .string: "string"
        case .undefined, .hole: "undefined"
        case .namespace("Math"): "object"
        case .function, .builtin, .namespace: "function"
        default: "object"
        }
    }
}

func numberText(_ number: Double) -> String {
    if number.isNaN { return "NaN" }
    if number == .infinity { return "Infinity" }
    if number == -.infinity { return "-Infinity" }
    if number == 0 { return "0" }
    if abs(number) < 1e21, let integer = Int64(exactly: number) { return String(integer) }
    let swift = String(number)
    let parts = swift.split(separator: "e")
    guard parts.count == 2, let exponent = Int(parts[1]) else { return swift }
    let negative = number < 0
    let unsigned = negative ? parts[0].dropFirst() : parts[0][...]
    let digits = unsigned.filter { $0 != "." }
    if (-6...20).contains(exponent) {
        let offset = 1 + exponent
        let prefix = negative ? "-" : ""
        if offset <= 0 { return prefix + "0." + String(repeating: "0", count: -offset) + digits }
        if offset >= digits.count { return prefix + digits + String(repeating: "0", count: offset - digits.count) }
        return prefix + digits.prefix(offset) + "." + digits.dropFirst(offset)
    }
    let mantissa = parts[0].hasSuffix(".0") ? String(parts[0].dropLast(2)) : String(parts[0])
    return mantissa + "e" + (exponent >= 0 ? "+" : "") + String(exponent)
}

func indexValue(_ value: Double) -> Int? { Int(exactly: value.rounded(.towardZero)) }

extension Runtime {
    func fromProperty(_ value: PropertyValue) throws -> JSValue {
        switch value {
        case .number(let number): return .number(number)
        case .string(let text): return .string(try boundedString(text))
        case .text(let document): return .string(try boundedString(document.text))
        case .bool(let value): return .bool(value)
        case .choice(let index): return .number(Double(index))
        default:
            if let components = value.components { return try numericArray(components) }
            return .opaque(value)
        }
    }

    func result(_ raw: JSValue) throws -> PropertyValue {
        let value = try read(raw)
        switch (context.value, value) {
        case (.number, .number(let number)) where number.isFinite:
            return .number(number)
        case (.string, .string(let text)):
            return .string(text)
        case (.text(var document), .string(let text)):
            if text != document.text {
                document.text = text
                document.runs.removeAll()
            }
            return .text(document)
        case (.bool, .bool(let value)):
            return .bool(value)
        case (.bool, .number(let value)) where (value == 0 || value == 1) && isCheckboxControl(context.address):
            return .bool(value == 1)
        case (.choice, .number(let value)):
            if let choice = Int(exactly: value), choice >= 0 { return .choice(choice) }
        case (_, .opaque(let value)) where value.kind == context.value.kind:
            return value
        case (.vec2, .array), (.vec3, .array), (.color, .array):
            let values = try components(value, strict: true)
            let kind = context.value.kind
            let dropsZ = kind == .vec2 && context.address.path == .position && values.count == 3
            if (values.count == kind.dimensions || dropsZ), values.allSatisfy(\.isFinite),
               let converted = PropertyValue.fromComponents(values, kind: kind) {
                return converted
            }
        default:
            break
        }
        throw error("The expression must return a finite \(context.value.kind.rawValue) value of the correct dimensions.")
    }

    func read(_ value: JSValue) throws -> JSValue {
        if case .property(let property) = value {
            return try propertyValue(property, time: context.time)
        }
        return value
    }

    func truth(_ value: JSValue) throws -> Bool {
        switch try read(value) {
        case .null, .undefined, .hole: return false
        case .bool(let value): return value
        case .number(let number): return number != 0 && !number.isNaN
        case .string(let text): return !text.isEmpty
        default: return true
        }
    }

    func string(_ value: JSValue) throws -> String {
        switch try read(value) {
        case .string(let text): return text
        case .number(let number): return numberText(number)
        case .bool(let value): return value ? "true" : "false"
        case .null: return "null"
        case .undefined, .hole: return "undefined"
        case .array(let id): return try join(id, separator: ",")
        case .function, .builtin: return "function () { [expression code] }"
        default: return "[object Object]"
        }
    }

    func number(_ value: JSValue) throws -> Double {
        switch try read(value) {
        case .number(let number): return number
        case .bool(let value): return value ? 1 : 0
        case .null: return 0
        case .undefined, .hole: return .nan
        case .string, .array:
            let text = try string(value).trimmingCharacters(in: .whitespacesAndNewlines)
            try charge(1 + text.utf8.count / 32)
            if text.isEmpty { return 0 }
            if ["Infinity", "+Infinity"].contains(text) { return .infinity }
            if text == "-Infinity" { return -.infinity }
            if text.hasPrefix("0x") || text.hasPrefix("0X") { return parseDigits(text.dropFirst(2), radix: 16, prefix: false) }
            if text.hasPrefix("0b") || text.hasPrefix("0B") { return parseDigits(text.dropFirst(2), radix: 2, prefix: false) }
            if text.hasPrefix("0o") || text.hasPrefix("0O") { return parseDigits(text.dropFirst(2), radix: 8, prefix: false) }
            guard text.utf8.allSatisfy({ (48...57).contains($0) || [43, 45, 46, 69, 101].contains($0) }) else { return .nan }
            return Double(text) ?? .nan
        default: return .nan
        }
    }

    func components(_ raw: JSValue, strict: Bool = false) throws -> [Double] {
        let value = try read(raw)
        if case .array(let id) = value {
            let values = arrays[id]
            try charge(values.count)
            return try values.map { item in
                if strict {
                    guard case .number(let component) = try read(item) else {
                        throw error("A vector or colour result needs numeric components.")
                    }
                    return component
                }
                return try number(item)
            }
        }
        return [try number(value)]
    }

    func numericArray(_ values: [Double]) throws -> JSValue {
        try array(values.map(JSValue.number))
    }

    func strictEqual(_ lhs: JSValue, _ rhs: JSValue) throws -> Bool {
        switch (lhs, rhs) {
        case (.undefined, .undefined), (.null, .null): return true
        case (.number(let a), .number(let b)): return a == b
        case (.string(let a), .string(let b)):
            try charge(1 + min(a.utf8.count, b.utf8.count) / 32)
            return a.utf16.elementsEqual(b.utf16)
        case (.bool(let a), .bool(let b)): return a == b
        case (.array(let a), .array(let b)), (.object(let a), .object(let b)), (.function(let a), .function(let b)): return a == b
        case (.layer(let a), .layer(let b)): return a.layerID == b.layerID
        case (.composition(let a), .composition(let b)): return a.compositionID == b.compositionID
        case (.key(let a), .key(let b)): return a == b
        case (.namespace(let a), .namespace(let b)): return a == b
        case (.regex(let a), .regex(let b)): return a === b
        default: return false
        }
    }

    func looseEqual(_ lhs: JSValue, _ rhs: JSValue) throws -> Bool {
        if try strictEqual(lhs, rhs) || (lhs.isNullish && rhs.isNullish) { return true }
        if lhs.isNullish || rhs.isNullish || lhs.type == rhs.type { return false }
        switch (lhs, rhs) {
        case (.number, .string), (.string, .number), (.bool, _), (_, .bool):
            return try number(lhs) == number(rhs)
        case (.array, .string), (.string, .array):
            return try string(lhs) == string(rhs)
        case (.array, .number), (.number, .array):
            return try number(lhs) == number(rhs)
        default: return false
        }
    }

    func int32(_ value: JSValue) throws -> Int32 {
        let n = try number(value)
        guard n.isFinite else { return 0 }
        let bits = Int64(n.rounded(.towardZero).truncatingRemainder(dividingBy: 4_294_967_296))
        return Int32(truncatingIfNeeded: bits)
    }

    func binary(_ op: String, _ left: JSValue, _ right: JSValue) throws -> JSValue {
        if op == "," { return right }
        let a = try read(left)
        let b = try read(right)
        if ["+", "-", "*", "/"].contains(op), isArray(a) || isArray(b), a.type != "string", b.type != "string" {
            return try vectorBinary(op, a, b)
        }
        switch op {
        case "+":
            if usesStringAddition(a) || usesStringAddition(b) {
                return .string(try concatenate(string(a), string(b)))
            }
            return .number(try number(a) + number(b))
        case "-", "*", "/", "%", "**":
            return .number(arithmetic(op, try number(a), try number(b)))
        case "==": return .bool(try looseEqual(a, b))
        case "!=": return .bool(try !looseEqual(a, b))
        case "===": return .bool(try strictEqual(a, b))
        case "!==": return .bool(try !strictEqual(a, b))
        case "<", "<=", ">", ">=":
            if case .string(let x) = a, case .string(let y) = b {
                try charge(1 + min(x.utf8.count, y.utf8.count) / 16)
                let equal = x.utf16.elementsEqual(y.utf16)
                let less = x.utf16.lexicographicallyPrecedes(y.utf16)
                return .bool(compare(op, less: less, equal: equal))
            }
            let x = try number(a)
            let y = try number(b)
            return .bool(!x.isNaN && !y.isNaN && compare(op, less: x < y, equal: x == y))
        case "&": return .number(Double(try int32(a) & int32(b)))
        case "|": return .number(Double(try int32(a) | int32(b)))
        case "^": return .number(Double(try int32(a) ^ int32(b)))
        case "<<": return .number(Double(try int32(a) << (int32(b) & 31)))
        case ">>": return .number(Double(try int32(a) >> (int32(b) & 31)))
        case ">>>": return .number(Double(try UInt32(bitPattern: int32(a)) >> (int32(b) & 31)))
        case "in": return .bool(try hasMember(b, string(a)))
        case "instanceof":
            if case .namespace("Array") = b { return .bool(isArray(a)) }
            if case .namespace("Object") = b { return .bool(a.type == "object" && !a.isNullish) }
            if case .namespace("Number") = b { return .bool(false) }
            if case .namespace("String") = b { return .bool(false) }
            if case .namespace("Boolean") = b { return .bool(false) }
            throw error("The right operand of instanceof must be a supported constructor.")
        default: throw error("The operator “\(op)” is unsupported.")
        }
    }

    private func usesStringAddition(_ value: JSValue) -> Bool {
        switch value {
        case .string, .object, .function, .builtin, .namespace: true
        default: false
        }
    }

    private func compare(_ op: String, less: Bool, equal: Bool) -> Bool {
        switch op {
        case "<": less
        case "<=": less || equal
        case ">": !less && !equal
        default: !less
        }
    }

    func isArray(_ value: JSValue) -> Bool {
        if case .array = value { return true }
        return false
    }

    func vectorBinary(_ op: String, _ a: JSValue, _ b: JSValue) throws -> JSValue {
        let x = try components(a)
        let y = try components(b)
        if !isArray(a), !isArray(b) { return .number(arithmetic(op, x[0], y[0])) }
        let count = max(x.count, y.count)
        try charge(count)
        return try numericArray((0..<count).map { index in
            let left = isArray(a) ? (index < x.count ? x[index] : 0) : x[0]
            let right = isArray(b) ? (index < y.count ? y[index] : 0) : y[0]
            return arithmetic(op, left, right)
        })
    }
}

func arithmetic(_ op: String, _ a: Double, _ b: Double) -> Double {
    switch op {
    case "+": return a + b
    case "-": return a - b
    case "*": return a * b
    case "/": return a / b
    case "%": return a.truncatingRemainder(dividingBy: b)
    default:
        if b == 0 { return 1 }
        if a.isNaN || b.isNaN || (abs(a) == 1 && b.isInfinite) { return .nan }
        return pow(a, b)
    }
}

func parseDigits(_ text: Substring, radix: Int, prefix: Bool) -> Double {
    var number = 0.0
    var consumed = false
    for byte in text.utf8 {
        let digit: Int
        switch byte {
        case 48...57: digit = Int(byte - 48)
        case 65...90: digit = Int(byte - 65) + 10
        case 97...122: digit = Int(byte - 97) + 10
        default: digit = radix
        }
        guard digit < radix else { return prefix && consumed ? number : .nan }
        consumed = true
        number = number * Double(radix) + Double(digit)
    }
    return consumed ? number : .nan
}
