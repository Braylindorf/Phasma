import Foundation
import PhasmaCore

struct SVGStyle {
    private static let inherited: Set<String> = [
        "color", "fill", "stroke", "fill-rule", "clip-rule", "fill-opacity", "stroke-opacity",
        "stroke-width", "stroke-linecap", "stroke-linejoin", "stroke-miterlimit", "stroke-dasharray",
        "stroke-dashoffset", "visibility", "marker", "marker-start", "marker-mid", "marker-end", "paint-order"
    ]
    static let properties = inherited.union([
        "opacity", "display", "clip-path", "mask", "filter", "mix-blend-mode", "transform", "transform-origin",
        "stop-color", "stop-opacity", "vector-effect", "overflow", "d", "x", "y", "width", "height",
        "rx", "ry", "cx", "cy", "r"
    ])

    private var values: [String: String] = [:]

    subscript(_ property: String) -> String? { values[property] }

    func applying(_ declarations: [String: String]) -> Self {
        var child = Self(values: values.filter { Self.inherited.contains($0.key) })
        for (property, value) in declarations {
            switch value {
            case "inherit": child.values[property] = values[property]
            case "unset" where Self.inherited.contains(property): break
            case "initial", "unset": child.values[property] = nil
            case "currentColor" where property == "color", "currentcolor" where property == "color":
                child.values[property] = values[property]
            default: child.values[property] = value
            }
        }
        return child
    }

    var isHidden: Bool { self["visibility"] == "hidden" || self["visibility"] == "collapse" }
    var opacity: Double { self["opacity"].flatMap(svgUnit) ?? 1 }
    var currentColor: RGBAColor { self["color"].flatMap { SVGColors.read($0, current: .black) } ?? .black }
}

private struct SVGDeclaration {
    var property: String
    var value: String
    var important: Bool
}

private struct SVGRuleValue {
    var value: String
    var rank: Int
    var order: Int

    func outranks(_ other: Self?) -> Bool {
        guard let other else { return true }
        return (rank, order) >= (other.rank, other.order)
    }
}

// SVG presentation attributes have zero specificity and precede author rules. Simple selectors
// index by their one key; the cascade compares importance, specificity, then source order.
// https://www.w3.org/TR/SVG2/styling.html#PresentationAttributes
struct SVGStyleSheet {
    private var rules: [String: [String: SVGRuleValue]] = [:]
    private var order = 0
    private var declarationCache: [ObjectIdentifier: [String: String]] = [:]

    mutating func add(_ css: String) -> Bool {
        guard css.utf8.count <= 256_000 else { return false }
        var clean = ""
        var source = css[...]
        while let open = source.range(of: "/*") {
            clean += source[..<open.lowerBound]
            source = source[open.upperBound...]
            guard let close = source.range(of: "*/") else { return false }
            source = source[close.upperBound...]
        }
        clean += source
        var rest = clean[...]
        var complete = true
        while let open = rest.firstIndex(of: "{") {
            let selectors = rest[..<open]
            let body = rest[rest.index(after: open)...]
            guard let close = body.firstIndex(of: "}") else { return false }
            rest = body[body.index(after: close)...]
            let declarations = Self.declarations(body[..<close])
            for selector in selectors.split(separator: ",") {
                guard order < 2_048 else { return false }
                let key = selector.svgTrimmed
                let name = key.first == "." || key.first == "#" ? key.dropFirst() : key[...]
                guard !name.isEmpty, !(name.first?.isNumber ?? true),
                      name.utf8.allSatisfy({ $0 == 45 || $0 == 95 || (48...57).contains($0)
                           || (65...90).contains($0) || (97...122).contains($0) }) else {
                    complete = false
                    continue
                }
                let specificity = key.first == "#" ? 3 : key.first == "." ? 2 : 1
                var winners = rules[key] ?? [:]
                for entry in declarations {
                    let candidate = SVGRuleValue(value: entry.value, rank: specificity + (entry.important ? 8 : 0),
                                                 order: order)
                    if candidate.outranks(winners[entry.property]) { winners[entry.property] = candidate }
                }
                rules[key] = winners
                order += 1
            }
        }
        return complete && rest.svgTrimmed.isEmpty
    }

    mutating func declarations(for element: SVGElement) -> [String: String] {
        let identity = ObjectIdentifier(element)
        if let cached = declarationCache[identity] { return cached }
        var values: [String: SVGRuleValue] = [:]
        for (key, value) in element.attributes where SVGStyle.properties.contains(key) {
            values[key] = SVGRuleValue(value: value.svgTrimmed, rank: 0, order: 0)
        }
        var matched = Set<String>([element.name])
        if let id = element.id { matched.insert("#" + id) }
        if let classes = element.attributes["class"] {
            for part in classes.split(whereSeparator: \.isWhitespace) { matched.insert("." + part) }
        }
        // Each matched rule has a distinct source-order ordinal, so Set iteration cannot change the result.
        for key in matched {
            for (property, candidate) in rules[key] ?? [:] {
                if candidate.outranks(values[property]) { values[property] = candidate }
            }
        }
        if let inline = element.attributes["style"] {
            for entry in Self.declarations(inline) {
                let candidate = SVGRuleValue(value: entry.value, rank: entry.important ? 12 : 4, order: 0)
                if candidate.outranks(values[entry.property]) { values[entry.property] = candidate }
            }
        }
        let output = values.mapValues(\.value)
        declarationCache[identity] = output
        return output
    }

    private static func declarations(_ text: some StringProtocol) -> [SVGDeclaration] {
        text.split(separator: ";").compactMap { declaration in
            guard let colon = declaration.firstIndex(of: ":") else { return nil }
            let property = declaration[..<colon].svgTrimmed.lowercased()
            guard SVGStyle.properties.contains(property) else { return nil }
            var value = declaration[declaration.index(after: colon)...].svgTrimmed
            var important = false
            if let mark = value.lastIndex(of: "!"), value[value.index(after: mark)...].svgTrimmed.lowercased() == "important" {
                important = true
                value = value[..<mark].svgTrimmed
            }
            guard !value.isEmpty else { return nil }
            return SVGDeclaration(property: property, value: value, important: important)
        }
    }
}
