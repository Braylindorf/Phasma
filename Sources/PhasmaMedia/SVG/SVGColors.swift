import Foundation
import PhasmaCore

enum SVGColors {
    // CSS Color 4 named-color table and functional color syntax.
    // https://www.w3.org/TR/css-color-4/#named-colors
    static func read(_ text: String, current: RGBAColor) -> RGBAColor? {
        let value = text.svgTrimmed.lowercased()
        switch value {
        case "currentcolor": return current
        case "transparent": return .clear
        default: break
        }
        if value.first == "#" {
            var digits = Array(value.dropFirst())
            if digits.count == 3 || digits.count == 4 { digits = digits.flatMap { [$0, $0] } }
            guard digits.count == 6 || digits.count == 8,
                  digits.allSatisfy({ $0.isHexDigit }), let bits = UInt32(String(digits), radix: 16) else { return nil }
            return rgb(digits.count == 8 ? bits >> 8 : bits, alpha: digits.count == 8 ? Double(bits & 255) / 255 : 1)
        }
        if let open = value.firstIndex(of: "("), value.last == ")" {
            let kind = value[..<open]
            let components = value[value.index(after: open)..<value.index(before: value.endIndex)]
                .split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == "/" }).map(String.init)
            guard components.count == 3 || components.count == 4 else { return nil }
            let alpha = components.count == 4 ? svgUnit(components[3]) : 1
            guard let alpha else { return nil }
            switch kind {
            case "rgb", "rgba":
                func channel(_ text: String) -> Double? {
                    if text.last == "%" { return svgUnit(text) }
                    guard let n = Double(text), n.isFinite else { return nil }
                    return min(max(n / 255, 0), 1)
                }
                guard let r = channel(components[0]), let g = channel(components[1]),
                      let b = channel(components[2]) else { return nil }
                return RGBAColor(red: r, green: g, blue: b, alpha: alpha)
            case "hsl", "hsla":
                var scanner = SVGNumbers(components[0])
                func percent(_ text: String) -> Double? {
                    if text.hasSuffix("%") { return svgUnit(text) }
                    guard let value = Double(text), value.isFinite else { return nil }
                    return min(max(value / 100, 0), 1)
                }
                guard let number = try? scanner.number(separated: false),
                      let saturation = percent(components[1]), let lightness = percent(components[2]) else { return nil }
                let revolution: Double
                switch scanner.remainder {
                case "", "deg": revolution = 360
                case "grad": revolution = 400
                case "rad": revolution = 2 * .pi
                case "turn": revolution = 1
                default: return nil
                }
                let wrapped = number.truncatingRemainder(dividingBy: revolution) / revolution
                let hue = (wrapped < 0 ? wrapped + 1 : wrapped) * 12
                let amplitude = saturation * min(lightness, 1 - lightness)
                func channel(_ offset: Double) -> Double {
                    let k = (offset + hue).truncatingRemainder(dividingBy: 12)
                    return lightness - amplitude * max(-1, min(k - 3, 9 - k, 1))
                }
                return RGBAColor(red: channel(0), green: channel(8), blue: channel(4), alpha: alpha)
            default: return nil
            }
        }
        return names[value].map { rgb($0) }
    }

    private static func rgb(_ value: UInt32, alpha: Double = 1) -> RGBAColor {
        RGBAColor(red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255,
                  blue: Double(value & 255) / 255, alpha: alpha)
    }

    private static let names: [String: UInt32] = {
        let entries = """
        aliceblue:f0f8ff antiquewhite:faebd7 aqua:00ffff aquamarine:7fffd4 azure:f0ffff
        beige:f5f5dc bisque:ffe4c4 black:000000 blanchedalmond:ffebcd blue:0000ff blueviolet:8a2be2
        brown:a52a2a burlywood:deb887 cadetblue:5f9ea0 chartreuse:7fff00 chocolate:d2691e coral:ff7f50
        cornflowerblue:6495ed cornsilk:fff8dc crimson:dc143c cyan:00ffff darkblue:00008b darkcyan:008b8b
        darkgoldenrod:b8860b darkgray:a9a9a9 darkgreen:006400 darkgrey:a9a9a9 darkkhaki:bdb76b
        darkmagenta:8b008b darkolivegreen:556b2f darkorange:ff8c00 darkorchid:9932cc darkred:8b0000
        darksalmon:e9967a darkseagreen:8fbc8f darkslateblue:483d8b darkslategray:2f4f4f darkslategrey:2f4f4f
        darkturquoise:00ced1 darkviolet:9400d3 deeppink:ff1493 deepskyblue:00bfff dimgray:696969
        dimgrey:696969 dodgerblue:1e90ff firebrick:b22222 floralwhite:fffaf0 forestgreen:228b22 fuchsia:ff00ff
        gainsboro:dcdcdc ghostwhite:f8f8ff gold:ffd700 goldenrod:daa520 gray:808080 green:008000
        greenyellow:adff2f grey:808080 honeydew:f0fff0 hotpink:ff69b4 indianred:cd5c5c indigo:4b0082
        ivory:fffff0 khaki:f0e68c lavender:e6e6fa lavenderblush:fff0f5 lawngreen:7cfc00 lemonchiffon:fffacd
        lightblue:add8e6 lightcoral:f08080 lightcyan:e0ffff lightgoldenrodyellow:fafad2 lightgray:d3d3d3
        lightgreen:90ee90 lightgrey:d3d3d3 lightpink:ffb6c1 lightsalmon:ffa07a lightseagreen:20b2aa
        lightskyblue:87cefa lightslategray:778899 lightslategrey:778899 lightsteelblue:b0c4de lightyellow:ffffe0
        lime:00ff00 limegreen:32cd32 linen:faf0e6 magenta:ff00ff maroon:800000 mediumaquamarine:66cdaa
        mediumblue:0000cd mediumorchid:ba55d3 mediumpurple:9370db mediumseagreen:3cb371 mediumslateblue:7b68ee
        mediumspringgreen:00fa9a mediumturquoise:48d1cc mediumvioletred:c71585 midnightblue:191970
        mintcream:f5fffa mistyrose:ffe4e1 moccasin:ffe4b5 navajowhite:ffdead navy:000080 oldlace:fdf5e6
        olive:808000 olivedrab:6b8e23 orange:ffa500 orangered:ff4500 orchid:da70d6 palegoldenrod:eee8aa
        palegreen:98fb98 paleturquoise:afeeee palevioletred:db7093 papayawhip:ffefd5 peachpuff:ffdab9
        peru:cd853f pink:ffc0cb plum:dda0dd powderblue:b0e0e6 purple:800080 rebeccapurple:663399
        red:ff0000 rosybrown:bc8f8f royalblue:4169e1 saddlebrown:8b4513 salmon:fa8072 sandybrown:f4a460
        seagreen:2e8b57 seashell:fff5ee sienna:a0522d silver:c0c0c0 skyblue:87ceeb slateblue:6a5acd
        slategray:708090 slategrey:708090 snow:fffafa springgreen:00ff7f steelblue:4682b4 tan:d2b48c
        teal:008080 thistle:d8bfd8 tomato:ff6347 turquoise:40e0d0 violet:ee82ee wheat:f5deb3 white:ffffff
        whitesmoke:f5f5f5 yellow:ffff00 yellowgreen:9acd32
        """
        return Dictionary(uniqueKeysWithValues: entries.split(whereSeparator: \.isWhitespace).compactMap {
            let fields = $0.split(separator: ":")
            guard fields.count == 2, let code = UInt32(fields[1], radix: 16) else { return nil }
            return (String(fields[0]), code)
        })
    }()
}
