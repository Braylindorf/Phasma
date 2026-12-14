import Foundation

extension Runtime {
    private static let mathConstants: [String: Double] = [
        "E": M_E, "LN2": M_LN2, "LN10": M_LN10, "LOG2E": M_LOG2E, "LOG10E": M_LOG10E,
        "PI": .pi, "SQRT1_2": 0.5.squareRoot(), "SQRT2": 2.0.squareRoot()
    ]

    private static let mathMethods: Set<String> = [
        "abs", "acos", "acosh", "asin", "asinh", "atan", "atanh", "atan2", "cbrt", "ceil", "clz32",
        "cos", "cosh", "exp", "expm1", "f16round", "floor", "fround", "hypot", "imul", "log", "log1p",
        "log10", "log2", "max", "min", "pow", "random", "round", "sign", "sin", "sinh", "sqrt",
        "sumPrecise", "tan", "tanh", "trunc"
    ]

    func staticMember(_ type: String, _ name: String) throws -> JSValue {
        switch type {
        case "Math":
            if let value = Self.mathConstants[name] { return .number(value) }
            if Self.mathMethods.contains(name) { return .builtin(.math(name)) }
        case "Number":
            switch name {
            case "EPSILON": return .number(Double.ulpOfOne)
            case "MAX_SAFE_INTEGER": return .number(9_007_199_254_740_991)
            case "MIN_SAFE_INTEGER": return .number(-9_007_199_254_740_991)
            case "MAX_VALUE": return .number(.greatestFiniteMagnitude)
            case "MIN_VALUE": return .number(.leastNonzeroMagnitude)
            case "NaN": return .number(.nan)
            case "POSITIVE_INFINITY": return .number(.infinity)
            case "NEGATIVE_INFINITY": return .number(-.infinity)
            case "isNaN", "isFinite", "isInteger", "isSafeInteger", "parseInt", "parseFloat":
                return .builtin(.staticMethod(type, name))
            default: break
            }
        case "Array" where ["isArray", "of", "from"].contains(name):
            return .builtin(.staticMethod(type, name))
        case "String" where ["fromCharCode", "fromCodePoint"].contains(name):
            return .builtin(.staticMethod(type, name))
        case "Object" where ["keys", "values", "entries", "hasOwn"].contains(name):
            return .builtin(.staticMethod(type, name))
        default: break
        }
        return .undefined
    }

    func staticCall(_ type: String, method: String, _ args: [JSValue]) throws -> JSValue {
        switch (type, method) {
        case ("Math", _): throw error("Math is a namespace and cannot be called.")
        case ("Number", ""): return .number(args.isEmpty ? 0 : try number(args[0]))
        case ("String", ""): return .string(args.isEmpty ? "" : try string(args[0]))
        case ("Boolean", ""): return .bool(try truth(args.at(0)))
        case ("Object", ""):
            let value = args.at(0)
            return value.isNullish ? try object([]) : value
        case ("Array", ""):
            if args.count == 1, case .number(let count) = try read(args[0]) {
                guard let n = Int(exactly: count), n >= 0 else { throw error("The array length is invalid.") }
                try checkCollection(n)
                return try array(Array(repeating: .hole, count: n))
            }
            return try array(args)
        case ("Array", "isArray"): return .bool(try isArray(read(args.at(0))))
        case ("Array", "of"): return try array(args)
        case ("Array", "from"):
            let input = try read(args.at(0))
            var items: [JSValue]
            switch input {
            case .array(let id): items = arrays[id].map { $0.isHole ? .undefined : $0 }
            case .object:
                let requested = try number(member(input, "length"))
                let count = integer(requested, lower: 0, upper: Self.collectionLimit + 1)
                try checkCollection(count)
                try charge(count)
                items = try (0..<count).map { try member(input, String($0)) }
            default:
                items = try iteration(input, keys: false)
            }
            if !args.isUndefined(1) {
                try requireCallable(args[1])
                items = try items.enumerated().map { try call(args[1], [$0.element, .number(Double($0.offset))]) }
            }
            return try array(items)
        case ("String", "fromCharCode"):
            try charge(args.count)
            return .string(try boundedString(String(
                decoding: args.map { try UInt16(truncatingIfNeeded: int32($0)) }, as: UTF16.self)))
        case ("String", "fromCodePoint"):
            var text = String.UnicodeScalarView()
            for value in args {
                try charge()
                let number = try self.number(value)
                guard let point = UInt32(exactly: number), let scalar = Unicode.Scalar(point) else {
                    throw error("The Unicode code point is out of range.")
                }
                text.append(scalar)
            }
            return .string(try boundedString(String(text)))
        case ("Object", "hasOwn"):
            let value = try read(args.at(0))
            let key = try string(args.at(1))
            switch value {
            case .array(let id): return .bool(key == "length" || (canonicalIndex(key).map(arrays[id].hasElement) ?? false))
            case .object(let id): return .bool(objects[id][key] != nil)
            default: return .bool(false)
            }
        case ("Object", _):
            let input = try read(args.at(0))
            let keys: [JSValue]
            switch input {
            case .object, .array, .string: keys = try iteration(input, keys: true)
            case .undefined, .null: throw error("Object members need a non-null value.")
            default: keys = []
            }
            try checkCollection(keys.count)
            if method == "keys" { return try array(keys) }
            return try array(keys.map { key in
                let value = try member(input, string(key))
                return method == "entries" ? try array([key, value]) : value
            })
        case ("Number", "parseInt"), ("Number", "parseFloat"):
            return try invoke(.global(method), args)
        case ("Number", _):
            guard case .number(let number) = try read(args.at(0)) else { return .bool(false) }
            switch method {
            case "isNaN": return .bool(number.isNaN)
            case "isFinite": return .bool(number.isFinite)
            case "isInteger": return .bool(number.isFinite && number.rounded(.towardZero) == number)
            default: return .bool(abs(number) <= 9_007_199_254_740_991 && number.rounded(.towardZero) == number)
            }
        default: throw error("The method “\(type).\(method)” is unsupported.")
        }
    }

