import CoreGraphics
import Foundation
import PhasmaCore

enum SVGSyntaxError: Error { case invalid, limit }

// SVG numbers consume their complete mantissa/exponent, leaving adjacent signs and decimal
// points to start the next token. Arc flags have their own single-byte grammar.
struct SVGNumbers {
    private let bytes: [UInt8]
    private var index = 0

    init(_ text: some StringProtocol) { bytes = Array(text.utf8) }

    private var next: UInt8? { index < bytes.count ? bytes[index] : nil }

    private static func isDigit(_ byte: UInt8?) -> Bool {
        guard let byte else { return false }
        return (48...57).contains(byte)
    }

    mutating func skipSpace() {
        while next == 32 || next == 9 || next == 10 || next == 13 || next == 12 { index += 1 }
    }

    mutating func separator() {
        skipSpace()
        if next == 44 { index += 1; skipSpace() }
    }

    mutating func atEnd() -> Bool { skipSpace(); return next == nil }

    mutating func letter() -> UInt8? {
        skipSpace()
        guard let byte = next, (65...90).contains(byte) || (97...122).contains(byte) else { return nil }
        index += 1
        return byte
    }

    mutating func take(_ byte: UInt8) -> Bool {
        skipSpace()
        guard next == byte else { return false }
        index += 1
        return true
    }

    mutating func flag() throws -> Bool {
        separator()
        guard let byte = next, byte == 48 || byte == 49 else { throw SVGSyntaxError.invalid }
        index += 1
        return byte == 49
    }

    mutating func number(separated: Bool = true) throws -> Double {
        if separated { separator() } else { skipSpace() }
        let start = index
        if next == 43 || next == 45 { index += 1 }
        let integer = index
        while Self.isDigit(next) { index += 1 }
        let hasInteger = index > integer
        if next == 46 {
            index += 1
            let fractional = index
            while Self.isDigit(next) { index += 1 }
            guard hasInteger || index > fractional else { throw SVGSyntaxError.invalid }
        } else if !hasInteger { throw SVGSyntaxError.invalid }
        // 'em' and 'ex' start units, so an e is only part of a number with a valid exponent.
        if next == 69 || next == 101 {
            let exponentMarker = index
            index += 1
            if next == 43 || next == 45 { index += 1 }
            let exponent = index
            while Self.isDigit(next) { index += 1 }
            if index == exponent { index = exponentMarker }
        }
        guard index - start <= 80, let value = Double(String(decoding: bytes[start..<index], as: UTF8.self)),
              value.isFinite else { throw SVGSyntaxError.invalid }
        return value
    }

    var remainder: String { String(decoding: bytes[index...], as: UTF8.self) }

    mutating func list(limit: Int) throws -> [Double] {
        var result: [Double] = []
        while !atEnd() {
            guard result.count < limit else { throw SVGSyntaxError.limit }
            result.append(try number(separated: !result.isEmpty))
        }
        return result
    }
}

func svgLength(_ text: String, relativeTo basis: Double) throws -> Double {
    var scanner = SVGNumbers(text.svgTrimmed)
    let value = try scanner.number(separated: false)
    let factor: Double
    switch scanner.remainder.lowercased() {
    case "", "px": factor = 1
    case "pt": factor = 96.0 / 72
    case "pc": factor = 16
    case "mm": factor = 96.0 / 25.4
    case "cm": factor = 96.0 / 2.54
    case "in": factor = 96
    case "q": factor = 96.0 / 101.6
    case "%": factor = basis / 100
    default: throw SVGSyntaxError.invalid
    }
    let result = value * factor
    guard result.isFinite else { throw SVGSyntaxError.invalid }
    return result
}

func svgUnit(_ text: String) -> Double? {
    var scanner = SVGNumbers(text.svgTrimmed)
    guard let value = try? scanner.number(separated: false) else { return nil }
    switch scanner.remainder {
    case "": return min(max(value, 0), 1)
    case "%": return min(max(value / 100, 0), 1)
    default: return nil
    }
}

extension Vec2 {
    init(_ point: CGPoint) { self.init(point.x, point.y) }
    var svgPoint: CGPoint { CGPoint(x: x, y: y) }
}

extension CGAffineTransform {
    // self ∘ inner, i.e. the inner transform acts on the point first.
    func composed(with inner: Self) -> Self { inner.concatenating(self) }

    var svgFinite: Bool { [a, b, c, d, tx, ty].allSatisfy { $0.isFinite && abs($0) <= 1e12 } }
    var svgDeterminant: Double { a * d - b * c }
    var svgScaleBound: Double { hypot(hypot(a, b), hypot(c, d)) }

    func svgPoint(_ p: Vec2) -> Vec2 { Vec2(p.svgPoint.applying(self)) }
    func svgVector(_ v: Vec2) -> Vec2 { Vec2(a * v.x + c * v.y, b * v.x + d * v.y) }

