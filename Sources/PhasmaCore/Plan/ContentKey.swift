// OWNER: lead (contract)
import Foundation

/// A 128-bit fingerprint of everything that determines some pixels.
///
/// Content keys are the **only** authority for a cache hit, anywhere in Phasma: two things with the
/// same key are the same picture, whatever layer, time or project revision they came from. A key is
/// computed from sampled values (never from ids, revisions or timestamps that don't change the
/// picture), is the same in every process and every run, and never includes a closure or a pointer.
public struct ContentKey: Hashable, Sendable, CustomStringConvertible {
    public var high: UInt64
    public var low: UInt64

    public init(high: UInt64, low: UInt64) {
        self.high = high
        self.low = low
    }

    public static let empty = ContentKey(high: 0, low: 0)

    public var description: String { String(format: "%016llx%016llx", high, low) }
}

/// Builds a `ContentKey`. Deterministic across processes (unlike `Hasher`, which is seeded per run),
/// so keys can name files in a disk cache.
///
/// Two independent 64-bit streams (the multiply–xorshift mixer from Vigna's SplitMix64, with different
/// seeds and increments), so a collision needs both to collide.
public struct ContentHasher: Sendable {
    private var a: UInt64 = 0x9E37_79B9_7F4A_7C15
    private var b: UInt64 = 0xC2B2_AE3D_27D4_EB4F

    public init() {}

