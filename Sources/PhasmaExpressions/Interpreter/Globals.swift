import Foundation
import PhasmaCore

let globalFunctions: Set<String> = [
    "comp", "linear", "ease", "easeIn", "easeOut", "seedRandom", "random", "gaussRandom", "noise",
    "timeToFrames", "framesToTime", "timeToTimecode", "timeToCurrentFormat", "timeToNTSCTimecode",
    "timeToFeetAndFrames", "degreesToRadians", "radiansToDegrees", "rgbToHsl", "hslToRgb", "hexToRgb",
    "add", "sub", "mul", "div", "length", "normalize", "dot", "cross", "clamp", "lookAt",
    "parseInt", "parseFloat", "isNaN", "isFinite", "Error", "RegExp", "layer"
]

let globals = knownGlobals.sorted()

let knownGlobals = globalFunctions.union(Runtime.propertyMethods).union(Runtime.layerMethods)
    .union(Runtime.transformNames).union([
        "time", "value", "thisComp", "thisLayer", "thisProperty", "colorDepth", "index", "transform", "parent",
        "hasParent", "marker", "name", "inPoint", "outPoint", "startTime", "width", "height", "text", "sourceText",
        "velocity", "speed", "numKeys", "propertyIndex", "Math", "Number", "String", "Array", "Boolean", "Object",
        "undefined", "NaN", "Infinity"
    ])

extension Runtime {
    func global(_ name: String) throws -> JSValue? {
        switch name {
        case "time": return .number(context.time)
        case "value": return try fromProperty(context.value, at: context.address)
        case "undefined": return .undefined
        case "NaN": return .number(.nan)
        case "Infinity": return .number(.infinity)
        case "Math", "Number", "String", "Array", "Boolean", "Object": return .namespace(name)
        case "thisComp":
            guard let comp = try currentComp() else { throw error("The current composition could not be found.") }
            return .composition(comp)
        case "thisLayer":
            guard let layer = try currentLayer() else { throw error("The current layer could not be found.") }
            return .layer(layer)
        case "thisProperty": return .property(ownProperty)
        case "colorDepth":
            let depth = try hostOperation { metadata?.expressionColorDepth } ?? 32
            return .number(Double(depth))
        case "numKeys", "velocity", "speed", "propertyIndex":
            return try hostMember(.property(ownProperty), name)
        default:
            if globalFunctions.contains(name) { return .builtin(.global(name)) }
            if Self.propertyMethods.contains(name) { return .builtin(.property(ownProperty, name)) }
            if Self.transformNames.contains(name) {
                let path = PropertyPath(["transform", name == "zRotation" ? "rotation" : name])
                if path == context.address.path { return .property(ownProperty) }
            }
            if name == "sourceText", context.address.path == .sourceText { return .property(ownProperty) }
            let layerAttributes = ["index", "transform", "parent", "hasParent", "marker", "name", "inPoint", "outPoint",
                                   "startTime", "width", "height", "text", "sourceText"]
            if layerAttributes.contains(name) || Self.transformNames.contains(name) || Self.layerMethods.contains(name) {
                guard let layer = try currentLayer() else { throw error("The current layer could not be found.") }
                return try hostMember(.layer(layer), name)
            }
            return nil
        }
    }

    func invoke(_ callable: Callable, _ args: [JSValue]) throws -> JSValue {
        switch callable {
        case .global(let name): return try globalCall(name, args)
        case .math(let name): return try mathCall(name, args)
        case .staticMethod(let type, let method): return try staticCall(type, method: method, args)
        case .property(let proxy, let method): return try propertyCall(proxy, method, args)
        case .composition(let comp, let method): return try compCall(comp, method, args)
        case .layer(let layer, let method): return try layerCall(layer, method, args)
        case .marker(let layer, let composition, let method):
            let markers = try hostOperation { host.markers(of: layer, in: composition) }
            return try keyCall(markers, method, args.at(0), markers: true)
        case .regex(let regex, let method): return try regexCall(regex, method, args)
        case .style(let document, let method): return try styleCall(document, method, args)
        case .array(let id, let name): return try arrayCall(id, name, args)
        case .string(let value, let name): return try stringCall(value, name, args)
        case .number(let value, let name): return try numberCall(value, name, args)
        }
    }

