import Synchronization

/// One regular-expression object, local to an interpreter invocation.
final class RegexValue: Sendable {
    let program: RegexProgram
    private let index = Mutex(0)
    var lastIndex: Int {
        get { index.withLock { $0 } }
        set { index.withLock { $0 = newValue } }
    }

    init(_ program: RegexProgram) { self.program = program }
}

extension Runtime {
    func makeRegex(_ args: [JSValue]) throws -> JSValue {
        let arg = try read(args.at(0))
        if case .regex(let regex) = arg, args.isUndefined(1) { return .regex(RegexValue(regex.program)) }
        let pattern: String
        if case .regex(let regex) = arg { pattern = regex.program.source }
        else { pattern = args.isUndefined(0) ? "" : try string(arg) }
        let flags = args.isUndefined(1) ? "" : try string(args[1])
        try charge(pattern.utf16.count + flags.utf16.count)
        let program = try RegexProgram(pattern, flags: flags, site: site)
        try charge(program.compilationSteps)
        return .regex(RegexValue(program))
    }

    func regexMember(_ regex: RegexValue, _ key: String) -> JSValue {
        switch key {
        case "test", "exec": return .builtin(.regex(regex, key))
        case "lastIndex": return .number(Double(regex.lastIndex))
        case "source": return .string(regex.program.source)
        case "flags": return .string(regex.program.flags)
        case "global": return .bool(regex.program.global)
        case "ignoreCase": return .bool(regex.program.ignoreCase)
        case "multiline": return .bool(regex.program.multiline)
        case "dotAll": return .bool(regex.program.dotAll)
        default: return .undefined
        }
    }

    func regexCall(_ regex: RegexValue, _ method: String, _ args: [JSValue]) throws -> JSValue {
        let source = try string(args.at(0))
        try charge(1 + source.utf16.count / 16)
        let text = Array(source.utf16), start = regex.program.global ? regex.lastIndex : 0
        let match = try regex.program.first(in: text, from: start, charge: charge)
        if regex.program.global { regex.lastIndex = match?.range.upperBound ?? 0 }
        if method == "test" { return .bool(match != nil) }
        return try match.map { try captureArray($0, in: text) } ?? .null
    }

    func regexMatch(_ source: String, _ args: [JSValue]) throws -> JSValue {
        guard case .regex(let regex) = try makeRegexForMatch(args) else { return .null }
        let text = Array(source.utf16)
        let program = regex.program
        if !program.global {
            let match = try program.first(in: text, from: 0, charge: charge)
            return try match.map { try captureArray($0, in: text) } ?? .null
        }

        regex.lastIndex = 0
        var values: [JSValue] = []
        var search = 0
        while let match = try program.first(in: text, from: search, charge: charge) {
            try checkCollection(values.count + 1)
            values.append(.string(try capture(match.range, in: text)))
            search = nextSearch(after: match.range)
        }
        return values.isEmpty ? .null : try array(values)
    }

    private func makeRegexForMatch(_ args: [JSValue]) throws -> JSValue {
        if case .regex(let regex) = try read(args.at(0)) { return .regex(regex) }
        return try makeRegex(Array(args.prefix(1)))
    }

    func regexSplit(_ source: String, _ program: RegexProgram, limit: Int) throws -> JSValue {
        let text = Array(source.utf16)
        if text.isEmpty {
            return try array(program.first(in: text, from: 0, charge: charge) == nil ? [.string("")] : [])
        }
        var output: [JSValue] = []
        var copied = 0, search = 0
        while output.count < limit, let match = try program.first(in: text, from: search, charge: charge) {
            search = nextSearch(after: match.range)
            if match.range.isEmpty && (match.range.lowerBound == copied || match.range.lowerBound == text.count) { continue }
            try checkCollection(output.count + 1)
            output.append(.string(try capture(copied..<match.range.lowerBound, in: text)))
            for group in match.groups where output.count < limit {
                try checkCollection(output.count + 1)
                output.append(try group.map { .string(try capture($0, in: text)) } ?? .undefined)
            }
            copied = match.range.upperBound
        }
        if output.count < limit {
            try checkCollection(output.count + 1)
            output.append(.string(try capture(copied..<text.count, in: text)))
        }
        return try array(output)
    }

    func regexReplace(_ source: String, _ regex: RegexValue, all: Bool, replacement: JSValue) throws -> JSValue {
        let program = regex.program
        if all && !program.global { throw error("replaceAll needs a global regular expression.") }
        if program.global { regex.lastIndex = 0 }
        let text = Array(source.utf16)
        let isCallback = replacement.type == "function"
        let format = try isCallback ? [] : Array(string(replacement).utf16)
        var output: [UInt16] = []
        var copied = 0, search = 0

        func append(_ units: ArraySlice<UInt16>) throws {
            guard units.count <= Self.stringLimit - output.count else { try limit("The expression exceeded its string size limit.") }
            try charge(1 + units.count / 16)
            output.append(contentsOf: units)
        }

        while let match = try program.first(in: text, from: search, charge: charge) {
            try append(text[copied..<match.range.lowerBound])
            if isCallback {
                var arguments: [JSValue] = [.string(try capture(match.range, in: text))]
                for group in match.groups {
                    arguments.append(try group.map { .string(try capture($0, in: text)) } ?? .undefined)
                }
                arguments += [.number(Double(match.range.lowerBound)), .string(source)]
                let value = try string(call(replacement, arguments))
                try append(Array(value.utf16)[...])
            } else {
                var index = 0
                while index < format.count {
                    try charge(1)
                    if format[index] == 36, index + 1 < format.count {
                        switch format[index + 1] {
                        case 36: try append(format[index..<(index + 1)])
                        case 38: try append(text[match.range])
                        case 96: try append(text[..<match.range.lowerBound])
                        case 39: try append(text[match.range.upperBound...])
                        case 48...57:
                            var group = Int(format[index + 1] - 48)
                            if index + 2 < format.count, (48...57).contains(format[index + 2]) {
                                let two = group * 10 + Int(format[index + 2] - 48)
                                if two > 0, two <= match.groups.count { group = two; index += 1 }
                            }
                            if group <= 0 || group > match.groups.count {
                                try append(format[index..<(index + 1)])
                                index += 1
                                continue
                            }
                            if let range = match.groups[group - 1] { try append(text[range]) }
                        default:
                            try append(format[index..<(index + 1)])
                            index += 1
                            continue
                        }
                        index += 2
                    } else {
                        try append(format[index..<(index + 1)])
                        index += 1
                    }
                }
            }
            copied = match.range.upperBound
            if !program.global { break }
            search = nextSearch(after: match.range)
        }
        try append(text[copied...])
        return .string(try boundedString(String(decoding: output, as: UTF16.self)))
    }

    private func captureArray(_ match: RegexProgram.Match, in text: [UInt16]) throws -> JSValue {
        let matched = JSValue.string(try capture(match.range, in: text))
        return try array([matched] + match.groups.map { range in
            try range.map { JSValue.string(try capture($0, in: text)) } ?? .undefined
        })
    }

    private func capture(_ range: Range<Int>, in text: [UInt16]) throws -> String {
        try charge(1 + range.count / 16)
        return String(decoding: text[range], as: UTF16.self)
    }

    private func nextSearch(after range: Range<Int>) -> Int {
        range.upperBound + (range.isEmpty ? 1 : 0)
    }
}
