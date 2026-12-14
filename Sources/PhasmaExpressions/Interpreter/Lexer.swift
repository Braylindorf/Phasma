import Foundation

struct Site: Sendable {
    var line = 1
    var column = 1

    func error(_ message: String) -> ExpressionError {
        ExpressionError(message, line: line, column: column)
    }
}

struct Token: Sendable {
    enum Kind: Sendable, Equatable {
        case word(String), punctuation(String), number(Double), string(String)
        case regex(String, String)
        case templateStart, templatePart(String), templateExpression, templateEnd, end
    }

    let kind: Kind
    let site: Site
}

struct Lexer {
    private let bytes: [UInt8]
    private var cursor = 0
    private var site = Site()
    private var tokens: [Token] = []
    private var templateDepth = 0

    init(_ source: String) throws {
        guard source.utf8.count <= 65_536 else {
            throw Site().error("The expression exceeds the source size limit.")
        }
        bytes = Array(source.utf8)
    }

    mutating func scan() throws -> [Token] {
        try code(inTemplate: false)
        emit(.end, at: site)
        return tokens
    }

    private var next: UInt8? { peek(0) }

    private func peek(_ offset: Int) -> UInt8? {
        let index = cursor + offset
        return index < bytes.count ? bytes[index] : nil
    }

    @discardableResult
    private mutating func take() -> UInt8 {
        let byte = bytes[cursor]
        cursor += 1
        if byte == 13 || (byte == 10 && (cursor < 2 || bytes[cursor - 2] != 13)) {
            site.line += 1
            site.column = 1
        } else if byte != 10 && byte & 0xc0 != 0x80 {
            site.column += 1
        }
        return byte
    }

    private mutating func emit(_ kind: Token.Kind, at location: Site) {
        tokens.append(Token(kind: kind, site: location))
    }

    private mutating func code(inTemplate: Bool) throws {
        var braces = 0
        while let byte = next {
            let location = site
            switch byte {
            case 9...13, 32:
                take()
            case 47 where peek(1) == 47:
                while let c = next, c != 10 && c != 13 { take() }
            case 47 where peek(1) == 42:
                take()
                take()
                while let c = next, c != 42 || peek(1) != 47 { take() }
                guard next != nil else { throw location.error("The block comment is never closed.") }
                take()
                take()
            case 47 where acceptsRegex:
                try regex(at: location)
            case 39, 34:
                take()
                emit(.string(try quoted(byte, at: location)), at: location)
            case 96:
                take()
                try template(at: location)
            case 48...57:
                emit(.number(try number(at: location)), at: location)
            case 46 where Self.digit(peek(1)):
                emit(.number(try number(at: location)), at: location)
            case 65...90, 97...122, 95, 36, 128...255:
                let start = cursor
                take()
                while let c = next, Self.identifier(c) || Self.digit(c) { take() }
                emit(.word(String(decoding: bytes[start..<cursor], as: UTF8.self)), at: location)
            case 125 where inTemplate && braces == 0:
                take()
                emit(.punctuation("}"), at: location)
                return
            default:
                if byte == 123 { braces += 1 }
                if byte == 125 { braces -= 1 }
                try punctuation(at: location)
            }
        }
        if inTemplate { throw site.error("The template substitution is never closed.") }
    }

    private var acceptsRegex: Bool {
        guard let previous = tokens.last?.kind else { return true }
        switch previous {
        case .word(let word): return ["return", "throw", "case", "typeof", "void", "delete", "in", "of", "instanceof"].contains(word)
        case .punctuation(let symbol): return ![")", "]", "}", "++", "--", "."].contains(symbol)
        case .templateExpression: return true
        default: return false
        }
    }

    private mutating func regex(at location: Site) throws {
        take()
        let start = cursor
        var inClass = false
        while let byte = next, byte != 10 && byte != 13 {
            if byte == 47, !inClass {
                let source = String(decoding: bytes[start..<cursor], as: UTF8.self)
                take()
                let flagsStart = cursor
                while let byte = next, Self.identifier(byte) || Self.digit(byte) { take() }
                let flags = String(decoding: bytes[flagsStart..<cursor], as: UTF8.self)
                emit(.regex(source, flags), at: location)
                return
            }
            if byte == 91 { inClass = true }
            if byte == 93 { inClass = false }
            take()
            if byte == 92, let escaped = next, escaped != 10 && escaped != 13 { take() }
        }
        throw location.error("The regular expression is never closed.")
    }

    private static func digit(_ byte: UInt8?) -> Bool {
        guard let byte else { return false }
        return (48...57).contains(byte)
    }

    private static func identifier(_ byte: UInt8) -> Bool {
        switch byte {
        case 65...90, 97...122, 95, 36, 128...255: true
        default: false
        }
    }