    private func globalCall(_ name: String, _ args: [JSValue]) throws -> JSValue {
        switch name {
        case "RegExp": return try makeRegex(args)
        case "comp":
            let name = try string(args.at(0))
            guard let comp = try hostOperation({ host.composition(named: name) }) else {
                throw error("The composition “\(name)” could not be found.")
            }
            return .composition(comp)
        case "layer":
            guard let composition = try currentComp() else { throw error("The current composition could not be found.") }
            return try compCall(composition, "layer", args)
        case "linear", "ease", "easeIn", "easeOut": return try interpolateValues(name, args)
        case "seedRandom", "random", "gaussRandom", "noise": return try randomCall(name, args)
        case "timeToFrames", "framesToTime", "timeToTimecode", "timeToCurrentFormat", "timeToNTSCTimecode", "timeToFeetAndFrames":
            return try timeCall(name, args)
        case "degreesToRadians": return .number(try number(args.at(0)) * (.pi / 180))
        case "radiansToDegrees": return .number(try number(args.at(0)) * (180 / .pi))
        case "rgbToHsl", "hslToRgb", "hexToRgb": return try colorCall(name, args)
        case "add": return try vectorBinary("+", read(args.at(0)), read(args.at(1)))
        case "sub": return try vectorBinary("-", read(args.at(0)), read(args.at(1)))
        case "mul": return try vectorBinary("*", read(args.at(0)), read(args.at(1)))
        case "div": return try vectorBinary("/", read(args.at(0)), read(args.at(1)))
        case "clamp", "normalize", "dot", "cross", "length", "lookAt": return try vectorCall(name, args)
        case "parseInt": return .number(try parseInteger(args))
        case "parseFloat": return .number(try parseFloat(args.at(0)))
        case "isNaN": return .bool(try number(args.at(0)).isNaN)
        case "isFinite": return .bool(try number(args.at(0)).isFinite)
        case "Error":
            let message = args.isUndefined(0) ? "" : try string(args[0])
            return try object([("name", .string("Error")), ("message", .string(message))])
        default: throw error("The function “\(name)” is unsupported.")
        }
    }

    private func interpolateValues(_ name: String, _ args: [JSValue]) throws -> JSValue {
        guard args.count == 3 || args.count == 5 else {
            throw error("\(name) needs three or five arguments.")
        }
        let t = try number(args[0])
        let minTime = args.count == 5 ? try number(args[1]) : 0
        let maxTime = args.count == 5 ? try number(args[2]) : 1
        let a = try read(args[args.count - 2])
        let b = try read(args[args.count - 1])
        if t <= minTime { return a }
        if t >= maxTime { return b }
        let fraction = (t - minTime) / (maxTime - minTime)
        let f: Double
        switch name {
        case "ease": f = fraction * fraction * (3 - 2 * fraction)
        case "easeIn": f = fraction * fraction
        case "easeOut": f = fraction * (2 - fraction)
        default: f = fraction
        }
        return try vectorBinary("+", a, vectorBinary("*", vectorBinary("-", b, a), .number(f)))
    }