    func mathCall(_ name: String, _ args: [JSValue]) throws -> JSValue {
        switch name {
        case "random": return .number(nextRandom())
        case "max", "min", "hypot":
            return try aggregateMath(name, args)
        case "sumPrecise":
            return try sumPrecise(args.at(0))
        case "clz32": return .number(Double(try UInt32(bitPattern: int32(args.at(0))).leadingZeroBitCount))
        case "imul": return .number(Double(try int32(args.at(0)) &* int32(args.at(1))))
        default: break
        }
        let x = try number(args.at(0))
        let value: Double
        switch name {
        case "abs": value = abs(x)
        case "acos": value = acos(x)
        case "acosh": value = acosh(x)
        case "asin": value = asin(x)
        case "asinh": value = asinh(x)
        case "atan": value = atan(x)
        case "atanh": value = atanh(x)
        case "atan2": value = try atan2(x, number(args.at(1)))
        case "cbrt": value = cbrt(x)
        case "ceil": value = ceil(x)
        case "cos": value = cos(x)
        case "cosh": value = cosh(x)
        case "exp": value = exp(x)
        case "expm1": value = expm1(x)
        case "f16round": value = Double(Float16(x))
        case "floor": value = floor(x)
        case "fround": value = Double(Float(x))
        case "log": value = log(x)
        case "log1p": value = log1p(x)
        case "log2": value = log2(x)
        case "log10": value = log10(x)
        case "pow": value = try arithmetic("**", x, number(args.at(1)))
        case "round":
            let base = floor(x)
            let rounded = x - base >= 0.5 ? base + 1 : base
            value = rounded == 0 && x.sign == .minus ? -0.0 : rounded
        case "sign": value = x.isNaN || x == 0 ? x : (x < 0 ? -1 : 1)
        case "sin": value = sin(x)
        case "sinh": value = sinh(x)
        case "sqrt": value = sqrt(x)
        case "tan": value = tan(x)
        case "tanh": value = tanh(x)
        case "trunc": value = trunc(x)
        default: throw error("The Math method “\(name)” is unsupported.")
        }
        return .number(value)
    }

    private func aggregateMath(_ name: String, _ args: [JSValue]) throws -> JSValue {
        var result: Double = name == "max" ? -.infinity : name == "min" ? .infinity : 0
        for arg in args {
            try charge()
            let number = try self.number(arg)
            if name == "hypot" { result = hypot(result, number) }
            else if number.isNaN || result.isNaN { result = .nan }
            else if number == 0 && result == 0 {
                if name == "min" { result = number.sign == .minus || result.sign == .minus ? -0.0 : 0 }
                else { result = number.sign == .plus || result.sign == .plus ? 0 : -0.0 }
            } else {
                result = name == "max" ? max(number, result) : min(number, result)
            }
        }
        return .number(result)
    }

