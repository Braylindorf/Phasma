// OWNER: Timeline workstream. How a property's value shows in its row: the text of each field in the
// property's units (After Effects' forms: "960.0, 540.0", "100.0%", "1x+30.0°"), what typing into a
// field means, and where each field sits. The outline draws these rects and hit-tests the same ones.
import CoreGraphics
import Foundation
import PhasmaCore

enum ValueFormat {
    /// True for properties shown in revolutions and degrees (rotation-like numbers).
    static func isRotation(_ spec: PropertySpec) -> Bool { spec.kind == .number && spec.unit == .degrees }

    /// The text of one number.
    static func format(_ number: Double, spec: PropertySpec, rate: FrameRate) -> String {
        guard number.isFinite else { return "—" }
        switch spec.unit {
        case .degrees where isRotation(spec):
            let turns = (number / 360).rounded(.towardZero)
            let rest = number - turns * 360
            return "\(Int(turns))x\(rest < 0 || (rest == 0 && number < 0) ? "" : "+")\(fixed(rest, 1))°"
        case .degrees: return "\(fixed(number, 1))°"
        case .percent: return "\(fixed(number, 1))%"
        case .pixels: return fixed(number, 1)
        case .decibels: return "\(fixed(number, 2)) dB"
        case .seconds: return Timecode.string(for: MediaTime(seconds: max(number, 0)), rate: rate)
        // A time held in frames (a sequence's Duration and Offset): signed timecode, edited as frames.
        case .frames:
            let frames = Int(number.rounded())
            return (frames < 0 ? "-" : "") + Timecode.string(for: rate.time(ofFrame: abs(frames)), rate: rate)
        case .none: return spec.sliderRange.map { $0.upperBound - $0.lowerBound > 50 } == true ? fixed(number, 1) : fixed(number, 2)
        }
    }

    static func fixed(_ value: Double, _ digits: Int) -> String {
        let text = String(format: "%.\(digits)f", value)
        // "-0.0" reads as a mistake.
        return text.hasPrefix("-") && Double(text) == 0 ? String(text.dropFirst()) : text
    }

    /// Reads a typed number in the property's units. Accepts the displayed forms ("100%", "1x+30°",
    /// "12 dB", timecode for seconds) and plain numbers. Nil when it isn't a number.
    static func parse(_ text: String, spec: PropertySpec, rate: FrameRate) -> Double? {
        var t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard !t.isEmpty else { return nil }
        if spec.unit == .frames {
            let negative = t.hasPrefix("-")
            let body = negative ? String(t.dropFirst()) : t
            if body.contains(":") || body.contains(";") {
                guard let frame = Timecode.frameIndex(from: body, rate: rate) else { return nil }
                return Double(negative ? -frame : frame)
            }
            return Double(t).map { $0.rounded() }
        }
        if spec.unit == .seconds {
            if let frame = Timecode.frameIndex(from: t, rate: rate), t.contains(":") || t.contains(";") { return rate.time(ofFrame: frame).seconds }
            return Double(t)
        }
        for suffix in ["°", "%", "dB", "db", "px"] where t.hasSuffix(suffix) { t = String(t.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces) }
        if isRotation(spec), let x = t.firstIndex(where: { $0 == "x" || $0 == "X" }) {
            guard let turns = Double(t[..<x]), let rest = Double(t[t.index(after: x)...]) else { return nil }
            let value = turns * 360 + (turns < 0 ? -abs(rest) : rest)
            return value.isFinite ? value : nil
        }
        guard let value = Double(t), value.isFinite else { return nil }
        return value
    }

    /// `value` clamped to the spec's legal range.
    static func clamp(_ value: Double, spec: PropertySpec) -> Double {
        guard let range = spec.range else { return value }
        return min(max(value, range.lowerBound), range.upperBound)
    }

    /// A value read for display or a text form for kinds without fields.
    static func summary(_ value: PropertyValue, spec: PropertySpec, layers: [Layer]) -> String {
        switch value {
        case .bool(let on): on ? "On" : "Off"
        case .choice(let index): spec.choices.indices.contains(index) ? spec.choices[index] : "—"
        case .string(let s): s
        case .text(let document): document.text.replacingOccurrences(of: "\n", with: " ")
        case .path: "Shape…"
        case .gradient: "Gradient…"
        case .curve: "Curve…"
        case .layer(let id): id.flatMap { id in layers.first { $0.id == id }?.name } ?? "None"
        case .color: ""
        default: ""
        }
    }
}

/// One clickable part of a property row's value.
struct ValueField: Hashable {
    enum Kind: Hashable {
        /// A scrub field for one number of the value.
        case number(dimension: Int)
        /// Scale's chain: the dimensions move together.
        case link
        case color
        case toggle
        /// A menu: a choice or a layer input.
        case menu
        /// Text that can't be edited here (a path, a gradient, source text).
        case display
    }

    var kind: Kind
    /// In outline coordinates.
    var rect: CGRect
}

enum ValueFieldLayout {
    /// The width of one number field (monospaced digits make every value fit the same field).
    static func numberWidth(_ spec: PropertySpec) -> CGFloat {
        switch spec.unit {
        case .degrees where ValueFormat.isRotation(spec): 78
        case .seconds, .frames: 84
        case .decibels: 70
        default: 56
        }
    }

    /// The fields of a property row whose spec is `spec`, in a row spanning `row` (outline coordinates).
    static func fields(spec: PropertySpec, row: CGRect, columns: OutlineColumns) -> [ValueField] {
        let x = columns.valueX
        let height = Theme.Timeline.rowHeight - 8
        let y = row.minY + (row.height - height) / 2
        func box(_ x: CGFloat, _ width: CGFloat) -> CGRect { CGRect(x: x, y: y, width: width, height: height) }
        switch spec.kind {
        case .number, .vec2, .vec3:
            var fields: [ValueField] = []
            var cursor = x
            if spec.id == "scale" && spec.kind != .number {
                fields.append(ValueField(kind: .link, rect: box(cursor, 18)))
                cursor += 22
            }
            let width = numberWidth(spec)
            for dimension in 0..<spec.kind.dimensions {
                fields.append(ValueField(kind: .number(dimension: dimension), rect: box(cursor, width)))
                cursor += width + Theme.Timeline.fieldGap
            }
            return fields
        case .color: return [ValueField(kind: .color, rect: box(x, 32))]
        case .bool: return [ValueField(kind: .toggle, rect: box(x, 18))]
        case .choice, .layer: return [ValueField(kind: .menu, rect: box(x, 150))]
        default: return [ValueField(kind: .display, rect: box(x, 180))]
        }
    }
}