    private func vectorCall(_ name: String, _ args: [JSValue]) throws -> JSValue {
        let first = try read(args.at(0))
        let second = try read(args.at(1))
        let a = try components(first)
        switch name {
        case "length":
            if args.count < 2 { return .number(a.reduce(0) { hypot($0, $1) }) }
            let delta = try components(vectorBinary("-", first, second))
            return .number(delta.reduce(0) { hypot($0, $1) })
        case "normalize":
            let magnitude = a.reduce(0) { hypot($0, $1) }
            if magnitude == 0 { return first }
            return try vectorBinary("/", first, .number(magnitude))
        case "clamp":
            let b = try components(second)
            let third = try read(args.at(2))
            let c = try components(third)
            func clamp(_ x: Double, _ y: Double, _ z: Double) -> Double {
                if x.isNaN || y.isNaN || z.isNaN { return .nan }
                return min(max(x, min(y, z)), max(y, z))
            }
            if !isArray(first), !isArray(second), !isArray(third) { return .number(clamp(a[0], b[0], c[0])) }
            let count = max(isArray(first) ? a.count : 0, isArray(second) ? b.count : 0, isArray(third) ? c.count : 0)
            try charge(count)
            func channel(_ value: JSValue, _ values: [Double], _ i: Int) -> Double {
                isArray(value) ? (i < values.count ? values[i] : 0) : values[0]
            }
            return try numericArray((0..<count).map { i in
                clamp(channel(first, a, i), channel(second, b, i), channel(third, c, i))
            })
        case "dot":
            let b = try components(second)
            return .number(zip(a, b).reduce(0) { $0 + $1.0 * $1.1 })
        default:
            let b = try components(second)
            guard (2...3).contains(a.count), (2...3).contains(b.count) else {
                throw error("\(name) needs two 2D or 3D vectors.")
            }
            let x = Vec3(a[0], a[1], a.count == 3 ? a[2] : 0)
            let y = Vec3(b[0], b[1], b.count == 3 ? b[2] : 0)
            if name == "cross" {
                return try numericArray([x.y * y.z - x.z * y.y, x.z * y.x - x.x * y.z, x.x * y.y - x.y * y.x])
            }
            let d = y - x
            if d == .zero { return try numericArray([0, 0, 0]) }
            // Phasma applies Ry first, then Rx, for [pitch, yaw, 0] applied to the z axis.
            let pitch = atan2(-d.y, d.z)
            let yaw = atan2(d.x, hypot(d.y, d.z))
            return try numericArray([pitch * (180 / .pi), yaw * (180 / .pi), 0])
        }
    }

    private func parseInteger(_ args: [JSValue]) throws -> Double {
        var text = try string(args.at(0)).trimmingCharacters(in: .whitespacesAndNewlines)[...]
        try charge(1 + text.utf8.count / 16)
        let negative = text.first == "-"
        if negative || text.first == "+" { text = text.dropFirst() }
        let base = try Int(int32(args.at(1)))
        guard base == 0 || (2...36).contains(base) else { return .nan }
        let isHex = text.hasPrefix("0x") || text.hasPrefix("0X")
        if isHex, base == 0 || base == 16 { text = text.dropFirst(2) }
        let radix = base == 0 ? (isHex ? 16 : 10) : base
        let number = parseDigits(text, radix: radix, prefix: true)
        return negative ? -number : number
    }

    private func parseFloat(_ value: JSValue) throws -> Double {
        let text = try string(value).trimmingCharacters(in: .whitespacesAndNewlines)
        try charge(1 + text.utf8.count / 16)
        let bytes = Array(text.utf8)
        let signed = bytes.first == 43 || bytes.first == 45
        let start = signed ? 1 : 0
        if bytes.dropFirst(start).starts(with: "Infinity".utf8) {
            return bytes.first == 45 ? -.infinity : .infinity
        }
        func digits(from offset: Int) -> Int {
            var index = offset
            while index < bytes.count, (48...57).contains(bytes[index]) { index += 1 }
            return index
        }
        var end = digits(from: start)
        let wholeDigits = end - start
        if end < bytes.count, bytes[end] == 46 { end = digits(from: end + 1) }
        guard wholeDigits > 0 || end > start + 1 else { return .nan }
        if end < bytes.count, bytes[end] == 101 || end < bytes.count && bytes[end] == 69 {
            var offset = end + 1
            if offset < bytes.count, bytes[offset] == 43 || offset < bytes.count && bytes[offset] == 45 { offset += 1 }
            let exponentEnd = digits(from: offset)
            if exponentEnd > offset { end = exponentEnd }
        }
        return Double(String(decoding: bytes.prefix(end), as: UTF8.self)) ?? .nan
    }
}