    private func sumPrecise(_ input: JSValue) throws -> JSValue {
        guard case .array(let id) = try read(input) else { throw error("Math.sumPrecise needs an array of numbers.") }
        var positive = SumMagnitude()
        var negative = SumMagnitude()
        var allNegativeZero = true
        var positiveInfinity = false
        var negativeInfinity = false
        var nan = false
        for item in arrays[id] {
            try charge()
            guard case .number(let value) = try read(item) else { throw error("Math.sumPrecise needs numeric values.") }
            if value != 0 || value.sign != .minus { allNegativeZero = false }
            if value == .infinity { positiveInfinity = true; continue }
            if value == -.infinity { negativeInfinity = true; continue }
            if value.isNaN { nan = true; continue }
            if value.sign == .minus { negative.add(value) }
            else { positive.add(value) }
        }
        if nan || (positiveInfinity && negativeInfinity) { return .number(.nan) }
        if positiveInfinity { return .number(.infinity) }
        if negativeInfinity { return .number(-.infinity) }
        if allNegativeZero { return .number(-0.0) }
        if positive.isLess(than: negative) {
            negative.subtract(positive)
            return .number(-negative.rounded())
        }
        positive.subtract(negative)
        return .number(positive.rounded())
    }
}


// Each finite binary64 value is an integer multiple of the smallest subnormal, 2^-1074.
// Accumulate both signs exactly, then subtract and round once, including after cancellation.
private struct SumMagnitude {
    // 2,098 bits for one binary64 magnitude, plus 14 bits for up to 16,384 terms.
    private var words = Array(repeating: UInt64(0), count: 33)
    private static let fractionMask: UInt64 = (1 << 52) - 1

    mutating func add(_ value: Double) {
        let bits = value.bitPattern
        let exponent = Int((bits >> 52) & 0x7ff)
        let mantissa = (bits & Self.fractionMask) | (exponent == 0 ? 0 : 1 << 52)
        let shift = max(0, exponent - 1)
        let word = shift / 64
        let offset = shift % 64
        add(mantissa << offset, to: word)
        if offset != 0 { add(mantissa >> (64 - offset), to: word + 1) }
    }

    private mutating func add(_ bits: UInt64, to word: Int) {
        var index = word
        var carry = bits
        while carry != 0 {
            let (sum, overflow) = words[index].addingReportingOverflow(carry)
            words[index] = sum
            carry = overflow ? 1 : 0
            index += 1
        }
    }

    func isLess(than other: Self) -> Bool {
        for index in words.indices.reversed() where words[index] != other.words[index] {
            return words[index] < other.words[index]
        }
        return false
    }

    mutating func subtract(_ other: Self) {
        var borrow: UInt64 = 0
        for index in words.indices {
            let (difference, borrowed) = words[index].subtractingReportingOverflow(other.words[index])
            let (adjusted, extra) = difference.subtractingReportingOverflow(borrow)
            words[index] = adjusted
            borrow = borrowed || extra ? 1 : 0
        }
    }

    func rounded() -> Double {
        guard let top = words.lastIndex(where: { $0 != 0 }) else { return 0 }
        var highest = top * 64 + 63 - words[top].leadingZeroBitCount
        if highest <= 52 { return Double(bitPattern: words[0]) }
        let shift = highest - 52
        let word = shift / 64
        let offset = shift % 64
        var mantissa = words[word] >> offset
        if offset != 0, word + 1 <= top { mantissa |= words[word + 1] << (64 - offset) }
        let half = shift - 1
        let halfWord = half / 64
        let halfBit = UInt64(1) << (half % 64)
        if words[halfWord] & halfBit != 0 {
            let sticky = words[halfWord] & (halfBit - 1) != 0 || words[..<halfWord].contains { $0 != 0 }
            if sticky || mantissa & 1 != 0 { mantissa += 1 }
        }
        if mantissa == 1 << 53 {
            highest += 1
            mantissa >>= 1
        }
        let exponent = highest - 51
        if exponent >= 2047 { return .infinity }
        return Double(bitPattern: (UInt64(exponent) << 52) | (mantissa & Self.fractionMask))
    }
}