    // QR decomposition M = T R Hx S, matching the shape group's transform order.
    // The model limits its skew slider to 85 degrees. Larger shears take the baked path.
    var svgGroupProperties: [String: AnimatedProperty]? {
        if isIdentity { return [:] }
        let sx = hypot(a, b)
        guard sx > 0, svgFinite else { return nil }
        let cosine = a / sx, sine = b / sx
        let sy = cosine * d - sine * c
        guard sy != 0 else { return nil }
        let skew = -atan((cosine * c + sine * d) / sy) * 180 / .pi
        let scale = Vec2(sx * 100, sy * 100)
        guard abs(skew) <= 85, scale.x.isFinite, scale.y.isFinite else { return nil }
        return ["position": .vec2(tx, ty, spatial: true), "scale": AnimatedProperty(.vec2(scale)),
                "rotation": .number(atan2(sine, cosine) * 180 / .pi), "skew": .number(skew)]
    }

    // SVG 2 coordinate systems and the SVG transform-list grammar.
    // https://www.w3.org/TR/SVG2/coords.html#TransformProperty
    static func svgTransform(_ text: String?) throws -> Self {
        guard let text, text.svgTrimmed != "none" else { return .identity }
        var scanner = SVGNumbers(text)
        var result = Self.identity
        while !scanner.atEnd() {
            var name: [UInt8] = []
            while let letter = scanner.letter() { name.append(letter) }
            guard scanner.take(40) else { throw SVGSyntaxError.invalid }
            var n: [Double] = []
            while !scanner.take(41) {
                guard n.count < 6 else { throw SVGSyntaxError.invalid }
                n.append(try scanner.number(separated: !n.isEmpty))
            }
            let part: Self
            switch (String(decoding: name, as: UTF8.self), n.count) {
            case ("matrix", 6): part = Self(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5])
            case ("translate", 1), ("translate", 2):
                part = Self(translationX: n[0], y: n.count == 2 ? n[1] : 0)
            case ("scale", 1), ("scale", 2): part = Self(scaleX: n[0], y: n.last ?? n[0])
            case ("rotate", 1), ("rotate", 3):
                let rotation = Self(rotationAngle: n[0].truncatingRemainder(dividingBy: 360) * .pi / 180)
                if n.count == 3 {
                    part = Self(translationX: n[1], y: n[2]).composed(with: rotation)
                        .composed(with: Self(translationX: -n[1], y: -n[2]))
                } else { part = rotation }
            case ("skewX", 1): part = Self(a: 1, b: 0, c: tan(n[0] * .pi / 180), d: 1, tx: 0, ty: 0)
            case ("skewY", 1): part = Self(a: 1, b: tan(n[0] * .pi / 180), c: 0, d: 1, tx: 0, ty: 0)
            default: throw SVGSyntaxError.invalid
            }
            result = result.composed(with: part)
            guard result.svgFinite else { throw SVGSyntaxError.invalid }
            _ = scanner.take(44)
        }
        return result
    }
}

struct SVGViewport {
    var width: Double
    var height: Double
    var diagonal: Double { hypot(width, height) / sqrt(2) }

    static func viewBox(_ value: String?) throws -> CGRect? {
        guard let value else { return nil }
        var reader = SVGNumbers(value)
        let n = try reader.list(limit: 4)
        guard n.count == 4, n[2] > 0, n[3] > 0 else { throw SVGSyntaxError.invalid }
        return CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
    }

    // https://www.w3.org/TR/SVG2/coords.html#ComputingAViewportsTransform
    func mapping(from box: CGRect?, aspectRatio: String?) throws -> CGAffineTransform {
        guard let box else { return .identity }
        var words = (aspectRatio ?? "xMidYMid meet").split(whereSeparator: \.isWhitespace)
        if words.first == "defer" { words.removeFirst() }
        guard let align = words.first, words.count <= 2,
              words.count == 1 || words[1] == "slice" || words[1] == "meet" else { throw SVGSyntaxError.invalid }
        var sx = width / box.width, sy = height / box.height
        var dx = 0.0, dy = 0.0
        if align != "none" {
            let positions = ["Min": 0.0, "Mid": 0.5, "Max": 1.0]
            let chars = Array(align)
            guard chars.count == 8, chars[0] == "x", chars[4] == "Y",
                  let x = positions[String(chars[1..<4])], let y = positions[String(chars[5..<8])] else {
                throw SVGSyntaxError.invalid
            }
            sx = words.last == "slice" ? max(sx, sy) : min(sx, sy)
            sy = sx
            dx = (width - box.width * sx) * x
            dy = (height - box.height * sy) * y
        }
        let result = CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: dx - box.minX * sx, ty: dy - box.minY * sy)
        guard result.svgFinite else { throw SVGSyntaxError.invalid }
        return result
    }
}
