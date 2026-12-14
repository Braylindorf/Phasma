import Foundation

extension Runtime {
    static let stringMethods: Set<String> = [
        "toString", "valueOf", "toUpperCase", "toLowerCase", "trim", "trimStart", "trimEnd", "concat",
        "repeat", "padStart", "padEnd", "at", "charAt", "charCodeAt", "codePointAt", "slice", "substring",
        "substr", "indexOf", "lastIndexOf", "includes", "startsWith", "endsWith", "split", "replace", "replaceAll", "match"
    ]

    func stringCall(_ text: String, _ method: String, _ args: [JSValue]) throws -> JSValue {
        try charge(1 + text.utf8.count / 16)
        switch method {
        case "toString", "valueOf": return .string(text)
        case "toUpperCase": return .string(try boundedString(text.uppercased()))
        case "toLowerCase": return .string(try boundedString(text.lowercased()))
        case "trim": return .string(text.trimmingCharacters(in: .whitespacesAndNewlines))
        case "trimStart":
            return .string(String(text.drop(while: \.isWhitespace)))
        case "trimEnd":
            return .string(String(text.reversed().drop(while: \.isWhitespace).reversed()))
        case "concat":
            return .string(try args.reduce(text) { try concatenate($0, string($1)) })
        case "repeat":
            let count = try number(args.at(0)).rounded(.towardZero)
            guard count.isFinite || count.isNaN, !(count < 0) else { throw error("The repeat count is invalid.") }
            guard !text.isEmpty, count > 0 else { return .string("") }
            guard count <= Double(Self.stringLimit / text.utf8.count) else {
                try limit("The expression exceeded its string size limit.")
            }
            try charge(1 + Int(count) * text.utf8.count / 16)
            return .string(String(repeating: text, count: Int(count)))
        case "padStart", "padEnd":
            return try pad(text, leading: method == "padStart", args)
        case "match": return try regexMatch(text, args)
        case "split":
            return try split(text, args)
        case "replace", "replaceAll":
            return try replace(text, all: method == "replaceAll", args)
        default:
            return try stringIndexCall(text, method, args)
        }
    }

    private func pad(_ text: String, leading: Bool, _ args: [JSValue]) throws -> JSValue {
        let current = text.utf16.count
        let wanted = try number(args.at(0))
        let fill = args.isUndefined(1) ? " " : try string(args[1])
        guard wanted > Double(current), !fill.isEmpty else { return .string(text) }
        guard wanted <= Double(Self.stringLimit) else { try limit("The expression exceeded its string size limit.") }
        let units = Array(fill.utf16)
        let extra = Int(wanted) - current
        try charge(extra)
        let padding = String(decoding: (0..<extra).map { units[$0 % units.count] }, as: UTF16.self)
        return .string(try leading ? concatenate(padding, text) : concatenate(text, padding))
    }

    private func stringIndexCall(_ text: String, _ method: String, _ args: [JSValue]) throws -> JSValue {
        let units = Array(text.utf16)
        let count = units.count
        switch method {
        case "charAt", "charCodeAt", "codePointAt", "at":
            let input = try number(args.at(0))
            let index = integer(input, lower: -count - 1, upper: count)
            let actual = method == "at" && index < 0 ? count + index : index
            guard units.indices.contains(actual) else {
                if method == "charAt" { return .string("") }
                if method == "charCodeAt" { return .number(.nan) }
                return .undefined
            }
            let first = units[actual]
            if method == "charCodeAt" { return .number(Double(first)) }
            if method == "codePointAt" {
                if (0xd800...0xdbff).contains(first), actual + 1 < count, (0xdc00...0xdfff).contains(units[actual + 1]) {
                    return .number(Double(0x10000 + (Int(first) - 0xd800) * 1024 + Int(units[actual + 1]) - 0xdc00))
                }
                return .number(Double(first))
            }
            return .string(String(decoding: [first], as: UTF16.self))
        case "slice", "substring", "substr":
            let first = try number(args.at(0))
            let second = args.isUndefined(1) ? Double(count) : try number(args[1])
            let start: Int
            let end: Int
            if method == "substring" {
                let a = integer(first, lower: 0, upper: count)
                let b = integer(second, lower: 0, upper: count)
                start = min(a, b)
                end = max(a, b)
            } else {
                start = relative(first, count)
                end = method == "substr" ? start + integer(second, lower: 0, upper: count - start)
                    : max(start, relative(second, count))
            }
            return .string(String(decoding: units[start..<end], as: UTF16.self))
        default:
            return try stringSearch(units, method, args)
        }
    }

