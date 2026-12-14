import PhasmaCore

// https://lottie.github.io/lottie-spec/latest/specs/shapes/
private let shapeTypes: [String: ShapeItemType] = [
    "gr": .group, "rc": .rectangle, "el": .ellipse, "sr": .polystar, "sh": .path,
    "fl": .fill, "st": .stroke, "gf": .gradientFill, "gs": .gradientStroke,
    "tm": .trimPaths, "rp": .repeater, "rd": .roundCorners, "mm": .mergePaths,
    "op": .offsetPaths, "pb": .puckerBloat, "zz": .zigZag, "tw": .twist
]

typealias LottieFields = [(id: String, key: String)]
let lottieTransformFields: LottieFields = [
    ("anchorPoint", "a"), ("position", "p"), ("scale", "s"), ("rotation", "r"), ("opacity", "o"),
    ("skew", "sk"), ("skewAxis", "sa"), ("startOpacity", "so"), ("endOpacity", "eo")
]

private let shapeFields: [ShapeItemType: LottieFields] = [
    .rectangle: [("size", "s"), ("position", "p"), ("roundness", "r")],
    .ellipse: [("size", "s"), ("position", "p")],
    .polystar: [("points", "pt"), ("position", "p"), ("rotation", "r"), ("innerRadius", "ir"),
                ("outerRadius", "or"), ("innerRoundness", "is"), ("outerRoundness", "os")],
    .path: [("path", "ks")],
    .fill: [("color", "c"), ("opacity", "o")],
    .stroke: [("color", "c"), ("opacity", "o"), ("width", "w"), ("miterLimit", "ml")],
    .gradientFill: [("startPoint", "s"), ("endPoint", "e"), ("opacity", "o")],
    .gradientStroke: [("startPoint", "s"), ("endPoint", "e"), ("opacity", "o"), ("width", "w"), ("miterLimit", "ml")],
    .trimPaths: [("start", "s"), ("end", "e"), ("offset", "o")],
    .repeater: [("copies", "c"), ("offset", "o")],
    .roundCorners: [("radius", "r")],
    .offsetPaths: [("amount", "a"), ("miterLimit", "ml")],
    .puckerBloat: [("amount", "a")],
    .zigZag: [("size", "s"), ("ridges", "r"), ("points", "pt")],
    .twist: [("angle", "a"), ("center", "c")]
]

private let shapeChoices: [ShapeItemType: LottieFields] = [
    .polystar: [("type", "sy")], .fill: [("fillRule", "r")],
    .stroke: [("lineCap", "lc"), ("lineJoin", "lj")],
    .gradientFill: [("fillRule", "r"), ("type", "t")],
    .gradientStroke: [("type", "t"), ("lineCap", "lc"), ("lineJoin", "lj")],
    .trimPaths: [("mode", "m")], .repeater: [("composite", "m")],
    .offsetPaths: [("lineJoin", "lj")], .mergePaths: [("mode", "mm")]
]

private let dashFields: LottieFields = [("dash", "d"), ("gap", "g"), ("dashOffset", "o")]

