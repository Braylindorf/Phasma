import CoreText
import Foundation
import PhasmaCore

// https://lottiefiles.github.io/lottie-docs/text/
private let justifications: [TextJustification] =
    [.left, .right, .center, .justifyLastLeft, .justifyLastRight, .justifyLastCenter, .justifyAll]
private let animatorFields: LottieFields = [
    ("anchorPoint", "a"), ("position", "p"), ("scale", "s"), ("skew", "sk"), ("skewAxis", "sa"),
    ("rotation", "r"), ("opacity", "o"), ("fillColor", "fc"), ("strokeColor", "sc"), ("strokeWidth", "sw"),
    ("tracking", "t"), ("lineSpacing", "ls"), ("blur", "bl")
]
private let selectorFields: LottieFields = [
    ("start", "s"), ("end", "e"), ("offset", "o"), ("amount", "a"), ("smoothness", "sm"),
    ("easeHigh", "xe"), ("easeLow", "ne")
]

struct LottieFonts {
    let list: [String: LottieObject]
    private let installed: Set<String>

    init(_ records: [LottieObject]) {
        var list: [String: LottieObject] = [:]
        for record in records {
            if let name = record.string("fName"), list[name] == nil { list[name] = record }
        }
        self.list = list
        installed = Set(CTFontManagerCopyAvailablePostScriptNames() as? [String] ?? [])
    }

    func resolve(_ name: String, warn: LottieWarning) -> String {
        if installed.contains(name) { return name }
        if let family = list[name]?.string("fFamily") {
            let style = list[name]?.string("fStyle")
            let query = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary)
            let matches = CTFontDescriptorCreateMatchingFontDescriptors(query, nil) as? [CTFontDescriptor] ?? []
            for descriptor in matches {
                let font = CTFontCreateWithFontDescriptor(descriptor, 12, nil)
                let actualStyle = CTFontCopyName(font, kCTFontStyleNameKey) as String?
                let actualFamily = CTFontCopyFamilyName(font) as String
                if actualFamily.caseInsensitiveCompare(family) == .orderedSame,
                   actualStyle?.caseInsensitiveCompare(style ?? "Regular") == .orderedSame {
                    return CTFontCopyPostScriptName(font) as String
                }
            }
        }
        warn("The font “\(name)” is not installed.")
        return name
    }

    static func record(_ name: String) -> LottieObject {
        let font = CTFontCreateWithName(name as CFString, 12, nil)
        let installed = CTFontCopyPostScriptName(font) as String == name
        return ["fName": name, "fFamily": installed ? CTFontCopyFamilyName(font) as String : name,
                "fStyle": installed ? (CTFontCopyName(font, kCTFontStyleNameKey) as String? ?? "Regular") : "Regular",
                "ascent": 100 * Double(CTFontGetAscent(font)) / 12, "fOrigin": 0]
    }
}

extension LottiePropertyReader {
    func text(_ object: LottieObject, fonts: LottieFonts) -> (data: TextLayerData, boxOffset: Vec2) {
        let documents = object.object("d") ?? [:]
        var records = documents.objects("k")
        if let document = documents.object("k") { records = [["s": document, "t": clock.origin]] }
        var positions = Set<Vec2>()
        var keys: [MediaTime: Keyframe] = [:]
        for record in records {
            guard let time = clock.time(record.number("t") ?? clock.origin),
                  let json = record.object("s"), let string = json.string("t") else {
                warn("An invalid text document keyframe was left out.")
                continue
            }
            let font = fonts.resolve(json.string("f") ?? "HelveticaNeue", warn: warn)
            var style = TextStyle(fontName: font, fontSize: json.number("s") ?? 72,
                                  fillColor: lottieColor(json["fc"]), strokeColor: lottieColor(json["sc"]),
                                  strokeWidth: json.number("sw") ?? 0, strokeOverFill: json.flag("of"),
                                  tracking: json.number("tr") ?? 0, leading: json.number("lh"),
                                  baselineShift: json.number("ls") ?? 0)
            style.allCaps = json.integer("ca") == 1
            if json.integer("ca") == 2 { warn("Small caps were left out.") }
            let index = json.integer("j") ?? 0
            let box = lottieVector(json["sz"]).map { Vec2($0.x, $0.y) }
            let boxPosition = box == nil ? Vec2.zero : lottieVector(json["ps"]).map { Vec2($0.x, $0.y) } ?? .zero
            positions.insert(boxPosition)
            let value = PropertyValue.text(TextDocument(text: string.replacingOccurrences(of: "\r", with: "\n"),
                style: style, justification: justifications.indices.contains(index) ? justifications[index] : .left,
                boxSize: box))
            if keys[time] != nil { warn("A duplicate text document keyframe was replaced.") }
            keys[time] = Keyframe(time: time, value: value, interpolationOut: .hold)
        }
        let sorted = keys.values.sorted { $0.time < $1.time }
        let initial = sorted.first?.value.text ?? TextDocument()
        var data = TextLayerData(initial, animators: object.objects("a").compactMap { animator($0) })
        if sorted.count > 1 || documents.flag("a") || (sorted.first?.time ?? .zero) != .zero {
            data.sourceText.keyframes = sorted
        }
        if let expression = documents.string("x") { data.sourceText.expression = ExpressionSource(expression) }
        if positions.count > 1 { warn("Animated text box placement was left out.") }
        if !(object.object("p") ?? [:]).isEmpty { warn("Text on a path was left out.") }
        return (data, positions.count == 1 ? positions.first ?? .zero : .zero)
    }

