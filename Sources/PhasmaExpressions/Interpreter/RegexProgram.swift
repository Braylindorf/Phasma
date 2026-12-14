import Foundation

/// A small ECMA-262 regular expression subset. A prioritized Thompson program keeps an
/// explicit stack and charges the enclosing expression budget for every visited state.
struct RegexProgram: Sendable {
    enum ClassTerm: Sendable {
        case range(ClosedRange<UInt16>), digit(Bool), word(Bool), space(Bool)

        func contains(_ value: UInt16, ignoreCase: Bool) -> Bool {
            switch self {
            case .range(let range):
                if range.contains(value) { return true }
                guard ignoreCase else { return false }
                if (65...90).contains(value) { return range.contains(value + 32) }
                if (97...122).contains(value) { return range.contains(value - 32) }
                guard let scalar = Unicode.Scalar(value), value >= 128 else { return false }
                let string = String(scalar)
                return [string.uppercased(), string.lowercased()].contains {
                    $0.utf16.count == 1 && $0.utf16.first.map(range.contains) == true
                }
            case .digit(let invert): return (48...57).contains(value) != invert
            case .word(let invert):
                return ((48...57).contains(value) || (65...90).contains(value) || (97...122).contains(value) || value == 95) != invert
            case .space(let invert):
                let space = value == 0xFEFF || Unicode.Scalar(value).map { CharacterSet.whitespacesAndNewlines.contains($0) } == true
                return space != invert
            }
        }
    }

    enum Atom: Sendable {
        case characterClass([ClassTerm], inverted: Bool), any, start, end
    }

    private enum Instruction: Sendable {
        case match, atom(Atom, Int), split(Int, Int), save(Int, Int)
    }

    let global: Bool
    let ignoreCase: Bool
    let multiline: Bool
    let dotAll: Bool
    let captureCount: Int
    let compilationSteps: Int
    let source: String
    let flags: String
    private let code: [Instruction]
    private let entry: Int

    init(_ source: String, flags: String, site: Site) throws {
        guard source.utf16.count <= 512 else { throw site.error("The regular expression is too long.") }
        guard flags.allSatisfy({ "gims".contains($0) }), Set(flags).count == flags.count else {
            throw site.error("The regular expression flags must be unique and chosen from g, i, m and s.")
        }
        var parser = RegexParser(source, site: site)
        let pattern = try parser.parse()
        var compiler = Compiler(site: site)
        entry = try compiler.emit(pattern, then: 0)
        code = compiler.code
        compilationSteps = compiler.steps
        captureCount = parser.captureCount
        self.source = source
        self.flags = flags
        global = flags.contains("g")
        ignoreCase = flags.contains("i")
        multiline = flags.contains("m")
        dotAll = flags.contains("s")
    }

    struct Match {
        let range: Range<Int>
        let groups: [Range<Int>?]
    }

    private struct State: Hashable {
        let pc: Int
        let offset: Int
    }

    private struct Thread {
        var state: State
        var captures: [Int]
    }

    func first(in text: [UInt16], from start: Int, charge: (Int) throws -> Void) throws -> Match? {
        guard start <= text.count else { return nil }
        // With no backreferences, failed states stay failed even when reached at a
        // different starting position or with different saved captures.
        var visited = Set<State>()
        for offset in start...text.count {
            try charge(1)
            var pending = [Thread(state: State(pc: entry, offset: offset), captures: Array(repeating: -1, count: 2 * captureCount))]
            while let thread = pending.popLast() {
                try charge(1)
                let state = thread.state
                guard visited.insert(state).inserted else { continue }
                func next(_ pc: Int, _ offset: Int = state.offset, _ captures: [Int] = thread.captures) {
                    pending.append(Thread(state: State(pc: pc, offset: offset), captures: captures))
                }
                switch code[state.pc] {
                case .match:
                    let groups = (0..<captureCount).map { group -> Range<Int>? in
                        let lower = thread.captures[2 * group], upper = thread.captures[2 * group + 1]
                        return lower >= 0 && upper >= lower ? lower..<upper : nil
                    }
                    return Match(range: offset..<state.offset, groups: groups)
                case .split(let first, let second):
                    next(second)
                    next(first)
                case .save(let slot, let pc):
                    var updated = thread.captures
                    updated[slot] = state.offset
                    next(pc, state.offset, updated)
                case .atom(let atom, let pc):
                    let i = state.offset
                    switch atom {
                    case .start:
                        if i == 0 || (multiline && Self.isBreak(text[i - 1])) { next(pc) }
                    case .end:
                        if i == text.count || (multiline && Self.isBreak(text[i])) { next(pc) }
                    case .any:
                        if i < text.count, dotAll || !Self.isBreak(text[i]) { next(pc, i + 1) }
                    case .characterClass(let terms, let inverted):
                        guard i < text.count else { continue }
                        try charge(terms.count)
                        if terms.contains(where: { $0.contains(text[i], ignoreCase: ignoreCase) }) != inverted {
                            next(pc, i + 1)
                        }
                    }
                }
            }
        }
        return nil
    }