extension LottiePropertyReader {
    func shapes(_ objects: [LottieObject], depth: Int = 0) -> [ShapeItem] {
        guard depth < 64 else { warn("A deeply nested shape group was left out."); return [] }
        return objects.compactMap { object in
            let code = object.string("ty") ?? "unknown"
            guard let type = shapeTypes[code] else {
                warn("A shape item of type “\(code)” was left out.")
                return nil
            }
            var item = ShapeItem(type: type, name: object.string("nm"), isEnabled: !object.flag("hd"))
            func readFields(_ fields: LottieFields, from source: LottieObject) {
                for (id, key) in fields {
                    guard let fallback = item.property(id), let raw = source[key] else { continue }
                    if id == "miterLimit", let number = lottieNumber(raw) {
                        item.properties[id] = .number(number)
                    } else if id == "points", type == .zigZag {
                        item.properties[id] = read(raw, default: fallback) { value in
                            guard let index = lottieNumbers(value)?.first, index == 1 || index == 2 else { return nil }
                            return .choice(index == 1 ? 0 : 1)
                        }
                    } else {
                        item.properties[id] = read(raw, default: fallback)
                    }
                }
            }
            readFields(shapeFields[type] ?? [], from: object)
            for (id, key) in shapeChoices[type] ?? [] {
                if let index = object.integer(key) {
                    if index > 0, let spec = type.spec(id), index <= spec.choices.count {
                        item.properties[id] = AnimatedProperty(.choice(index - 1))
                    } else { warn("A shape option could not be represented.") }
                }
            }
            if type.isPaint, let blend = object.integer("bm") {
                if lottieBlendModes.indices.contains(blend),
                   let index = BlendMode.allCases.firstIndex(of: lottieBlendModes[blend]) {
                    item.properties["blendMode"] = AnimatedProperty(.choice(index))
                } else { warn("A shape blend mode could not be represented.") }
            }
            switch type {
            case .group:
                var children = object.objects("it")
                if let last = children.last, last.string("ty") == "tr" {
                    children.removeLast()
                    readFields(lottieTransformFields, from: last)
                }
                item.items = shapes(children, depth: depth + 1)
            case .repeater:
                readFields(lottieTransformFields, from: object.object("tr") ?? [:])
            case .gradientFill, .gradientStroke:
                if let gradients = object.object("g"), let count = gradients.integer("p"), count > 0,
                   let fallback = item.property("colors") {
                    item.properties["colors"] = read(gradients["k"], default: fallback) {
                        LottieGradient.read($0, colorCount: count).map(PropertyValue.gradient)
                    }
                } else { warn("A gradient has an invalid stop array.") }
                if let highlight = object.object("h"), highlight.flag("a") || lottieNumbers(highlight["k"])?.first != 0 {
                    warn("A gradient's off-center highlight was left out.")
                }
            default: break
            }
            if type == .stroke || type == .gradientStroke {
                let dashes = object.objects("d")
                for (id, name) in dashFields {
                    let matching = dashes.filter { $0.string("n") == name }
                    if matching.count > 1 { warn("Additional stroke dashes or gaps were left out.") }
                    guard let first = matching.first else { continue }
                    if let fallback = item.property(id) { item.properties[id] = read(first["v"], default: fallback) }
                    else { warn("A gradient stroke's dash pattern was left out.") }
                }
            }
            if object.integer("d") == 3, type.isPath {
                if type == .path, var property = item.property("path") {
                    func reversed(_ value: PropertyValue) -> PropertyValue {
                        guard case .path(let path) = value else { return value }
                        return .path(BezierPath(contours: path.contours.map { contour in
                            var vertices = Array(contour.vertices.reversed())
                            if contour.isClosed, let first = vertices.popLast() { vertices.insert(first, at: 0) }
                            return PathContour(vertices: vertices.map {
                                PathVertex($0.point, inTangent: $0.outTangent, outTangent: $0.inTangent)
                            }, isClosed: contour.isClosed)
                        }))
                    }
                    property.base = reversed(property.base)
                    property.keyframes = property.keyframes.map { key in
                        var key = key
                        key.value = reversed(key.value)
                        return key
                    }
                    item.properties["path"] = property
                } else { warn("A reversed parametric path was imported with its normal winding.") }
            }
            return item
        }
    }
}

extension LottiePropertyWriter {
    func shapes(_ items: [ShapeItem], depth: Int = 0) -> [LottieObject] {
        guard depth < 64 else { warn("A deeply nested shape group was left out."); return [] }
        return items.compactMap { item in
            guard item.unrecognizedTypeID == nil, let code = shapeTypes.first(where: { $0.value == item.type })?.key else {
                warn("The shape item “\(item.name)” was left out.")
                return nil
            }
            var object: LottieObject = ["ty": code, "nm": item.name, "hd": !item.isEnabled]
            func fields(_ mapping: LottieFields) -> LottieObject {
                var output: LottieObject = [:]
                for (id, key) in mapping {
                    guard let property = item.property(id) else { continue }
                    if id == "miterLimit", item.type != .offsetPaths {
                        output[key] = property.value(at: .zero).number ?? 4
                        if property.isAnimated || property.expression != nil { warn("An animated stroke miter limit was exported as a constant.") }
                    } else if id == "points", item.type == .zigZag {
                        output[key] = write(property) { ($0.choice ?? 0) + 1 }
                    } else if id == "position", item.type == .group || item.type == .repeater {
                        output[key] = position(property)
                    } else { output[key] = write(property) }
                }
                return output
            }
            object.merge(fields(shapeFields[item.type] ?? [])) { _, new in new }
            for (id, key) in shapeChoices[item.type] ?? [] {
                guard let property = item.property(id) else { continue }
                object[key] = (property.value(at: .zero).choice ?? 0) + 1
                if property.isAnimated || property.expression != nil { warn("An animated shape option was exported as a constant.") }
            }
            if item.type.isPaint, let index = item.property("blendMode")?.value(at: .zero).choice,
               BlendMode.allCases.indices.contains(index) {
                if let blend = lottieBlendModes.firstIndex(of: BlendMode.allCases[index]) { object["bm"] = blend }
                else { warn("A shape blend mode could not be exported.") }
            }
            if item.type.isPath { object["d"] = 1 }
            switch item.type {
            case .group:
                var transform = fields(lottieTransformFields)
                transform["ty"] = "tr"
                object["it"] = shapes(item.items, depth: depth + 1) + [transform]
            case .repeater:
                object["tr"] = fields(lottieTransformFields)
            case .gradientFill, .gradientStroke:
                if let property = item.property("colors") {
                    let gradients = ([property.base] + property.keyframes.map(\.value)).compactMap {
                        if case .gradient(let gradient) = $0 { return gradient }
                        return nil
                    }
                    let count = max(2, gradients.map { $0.stops.count }.max() ?? 0)
                    if gradients.contains(where: { !$0.stops.isEmpty && $0.stops.count != count }) {
                        warn("Gradient keyframes with different stop counts were padded for export.")
                    }
                    if gradients.contains(where: { $0.stops.contains { $0.midpoint != 0.5 } }) {
                        warn("Custom gradient stop midpoints were left out.")
                    }
                    let colors = write(property) { value in
                        let gradient: Gradient
                        if case .gradient(let stops) = value, !stops.stops.isEmpty { gradient = stops }
                        else { gradient = .blackToWhite }
                        return LottieGradient.write(gradient, count: count)
                    }
                    object["g"] = ["p": count, "k": colors] as LottieObject
                    object["h"] = ["a": 0, "k": 0]
                    object["a"] = ["a": 0, "k": 0]
                }
            default: break
            }
            if item.type == .stroke {
                let dashes: [LottieObject] = dashFields.compactMap { id, code in
                    guard let property = item.property(id),
                          property.base.number != 0 || property.isAnimated || property.expression != nil else { return nil }
                    return ["n": code, "v": write(property)]
                }
                if !dashes.isEmpty { object["d"] = dashes }
            }
            return object
        }
    }
}

