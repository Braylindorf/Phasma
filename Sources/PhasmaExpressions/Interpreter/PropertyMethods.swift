import Foundation
import PhasmaCore

extension Runtime {
    func propertyCall(_ proxy: PropertyProxy, _ method: String, _ args: [JSValue]) throws -> JSValue {
        switch method {
        case "valueAtTime":
            return try propertyValue(proxy, time: finiteArgument(args, 0))
        case "velocityAtTime", "speedAtTime":
            return try propertyVelocity(proxy, time: finiteArgument(args, 0), speed: method == "speedAtTime")
        case "key", "nearestKey":
            let address = try resolve(proxy)
            return try keyCall(hostOperation { host.keys(of: address) }, method, args.at(0))
        case "propertyGroup":
            let n = try finiteArgument(args, 0, fallback: 1)
            guard let levels = Int(exactly: n), (0...proxy.steps.count).contains(levels) else {
                throw error("The property group level is out of range.")
            }
            if levels == 0 { return .property(proxy) }
            let layer = try proxy.layer ?? currentLayer()
            if levels == proxy.steps.count, let layer { return .layer(layer) }
            return .property(.init(layer: layer, steps: Array(proxy.steps.dropLast(levels))))
        case "content":
            return try proxyMember(proxy, stepName(args.at(0)))
        case "wiggle", "temporalWiggle":
            return try wiggle(proxy, args, temporal: method == "temporalWiggle")
        case "smooth":
            return try smooth(proxy, args)
        default:
            return try loopProperty(proxy, method, args)
        }
    }

    private func smooth(_ proxy: PropertyProxy, _ args: [JSValue]) throws -> JSValue {
        let width = try finiteArgument(args, 0, fallback: 0.2)
        let count = try finiteArgument(args, 1, fallback: 5).rounded(.towardZero)
        let time = try finiteArgument(args, 2, fallback: context.time)
        guard width >= 0, count >= 1 else { throw error("Smooth needs a nonnegative width and at least one sample.") }
        guard count <= 1_024 else { try limit("Smooth exceeded the sample limit.") }
        if width == 0 || count == 1 { return try propertyValue(proxy, time: time, forcePreExpression: true) }
        var sum: JSValue?
        for i in 0..<Int(count) {
            try charge()
            let position = Double(i) / (count - 1) - 0.5
            let value = try propertyValue(proxy, time: time + width * position, forcePreExpression: true)
            if let accumulated = sum { sum = try vectorBinary("+", accumulated, value) }
            else { sum = value }
        }
        return try vectorBinary("/", sum ?? .undefined, .number(count))
    }

    private func loopProperty(_ proxy: PropertyProxy, _ method: String, _ args: [JSValue]) throws -> JSValue {
        let incoming = method == "loopIn" || method == "loopInDuration"
        let byDuration = method.hasSuffix("Duration")
        let type = args.isUndefined(0) ? "cycle" : try string(args[0]).lowercased()
        guard ["cycle", "pingpong", "offset", "continue"].contains(type) else {
            throw error("The loop type “\(type)” is unsupported.")
        }
        let address = try resolve(proxy)
        let keys = try hostOperation { host.keys(of: address) }
        guard let first = keys.first, let last = keys.last, keys.count >= 2 else {
            return try propertyValue(proxy, time: context.time, forcePreExpression: true)
        }
        let t = context.time
        guard t.isFinite else { throw error("The loop time must be finite.") }
        if incoming ? t >= first.time : t <= last.time {
            return try propertyValue(proxy, time: t, forcePreExpression: true)
        }
        if type == "continue" {
            let anchor = incoming ? first : last
            let slope = try propertyVelocity(proxy, time: anchor.time, speed: false)
            return try vectorBinary("+", fromProperty(anchor.value), vectorBinary("*", slope, .number(t - anchor.time)))
        }
        let amount = try finiteArgument(args, 1, fallback: 0)
        guard amount >= 0 else { throw error("A loop duration or keyframe count cannot be negative.") }
        let start: Double
        let end: Double
        if byDuration {
            let layer = try proxy.layer ?? currentLayer()
            start = incoming ? first.time : (amount == 0 ? layer?.inPoint ?? first.time : last.time - amount)
            end = incoming ? (amount == 0 ? layer?.outPoint ?? last.time : first.time + amount) : last.time
        } else {
            let segments = amount == 0 ? keys.count - 1 : integer(amount, lower: 0, upper: keys.count - 1)
            start = incoming ? first.time : keys[keys.count - 1 - segments].time
            end = incoming ? keys[segments].time : last.time
        }
        let span = end - start
        guard span > 0, span.isFinite else {
            return try propertyValue(proxy, time: t, forcePreExpression: true)
        }
        let distance = t - start
        let cycle = floor(distance / span)
        var fraction = distance.truncatingRemainder(dividingBy: span)
        if fraction < 0 { fraction += span }
        let repeated = type == "pingpong" && cycle.truncatingRemainder(dividingBy: 2) != 0
            ? end - fraction : start + fraction
        let value = try propertyValue(proxy, time: repeated, forcePreExpression: true)
        if type == "offset" {
            let low = try propertyValue(proxy, time: start, forcePreExpression: true)
            let high = try propertyValue(proxy, time: end, forcePreExpression: true)
            let shift = try vectorBinary("*", vectorBinary("-", high, low), .number(cycle))
            return try vectorBinary("+", value, shift)
        }
        return value
    }
}