    @inline(__always)
    private static func mix(_ x: UInt64) -> UInt64 {
        var z = x
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    public mutating func combine(_ value: UInt64) {
        a = Self.mix(a ^ value &+ 0x9E37_79B9_7F4A_7C15)
        b = Self.mix(b &+ value &* 0xD6E8_FEB8_6659_FD93 ^ (b >> 29))
    }

    public mutating func combine(_ value: Int) { combine(UInt64(bitPattern: Int64(value))) }
    public mutating func combine(_ value: Int64) { combine(UInt64(bitPattern: value)) }
    public mutating func combine(_ value: Bool) { combine(value ? 1 as UInt64 : 0) }

    /// Numbers that compare equal hash equal: −0 is hashed as 0, and every NaN as one value.
    public mutating func combine(_ value: Double) {
        if value == 0 { combine(0 as UInt64) }
        else if value.isNaN { combine(0x7FF8_0000_0000_0000 as UInt64) }
        else { combine(value.bitPattern) }
    }

    public mutating func combine(_ value: String) {
        var utf8 = value.utf8.makeIterator()
        var count: UInt64 = 0
        var word: UInt64 = 0
        var filled = 0
        while let byte = utf8.next() {
            word |= UInt64(byte) << UInt64(filled * 8)
            filled += 1
            count += 1
            if filled == 8 {
                combine(word)
                word = 0
                filled = 0
            }
        }
        if filled > 0 { combine(word) }
        combine(count)
    }

    public mutating func combine(_ value: UUID) {
        // Pack four bytes at a time to keep overload resolution small on Swift 6.3.
        // The two little-endian words and their order are part of the disk cache format.
        func pack(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> UInt64 {
            let low = UInt64(a) | (UInt64(b) << 8)
            let high = UInt64(c) | (UInt64(d) << 8)
            return low | (high << 16)
        }
        let u = value.uuid
        let first = pack(u.0, u.1, u.2, u.3) | (pack(u.4, u.5, u.6, u.7) << 32)
        let second = pack(u.8, u.9, u.10, u.11) | (pack(u.12, u.13, u.14, u.15) << 32)
        combine(first)
        combine(second)
    }

    public mutating func combine(_ key: ContentKey) {
        combine(key.high)
        combine(key.low)
    }

    public mutating func combine<T: ContentHashable>(_ value: T) { value.hash(into: &self) }

    public mutating func combine<T: ContentHashable>(_ values: [T]) {
        combine(values.count)
        for value in values { value.hash(into: &self) }
    }

    public func finalize() -> ContentKey {
        ContentKey(high: Self.mix(a ^ (b >> 32)), low: Self.mix(b ^ (a << 32)))
    }
}

/// A value that can contribute to a content key. Hash every field that changes pixels, in a fixed
/// order, with a tag before each case of an enum.
public protocol ContentHashable {
    func hash(into hasher: inout ContentHasher)
}

extension ContentKey {
    /// The key of one value.
    public init<T: ContentHashable>(of value: T) {
        var hasher = ContentHasher()
        value.hash(into: &hasher)
        self = hasher.finalize()
    }
}

extension MediaTime: ContentHashable {
    public func hash(into hasher: inout ContentHasher) { hasher.combine(ticks) }
}

extension PixelSize: ContentHashable {
    public func hash(into hasher: inout ContentHasher) {
        hasher.combine(width)
        hasher.combine(height)
    }
}

extension RGBAColor: ContentHashable {
    public func hash(into hasher: inout ContentHasher) {
        hasher.combine(red)
        hasher.combine(green)
        hasher.combine(blue)
        hasher.combine(alpha)
    }
}

extension Rect: ContentHashable {
    public func hash(into hasher: inout ContentHasher) {
        hasher.combine(x)
        hasher.combine(y)
        hasher.combine(width)
        hasher.combine(height)
    }
}

extension Matrix4: ContentHashable {
    public func hash(into hasher: inout ContentHasher) {
        for column in [columns.0, columns.1, columns.2, columns.3] {
            hasher.combine(column.x)
            hasher.combine(column.y)
            hasher.combine(column.z)
            hasher.combine(column.w)
        }
    }
}

extension BezierPath: ContentHashable {
    public func hash(into hasher: inout ContentHasher) {
        hasher.combine(contours.count)
        for contour in contours {
            hasher.combine(contour.isClosed)
            hasher.combine(contour.vertices.count)
            for v in contour.vertices {
                hasher.combine(v.point.x); hasher.combine(v.point.y)
                hasher.combine(v.inTangent.x); hasher.combine(v.inTangent.y)
                hasher.combine(v.outTangent.x); hasher.combine(v.outTangent.y)
            }
        }
    }
}

extension Gradient: ContentHashable {
    public func hash(into hasher: inout ContentHasher) {
        hasher.combine(stops.count)
        for stop in stops {
            hasher.combine(stop.offset)
            hasher.combine(stop.midpoint)
            hasher.combine(stop.color)
        }
    }
}

extension TextStyle: ContentHashable {
    public func hash(into hasher: inout ContentHasher) {
        hasher.combine(fontName)
        hasher.combine(fontSize)
        hasher.combine(fillColor != nil)
        if let fillColor { hasher.combine(fillColor) }
        hasher.combine(strokeColor != nil)
        if let strokeColor { hasher.combine(strokeColor) }
        hasher.combine(strokeWidth)
        hasher.combine(strokeOverFill)
        hasher.combine(tracking)
        hasher.combine(leading ?? -1)
        hasher.combine(baselineShift)
        hasher.combine(horizontalScale)
        hasher.combine(verticalScale)
        hasher.combine(allCaps)
        hasher.combine(fauxBold)
        hasher.combine(fauxItalic)
    }
}

extension TextDocument: ContentHashable {
    public func hash(into hasher: inout ContentHasher) {
        hasher.combine(text)
        hasher.combine(style)
        hasher.combine(runs.count)
        for run in runs {
            hasher.combine(run.location)
            hasher.combine(run.length)
            hasher.combine(run.style)
        }
        hasher.combine(justification.rawValue)
        hasher.combine(boxSize != nil)
        if let boxSize {
            hasher.combine(boxSize.x)
            hasher.combine(boxSize.y)
        }
    }
}

extension PropertyValue: ContentHashable {
    public func hash(into hasher: inout ContentHasher) {
        switch self {
        case .number(let v): hasher.combine(1); hasher.combine(v)
        case .vec2(let v): hasher.combine(2); hasher.combine(v.x); hasher.combine(v.y)
        case .vec3(let v): hasher.combine(3); hasher.combine(v.x); hasher.combine(v.y); hasher.combine(v.z)
        case .color(let v): hasher.combine(4); hasher.combine(v)
        case .bool(let v): hasher.combine(5); hasher.combine(v)
        case .choice(let v): hasher.combine(6); hasher.combine(v)
        case .string(let v): hasher.combine(7); hasher.combine(v)
        case .path(let v): hasher.combine(8); hasher.combine(v)
        case .text(let v): hasher.combine(9); hasher.combine(v)
        case .gradient(let v): hasher.combine(10); hasher.combine(v)
        case .curve(let v):
            hasher.combine(11)
            hasher.combine(v.count)
            for p in v { hasher.combine(p.x); hasher.combine(p.y) }
        case .layer(let v):
            hasher.combine(12)
            hasher.combine(v != nil)
            if let v { hasher.combine(v) }
        }
    }
}