    private func stringSearch(_ text: [UInt16], _ method: String, _ args: [JSValue]) throws -> JSValue {
        let pattern = Array(try string(args.at(0)).utf16)
        let count = text.count
        let rawIndex = try number(args.at(1))
        let index = integer(rawIndex, lower: 0, upper: count)
        let end = count - pattern.count
        let boolean = ["includes", "startsWith", "endsWith"].contains(method)
        let first: Int
        let last: Int
        let step: Int
        switch method {
        case "startsWith": first = index; last = index; step = 1
        case "endsWith":
            first = (args.isUndefined(1) ? count : index) - pattern.count
            last = first
            step = 1
        case "lastIndexOf":
            first = min(end, rawIndex.isNaN ? count : index)
            last = 0
            step = -1
        default: first = index; last = end; step = 1
        }
        var offset = first
        while offset >= 0, offset <= end, step > 0 ? offset <= last : offset >= last {
            try charge(1 + pattern.count / 16)
            if text[offset..<(offset + pattern.count)].elementsEqual(pattern) {
                return boolean ? .bool(true) : .number(Double(offset))
            }
            offset += step
        }
        return boolean ? .bool(false) : .number(-1)
    }

    private func split(_ text: String, _ args: [JSValue]) throws -> JSValue {
        let raw = args.isUndefined(1) ? UInt32.max : UInt32(bitPattern: try int32(args[1]))
        let count = Int(raw)
        if count == 0 { return try array([]) }
        if args.isUndefined(0) { return try array([.string(text)]) }
        if case .regex(let regex) = try read(args[0]) { return try regexSplit(text, regex.program, limit: count) }
        let separator = try string(args[0])
        if separator.isEmpty {
            let units = text.utf16.prefix(count)
            try checkCollection(units.count)
            try charge(units.count)
            return try array(units.map { .string(String(decoding: [$0], as: UTF16.self)) })
        }
        var result: [JSValue] = []
        var start = text.startIndex
        while result.count < count {
            try checkCollection(result.count + 1)
            try charge(1 + separator.utf8.count / 16)
            guard let match = text.range(of: separator, options: .literal, range: start..<text.endIndex) else {
                result.append(.string(String(text[start...])))
                break
            }
            result.append(.string(String(text[start..<match.lowerBound])))
            start = match.upperBound
        }
        return try array(result)
    }

    private func replace(_ text: String, all: Bool, _ args: [JSValue]) throws -> JSValue {
        let replacement = try read(args.at(1))
        if case .regex(let regex) = try read(args.at(0)) {
            return try regexReplace(text, regex, all: all, replacement: replacement)
        }
        let pattern = try string(args.at(0))
        let isCallback = replacement.type == "function"
        let format = isCallback ? "" : try string(replacement)
        var result = ""
        var copied = text.startIndex
        var search = copied
        var outputBytes = 0

        func append(_ part: Substring) throws {
            outputBytes += part.utf8.count
            guard outputBytes <= Self.stringLimit else { try limit("The expression exceeded its string size limit.") }
            try charge(1 + part.utf8.count / 16)
            result.append(contentsOf: part)
        }

        while true {
            try charge(1 + pattern.utf8.count / 16)
            let range = pattern.isEmpty ? search..<search
                : text.range(of: pattern, options: .literal, range: search..<text.endIndex)
            guard let match = range else { break }
            try append(text[copied..<match.lowerBound])
            if isCallback {
                let offset = text.utf16.distance(from: text.utf16.startIndex, to: match.lowerBound)
                try charge(1 + offset / 16)
                let value = try string(call(replacement, [.string(pattern), .number(Double(offset)), .string(text)]))
                try append(value[...])
            } else {
                var index = format.startIndex
                while index < format.endIndex {
                    let current = index
                    index = format.index(after: index)
                    if format[current] == "$", index < format.endIndex {
                        switch format[index] {
                        case "$": try append("$")
                        case "&": try append(text[match])
                        case "`": try append(text[..<match.lowerBound])
                        case "'": try append(text[match.upperBound...])
                        default:
                            try append(format[current..<index])
                            continue
                        }
                        index = format.index(after: index)
                    } else {
                        try append(format[current..<index])
                    }
                }
            }
            copied = match.upperBound
            if !all || (pattern.isEmpty && search == text.endIndex) { break }
            search = pattern.isEmpty ? text.index(after: search) : match.upperBound
        }
        try append(text[copied...])
        return .string(result)
    }