    private func animator(_ object: LottieObject) -> TextAnimator? {
        let style = object.object("a") ?? [:]
        var properties: [String: AnimatedProperty] = [:]
        for (id, key) in animatorFields {
            let raw = style[key] ?? (id == "rotation" ? style["rz"] : nil)
            guard let spec = TextAnimator.specs.first(where: { $0.id == id }), let raw else { continue }
            properties[id] = read(raw, default: spec.makeProperty()) { value in
                if spec.kind == .vec2, let scalar = lottieNumbers(value), scalar.count == 1 {
                    return .vec2(id == "lineSpacing" ? Vec2(0, scalar[0]) : Vec2(repeating: scalar[0]))
                }
                return Self.decode(value, kind: spec.kind)
            }
        }
        let supported = Set(animatorFields.map(\.key) + ["rz"])
        if style.keys.contains(where: { !supported.contains($0) }) { warn("Some text animator properties were left out.") }
        var selectors: [TextRangeSelector] = []
        if let selector = object.object("s") {
            guard !selector.flag("t"), selector.integer("r") != 2,
                  selector.integer("m") == nil || selector.integer("m") == 1 else {
                warn("A text animator using expression, index, or non-additive selection was left out.")
                return nil
            }
            let units = TextSelectorUnit.allCases, shapes = TextSelectorShape.allCases
            let unit = selector.integer("b").flatMap { $0 > 0 && $0 <= units.count ? units[$0 - 1] : nil } ?? .characters
            let shape = selector.integer("sh").flatMap { $0 > 0 && $0 <= shapes.count ? shapes[$0 - 1] : nil } ?? .square
            var range = TextRangeSelector(name: selector.string("nm") ?? "Range Selector 1", unit: unit, shape: shape,
                                          randomizeOrder: selector.flag("rn"))
            for (id, key) in selectorFields {
                guard let spec = TextRangeSelector.specs.first(where: { $0.id == id }), let raw = selector[key] else { continue }
                range.properties[id] = read(raw, default: spec.makeProperty())
            }
            selectors.append(range)
        }
        return TextAnimator(name: object.string("nm") ?? "Animator 1", isEnabled: !object.flag("hd"),
                            selectors: selectors, properties: properties)
    }
}