    private static func isBreak(_ unit: UInt16) -> Bool {
        unit == 10 || unit == 13 || unit == 0x2028 || unit == 0x2029
    }

    private struct Compiler {
        let site: Site
        var code: [Instruction] = [.match]
        var steps = 0

        mutating func add(_ instruction: Instruction) throws -> Int {
            guard code.count < 2048 else { throw site.error("The regular expression has too many instructions.") }
            code.append(instruction)
            return code.count - 1
        }

        mutating func emit(_ node: RegexPattern, then next: Int) throws -> Int {
            // Nested repeats of empty groups still cost work even when they emit no bytecode.
            steps += 1
            guard steps <= 4096 else { throw site.error("The regular expression is too complex.") }
            switch node {
            case .atom(let atom): return try add(.atom(atom, next))
            case .sequence(let items):
                var pc = next
                for item in items.reversed() { pc = try emit(item, then: pc) }
                return pc
            case .alternatives(let choices):
                guard let last = choices.last else { return next }
                var pc = try emit(last, then: next)
                for choice in choices.dropLast().reversed() {
                    let priority = try emit(choice, then: next)
                    pc = try add(.split(priority, pc))
                }
                return pc
            case .capture(let group, let inner):
                let end = try add(.save(2 * group + 1, next))
                let body = try emit(inner, then: end)
                return try add(.save(2 * group, body))
            case .repeated(let inner, let min, let max, let lazy):
                var pc = next
                if let max {
                    for _ in min..<max {
                        let body = try emit(inner, then: pc)
                        pc = try add(lazy ? .split(next, body) : .split(body, next))
                    }
                } else {
                    pc = try add(.match) // A placeholder for the loop's branching instruction.
                    let body = try emit(inner, then: pc)
                    code[pc] = lazy ? .split(next, body) : .split(body, next)
                }
                for _ in 0..<min { pc = try emit(inner, then: pc) }
                return pc
            }
        }
    }
}

private indirect enum RegexPattern {
    case atom(RegexProgram.Atom), sequence([Self]), alternatives([Self]), capture(Int, Self)
    case repeated(Self, min: Int, max: Int?, lazy: Bool)
}

private struct RegexParser {
    private let units: [UInt16]
    private let site: Site
    private var cursor = 0
    private(set) var captureCount = 0

    init(_ source: String, site: Site) {
        units = Array(source.utf16)
        self.site = site
    }

    private var peek: UInt16? { units.indices.contains(cursor) ? units[cursor] : nil }

    private mutating func consume(_ unit: UInt16) -> Bool {
        guard peek == unit else { return false }
        cursor += 1
        return true
    }

    mutating func parse() throws -> RegexPattern {
        let pattern = try alternatives(depth: 0)
        guard peek == nil else { throw site.error("The regular expression has an unmatched closing parenthesis.") }
        return pattern
    }

    private mutating func alternatives(depth: Int) throws -> RegexPattern {
        guard depth <= 24 else { throw site.error("The regular expression has too many nested groups.") }
        var choices: [RegexPattern] = []
        repeat {
            var sequence: [RegexPattern] = []
            while let unit = peek, unit != 41, unit != 124 {
                let node = try atom(depth: depth)
                sequence.append(try quantifier(node))
            }
            choices.append(.sequence(sequence))
        } while consume(124)
        return choices.count == 1 ? choices[0] : .alternatives(choices)
    }