    func numberCall(_ value: Double, _ method: String, _ args: [JSValue]) throws -> JSValue {
        switch method {
        case "valueOf": return .number(value)
        case "toString":
            let base = args.isUndefined(0) ? 10 : try number(args[0])
            guard let radix = indexValue(base), (2...36).contains(radix) else { throw error("The number base must be between 2 and 36.") }
            if radix == 10 || !value.isFinite { return .string(numberText(value)) }
            if let integer = Int64(exactly: value) { return .string(String(integer, radix: radix)) }
            guard abs(value) < Double(UInt64.max) else { throw error("The number is too large for this base.") }
            let whole = UInt64(abs(value))
            var fraction = abs(value) - Double(whole)
            var result = (value < 0 ? "-" : "") + String(whole, radix: radix)
            if fraction != 0 { result += "." }
            for _ in 0..<53 where fraction != 0 {
                fraction *= Double(radix)
                let digit = Int(fraction)
                result += String(digit, radix: radix)
                fraction -= Double(digit)
            }
            return .string(result)
        default:
            let precision = method == "toPrecision"
            if (precision || method == "toExponential"), args.isUndefined(0) {
                if precision || !value.isFinite { return .string(numberText(value)) }
                let parts = numberText(value).split(separator: "e")
                if parts.count == 2 { return .string(numberText(value)) }
                let components = abs(value).description.split(separator: ".", omittingEmptySubsequences: false)
                let whole = components[0]
                let fraction = components.count > 1 ? components[1] : ""
                let combined = String(whole) + fraction
                let offset = combined.prefix(while: { $0 == "0" }).count
                let exponent = offset == combined.count ? 0 : whole.count - offset - 1
                var digits = String(combined.dropFirst(offset))
                while digits.last == "0" { digits.removeLast() }
                let first = digits.first.map(String.init) ?? "0"
                let mantissa = digits.count > 1 ? first + "." + digits.dropFirst() : first
                return .string((value < 0 ? "-" : "") + mantissa + "e" + (exponent >= 0 ? "+" : "") + String(exponent))
            }
            let input = args.isUndefined(0) ? 0 : try number(args[0])
            let digits = input.isNaN ? 0 : indexValue(input)
            guard let digits, ((precision ? 1 : 0)...100).contains(digits) else {
                throw error("The number of digits is out of range.")
            }
            if !value.isFinite || (method == "toFixed" && abs(value) >= 1e21) {
                return .string(numberText(value))
            }
            let suffix = method == "toFixed" ? "f" : "e"
            if precision {
                let scientific = String(format: "%.*e", digits - 1, value == 0 ? 0 : value)
                let exponent = scientific.split(separator: "e").last.flatMap { Int($0) } ?? 0
                if exponent >= -6 && exponent < digits {
                    return .string(String(format: "%.*f", digits - exponent - 1, value == 0 ? 0 : value))
                }
                return .string(normalizeExponent(scientific))
            }
            if method == "toFixed", digits <= 20 {
                return .string(fixedDecimal(value, digits))
            }
            let formatted = String(format: "%.*" + suffix, digits, value == 0 ? 0 : value)
            return .string(normalizeExponent(formatted))
        }
    }

    private func normalizeExponent(_ text: String) -> String {
        let parts = text.split(separator: "e")
        guard parts.count == 2, let exponent = Int(parts[1]) else { return text }
        return parts[0] + "e" + (exponent >= 0 ? "+" : "") + String(exponent)
    }
}

// ECMA-262 toFixed picks the larger integer when two decimal results are equally close.
private func fixedDecimal(_ value: Double, _ digits: Int) -> String {
    let magnitude = abs(value)
    let scaled = magnitude * pow(10, Double(digits))
    if digits <= 15, scaled < 4_503_599_627_370_496, scaled - floor(scaled) == 0.5 {
        // A binary value is exactly halfway only if scaling by 2^digits yields a half-integer.
        let binaryScaled = scalbn(magnitude, Int32(digits))
        if binaryScaled - floor(binaryScaled) == 0.5 {
            let rounded = String(UInt64(scaled.rounded(.up)))
            let padded = String(repeating: "0", count: max(0, digits + 1 - rounded.count)) + rounded
            let formatted = digits == 0 ? padded : padded.dropLast(digits) + "." + padded.suffix(digits)
            return (value < 0 ? "-" : "") + formatted
        }
    }
    return String(format: "%.*f", digits, value == 0 ? 0 : value)
}