extension LottiePropertyWriter {
    func text(_ data: TextLayerData, fontNames: inout Set<String>) -> LottieObject {
        func document(_ value: PropertyValue) -> LottieObject {
            let doc = value.text ?? TextDocument()
            let style = doc.style
            fontNames.insert(style.fontName)
            if !doc.runs.isEmpty || style.fauxBold || style.fauxItalic || style.horizontalScale != 100 || style.verticalScale != 100 {
                warn("Per-range styles, faux font styles, or character scale in source text were left out.")
            }
            var object: LottieObject = [
                "t": doc.text.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r"),
                "f": style.fontName, "s": style.fontSize, "sw": style.strokeWidth, "of": style.strokeOverFill,
                "tr": style.tracking, "ls": style.baselineShift, "j": justifications.firstIndex(of: doc.justification) ?? 0,
                "ca": style.allCaps ? 1 : 0
            ]
            if let color = style.fillColor { object["fc"] = lottieRGB(color) }
            if let color = style.strokeColor { object["sc"] = lottieRGB(color) }
            if [style.fillColor, style.strokeColor].compactMap({ $0 }).contains(where: { $0.alpha != 1 }) {
                warn("Source text color alpha was left out.")
            }
            object["lh"] = style.leading
            if let box = doc.boxSize { object["sz"] = [box.x, box.y]; object["ps"] = [0, 0] }
            return object
        }
        let property = data.sourceText
        let documents: [LottieObject] = property.isAnimated
            ? property.keyframes.map { ["t": clock.frame($0.time), "s": document($0.value)] }
            : [["t": clock.origin, "s": document(property.base)]]
        var text: LottieObject = ["k": documents]
        if property.keyframes.count == 1 { text["a"] = 1 }
        if let expression = property.expression {
            if expression.isEnabled {
                text["x"] = expression.text
                warn("An expression was exported and may require a player with expression support.")
            } else { warn("A disabled expression was left out.") }
        }
        if data.outline != nil {
            warn("The text outline was left out of the Lottie file.")
        }
        let animators: [LottieObject] = data.animators.compactMap { animator in
            guard animator.isEnabled else { warn("A disabled text animator was left out."); return nil }
            if animator.clipID != TextAnimatorClip.none {
                warn("The line clip was left out of the Lottie file.")
            }
            if animator.groupingID != TextAnimatorGrouping.character {
                warn("The group pivot was left out of the Lottie file.")
            }
            if animator.properties["positionEm"] != nil {
                warn("The em-based position (positionEm) was left out of the Lottie file.")
            }

            let hasSequence = animator.selectors.contains { $0.kindID == TextSelectorKind.sequence }
            let hasWiggly = animator.selectors.contains { $0.kindID == TextSelectorKind.wiggly }
            let hasNonAddMode = animator.selectors.contains { $0.modeID != TextSelectorMode.add }
            let hasOtherUnsupported = animator.hasOnlyUnsupportedSelectors
                || animator.selectors.contains { !$0.isSupported && $0.kindID != TextSelectorKind.sequence && $0.kindID != TextSelectorKind.wiggly }

            if hasSequence { warn("The sequence selector was left out of the Lottie file.") }
            if hasWiggly { warn("The wiggly selector was left out of the Lottie file.") }
            if hasNonAddMode { warn("The non-additive selector mode was left out of the Lottie file.") }
            if hasOtherUnsupported { warn("An unsupported text selector was left out of the Lottie file.") }

            // When an unsupported selector determines the animator, omit the animator as a unit
            // rather than exporting its displacement unbounded across the whole title.
            if hasSequence || hasWiggly || hasNonAddMode || hasOtherUnsupported {
                return nil
            }

            var style: LottieObject = [:]
            for (id, key) in animatorFields {
                if let property = animator.properties[id] { style[key] = id == "position" ? position(property) : write(property) }
            }
            if style.isEmpty && !animator.properties.isEmpty {
                return nil
            }
            var output: LottieObject = ["nm": animator.name, "a": style]
            if let selector = animator.selectors.first {
                if animator.selectors.count > 1 { warn("Additional selectors on a text animator were left out.") }
                if selector.properties["randomSeed"] != nil { warn("A text selector's random seed was left out.") }
                var range: LottieObject = [
                    "nm": selector.name, "t": 0, "r": 1, "rn": selector.randomizeOrder ? 1 : 0,
                    "b": (TextSelectorUnit.allCases.firstIndex(of: selector.unit) ?? 0) + 1,
                    "sh": (TextSelectorShape.allCases.firstIndex(of: selector.shape) ?? 0) + 1
                ]
                for (id, key) in selectorFields {
                    if let property = selector.properties[id] ?? TextRangeSelector.specs.first(where: { $0.id == id })?.makeProperty() {
                        range[key] = write(property)
                    }
                }
                output["s"] = range
            }
            return output
        }
        return ["d": text, "a": animators, "p": LottieObject(),
                "m": ["g": 1, "a": ["a": 0, "k": [0, 0]]] as LottieObject]
    }
}

func lottieTranslatedAnchor(_ property: AnimatedProperty, by offset: Vec2) -> AnimatedProperty {
    guard offset != .zero else { return property }
    func translated(_ value: PropertyValue) -> PropertyValue {
        switch value {
        case .vec2(let v): return .vec2(v - offset)
        case .vec3(let v): return .vec3(v - Vec3(offset.x, offset.y, 0))
        default: return value
        }
    }
    var updated = property
    updated.base = translated(property.base)
    updated.keyframes = property.keyframes.map { key in
        var key = key
        key.value = translated(key.value)
        return key
    }
    return updated
}