    private mutating func number(at location: Site) throws -> Double {
        let start = cursor
        if next == 48, let prefix = peek(1),
           let radix = [UInt8(120): 16, 88: 16, 98: 2, 66: 2, 111: 8, 79: 8][prefix] {
            take()
            take()
            var result = 0.0
            let digits = cursor
            while let c = next, let digit = Self.hexDigit(c), digit < radix {
                take()
                result = result * Double(radix) + Double(digit)
            }
            guard cursor != digits, !(next.map(Self.identifier) ?? false), !Self.digit(next) else {
                throw location.error("The number has invalid digits.")
            }
            return result
        }
        while Self.digit(next) { take() }
        if next == 46 {
            take()
            while Self.digit(next) { take() }
        }
        if next == 101 || next == 69 {
            take()
            if next == 43 || next == 45 { take() }
            while Self.digit(next) { take() }
        }
        let literal = String(decoding: bytes[start..<cursor], as: UTF8.self)
        guard let result = Double(literal), !(next.map(Self.identifier) ?? false) else {
            throw location.error("“\(literal)” is not a valid number.")
        }
        return result
    }

    private static func hexDigit(_ byte: UInt8) -> Int? {
        switch byte {
        case 48...57: Int(byte - 48)
        case 65...70: Int(byte - 55)
        case 97...102: Int(byte - 87)
        default: nil
        }
    }

    private mutating func escaped(into result: inout [UInt8], at location: Site) throws {
        guard next != nil else { throw location.error("The escape sequence is incomplete.") }
        let byte = take()
        switch byte {
        case 10: break
        case 13:
            if next == 10 { take() }
        case 110: result.append(10)
        case 114: result.append(13)
        case 116: result.append(9)
        case 98: result.append(8)
        case 102: result.append(12)
        case 118: result.append(11)
        case 48: result.append(0)
        case 120, 117:
            var code = try escapeDigits(byte == 120 ? 2 : 4, at: location)
            if (0xd800...0xdbff).contains(code), next == 92, peek(1) == 117 {
                take()
                take()
                let low = try escapeDigits(4, at: location)
                guard (0xdc00...0xdfff).contains(low) else { throw location.error("The Unicode escape is invalid.") }
                code = 0x10000 + ((code - 0xd800) << 10) + low - 0xdc00
            }
            guard let scalar = Unicode.Scalar(code) else { throw location.error("The Unicode escape is invalid.") }
            result.append(contentsOf: String(scalar).utf8)
        default: result.append(byte)
        }
    }

    private mutating func escapeDigits(_ count: Int, at location: Site) throws -> UInt32 {
        var code: UInt32 = 0
        for _ in 0..<count {
            guard let c = next, let digit = Self.hexDigit(c) else {
                throw location.error("The hexadecimal escape is invalid.")
            }
            take()
            code = code * 16 + UInt32(digit)
        }
        return code
    }

    private mutating func quoted(_ quote: UInt8, at location: Site) throws -> String {
        var result: [UInt8] = []
        while let c = next, c != 10 && c != 13 {
            take()
            if c == quote { return String(decoding: result, as: UTF8.self) }
            if c == 92 { try escaped(into: &result, at: location) }
            else { result.append(c) }
        }
        throw location.error("The string is never closed.")
    }

    private mutating func template(at location: Site) throws {
        guard templateDepth < 32 else { throw location.error("The template nesting limit was exceeded.") }
        templateDepth += 1
        defer { templateDepth -= 1 }
        emit(.templateStart, at: location)
        var result: [UInt8] = []
        while let c = next {
            let at = site
            take()
            if c == 96 {
                emit(.templatePart(String(decoding: result, as: UTF8.self)), at: at)
                emit(.templateEnd, at: at)
                return
            }
            if c == 36, next == 123 {
                take()
                emit(.templatePart(String(decoding: result, as: UTF8.self)), at: at)
                emit(.templateExpression, at: at)
                result.removeAll(keepingCapacity: true)
                try code(inTemplate: true)
            } else if c == 92 {
                try escaped(into: &result, at: location)
            } else {
                result.append(c)
            }
        }
        throw location.error("The template string is never closed.")
    }

    private static let operators = [
        ">>>=", "===", "!==", ">>>", "<<=", ">>=", "**=", "&&=", "||=", "??=",
        "=>", "==", "!=", "<=", ">=", "++", "--", "+=", "-=", "*=", "/=", "%=",
        "<<", ">>", "&=", "|=", "^=", "&&", "||", "??", "**"
    ].map { ($0, Array($0.utf8)) }

    private mutating func punctuation(at location: Site) throws {
        for (op, pattern) in Self.operators where bytes[cursor...].starts(with: pattern) {
            for _ in pattern { take() }
            emit(.punctuation(op), at: location)
            return
        }
        let c = Unicode.Scalar(take())
        guard "{}[]().,;:?+-*/%<>=!~&|^".unicodeScalars.contains(c) else {
            throw location.error("The symbol “\(c)” is unsupported.")
        }
        emit(.punctuation(String(c)), at: location)
    }
}