    private mutating func atom(depth: Int) throws -> RegexPattern {
        guard let first = peek else { throw site.error("The regular expression is incomplete.") }
        cursor += 1
        switch first {
        case 40: // (
            let nonCapturing = consume(63)
            if nonCapturing, !consume(58) { throw site.error("Only capturing and noncapturing groups are supported.") }
            let group = captureCount
            if !nonCapturing {
                guard captureCount < 32 else { throw site.error("The regular expression has too many capturing groups.") }
                captureCount += 1
            }
            let body = try alternatives(depth: depth + 1)
            guard consume(41) else { throw site.error("The regular expression group is never closed.") }
            return nonCapturing ? body : .capture(group, body)
        case 91: return .atom(try characterClass())
        case 46: return .atom(.any)
        case 94: return .atom(.start)
        case 36: return .atom(.end)
        case 42, 43, 63: throw site.error("The regular expression quantifier has no preceding atom.")
        case 92: return .atom(.characterClass([try escape()], inverted: false))
        default: return .atom(.characterClass([.range(first...first)], inverted: false))
        }
    }

    private mutating func characterClass() throws -> RegexProgram.Atom {
        let inverted = consume(94)
        var terms: [RegexProgram.ClassTerm] = []
        while let next = peek, next != 93 {
            let first = try classTerm()
            if peek == 45, cursor + 1 < units.count, units[cursor + 1] != 93 {
                cursor += 1
                let second = try classTerm()
                guard case .range(let low) = first, case .range(let high) = second,
                      low.lowerBound <= high.upperBound else { throw site.error("The character class range is invalid.") }
                terms.append(.range(low.lowerBound...high.upperBound))
            } else {
                terms.append(first)
            }
        }
        guard consume(93) else { throw site.error("The regular expression character class is never closed.") }
        return .characterClass(terms, inverted: inverted)
    }

    private mutating func classTerm() throws -> RegexProgram.ClassTerm {
        guard let unit = peek else { throw site.error("The regular expression character class is incomplete.") }
        cursor += 1
        return unit == 92 ? try escape() : .range(unit...unit)
    }

    private mutating func escape() throws -> RegexProgram.ClassTerm {
        guard let unit = peek else { throw site.error("The regular expression escape is incomplete.") }
        cursor += 1
        switch unit {
        case 100, 68: return .digit(unit == 68)
        case 119, 87: return .word(unit == 87)
        case 115, 83: return .space(unit == 83)
        case 110: return .range(10...10)
        case 114: return .range(13...13)
        case 116: return .range(9...9)
        case 49...57, 98, 66, 112, 80: throw site.error("This regular expression escape is unsupported.")
        default: return .range(unit...unit)
        }
    }

    private mutating func quantifier(_ atom: RegexPattern) throws -> RegexPattern {
        let min: Int, max: Int?
        if consume(42) { min = 0; max = nil }
        else if consume(43) { min = 1; max = nil }
        else if consume(63) { min = 0; max = 1 }
        else if peek == 123, cursor + 1 < units.count, (48...57).contains(units[cursor + 1]) {
            cursor += 1
            guard let first = repeatCount() else { throw site.error("The regular expression repeat limit is too large.") }
            min = first
            if consume(44) {
                let start = cursor
                max = repeatCount()
                if max == nil && cursor != start { throw site.error("The regular expression repeat limit is too large.") }
            } else { max = min }
            guard (max ?? min) >= min, consume(125) else { throw site.error("The regular expression repeat range is invalid.") }
        } else { return atom }
        if case .atom(.start) = atom { throw site.error("A regular expression anchor cannot be repeated.") }
        if case .atom(.end) = atom { throw site.error("A regular expression anchor cannot be repeated.") }
        return .repeated(atom, min: min, max: max, lazy: consume(63))
    }

    private mutating func repeatCount() -> Int? {
        let start = cursor
        var count = 0
        while let unit = peek, (48...57).contains(unit) {
            cursor += 1
            count = min(257, count * 10 + Int(unit - 48))
        }
        return start < cursor && count <= 256 ? count : nil
    }
}