private enum LottieGradient {
    static func read(_ raw: Any, colorCount: Int) -> Gradient? {
        guard let numbers = lottieNumbers(raw), colorCount <= numbers.count / 4 else { return nil }
        let colorEnd = colorCount * 4
        guard (numbers.count - colorEnd).isMultiple(of: 2) else { return nil }
        var colors: [(Double, RGBAColor)] = []
        for i in stride(from: 0, to: colorEnd, by: 4) {
            let rgb = RGBAColor(red: numbers[i + 1], green: numbers[i + 2], blue: numbers[i + 3])
            colors.append((numbers[i], rgb))
        }
        colors.sort { $0.0 < $1.0 }
        var opacity: [(Double, Double)] = []
        for i in stride(from: colorEnd, to: numbers.count, by: 2) {
            opacity.append((numbers[i], numbers[i + 1]))
        }
        opacity.sort { $0.0 < $1.0 }
        let sharedOffsets = Set(colors.map { $0.0 })
        let additional = Set(opacity.map { $0.0 }).subtracting(sharedOffsets)
        let addedColors = additional.compactMap { offset -> (Double, RGBAColor)? in
            guard let color = sample(colors, at: offset, mix: { $0.mixed(with: $1, $2) }) else { return nil }
            return (offset, color)
        }
        var opacityIndices: [Double: Int] = [:]
        let opacityAtStop = Dictionary(grouping: opacity, by: { $0.0 })
        return Gradient(stops: (colors + addedColors).map { offset, rgb in
            var color = rgb
            if let atOffset = opacityAtStop[offset] {
                let index = opacityIndices[offset, default: 0]
                color.alpha = atOffset[min(index, atOffset.count - 1)].1
                opacityIndices[offset] = index + 1
            } else {
                color.alpha = sample(opacity, at: offset, mix: { $0 + ($1 - $0) * $2 }) ?? 1
            }
            return GradientStop(offset: offset, color: color)
        })
    }

    private static func sample<T>(_ values: [(Double, T)], at offset: Double, mix: (T, T, Double) -> T) -> T? {
        guard let first = values.first else { return nil }
        var lo = 0, hi = values.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if values[mid].0 < offset { lo = mid + 1 }
            else { hi = mid }
        }
        if lo == 0 { return first.1 }
        if lo == values.count { return values.last?.1 }
        let a = values[lo - 1], b = values[lo]
        return mix(a.1, b.1, (offset - a.0) / (b.0 - a.0))
    }

    static func write(_ gradient: Gradient, count: Int) -> [Double] {
        guard let last = gradient.stops.last else { return [] }
        let stops = gradient.stops + Array(repeating: last, count: max(0, count - gradient.stops.count))
        return stops.flatMap { [$0.offset] + lottieRGB($0.color) } + stops.flatMap { [$0.offset, $0.color.alpha] }
    }
}
