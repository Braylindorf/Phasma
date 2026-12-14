import Foundation
import PhasmaCore

struct LottiePropertyReader {
    let clock: LottieClock
    let warn: LottieWarning

    func read(_ raw: Any?, default fallback: AnimatedProperty, decode: ((Any) -> PropertyValue?)? = nil) -> AnimatedProperty {
        guard let raw else { return fallback }
        guard let object = raw as? LottieObject else {
            warn("A property has an invalid value.")
            return fallback
        }
        var result = fallback
        if let expression = object.string("x"), !expression.isEmpty { result.expression = ExpressionSource(expression) }
        if object["sid"] != nil { warn("A property uses an animation slot whose override was left out.") }
        if object.flag("s"), fallback.kind == .vec2 || fallback.kind == .vec3 {
            return splitPosition(object, fallback: result)
        }

        func value(_ raw: Any?) -> PropertyValue? {
            guard let raw else { return nil }
            return (decode ?? { Self.decode($0, kind: fallback.kind) })(raw)
        }
        if !object.flag("a"), (object["k"] as? [LottieObject])?.first?["t"] == nil {
            if let base = value(object["k"]) { result.base = base }
            else { warn("A property has an invalid constant value.") }
            return result
        }
        let records = object.objects("k")
        var keys: [Keyframe] = []
        var segments: [LottieObject] = []
        var previousEnd: PropertyValue?
        for record in records {
            defer { previousEnd = value(record["e"]) }
            guard let frame = record.number("t"), let time = clock.time(frame),
                  let sample = value(record["s"]) ?? (record["s"] == nil ? previousEnd : nil) else {
                warn("An invalid keyframe was left out.")
                continue
            }
            if let previousEnd, previousEnd != sample, segments.last?.flag("h") != true {
                warn("A keyframe has a discontinuous segment end that was left out.")
            }
            let key = Keyframe(time: time, value: sample)
            if let last = keys.last, last.time >= time {
                warn("Duplicate or out-of-order keyframes were reduced to one ordered sequence.")
                if last.time == time {
                    keys[keys.count - 1] = key
                    segments[segments.count - 1] = record
                }
                continue
            }
            keys.append(key)
            segments.append(record)
        }
        guard let first = keys.first else {
            warn("An animated property has no usable keyframes.")
            return result
        }
        let vector = result.kind == .vec2 || result.kind == .vec3
        let hasTangents = segments.contains { $0["to"] != nil || $0["ti"] != nil }
        let independent = (vector || result.kind == .color) && segments.contains { record in
            ["i", "o"].contains { key in
                guard let handle = record.object(key) else { return false }
                return ["x", "y"].contains { component in
                    guard let values = lottieNumbers(handle[component]), let first = values.first else { return false }
                    return values.prefix(fallback.kind.dimensions).dropFirst().contains { $0 != first }
                }
            }
        }
        result.isSpatial = vector && (hasTangents || (fallback.isSpatial && !independent))
        if hasTangents && independent { warn("A motion path has different easing on its axes and uses its first axis.") }

        for index in keys.indices {
            let segment = segments[index]
            if segment.flag("h") { keys[index].interpolationOut = .hold }
            guard index + 1 < keys.count, !segment.flag("h"), result.kind.interpolates else { continue }
            if result.isSpatial {
                keys[index].spatialOut = lottieVector(segment["to"])
                keys[index + 1].spatialIn = lottieVector(segment["ti"])
                if result.kind == .vec2 {
                    keys[index].spatialOut?.z = 0
                    keys[index + 1].spatialIn?.z = 0
                }
            }
            let deltas = lottieDeltas(keys[index], keys[index + 1], spatial: result.isSpatial)
            let out = deltas.indices.map { LottieHandle.read(segment.object("o"), axis: $0, fallback: .init(x: 0, y: 0)) }
            let into = deltas.indices.map { LottieHandle.read(segment.object("i"), axis: $0, fallback: .init(x: 1, y: 1)) }
            if result.kind == .color, independent {
                warn("A color has multiple easing curves and uses its first curve.")
            }
                        guard !out.allSatisfy({ $0 == LottieHandle(x: 0, y: 0) })
                    || !into.allSatisfy({ $0 == LottieHandle(x: 1, y: 1) }) else { continue }
            let span = (keys[index + 1].time - keys[index].time).seconds
            let linearOut = out.allSatisfy { $0.x == 1.0 / 6 && $0.x == $0.y }
            let linearIn = into.allSatisfy { $0.x == 1 - 1.0 / 6 && $0.x == $0.y }
            // When both handles are the default straight controls, retain the authored Bézier handles.
            if !linearOut || linearIn {
                keys[index].interpolationOut = .bezier
                keys[index].easeOut = zip(out, deltas).map { $0.ease(span: span, delta: $1, incoming: false, warn: warn) }
            }
            if !linearIn || linearOut {
                keys[index + 1].interpolationIn = .bezier
                keys[index + 1].easeIn = zip(into, deltas).map { $0.ease(span: span, delta: $1, incoming: true, warn: warn) }
            }
        }
        result.base = first.value
        result.keyframes = keys
        return result
    }

    static func decode(_ raw: Any, kind: ValueKind) -> PropertyValue? {
        switch kind {
        case .number: return lottieNumbers(raw)?.first.map(PropertyValue.number)
        case .bool:
            if let value = lottieNumbers(raw)?.first { return .bool(value != 0) }
            return (raw as? Bool).map(PropertyValue.bool)
        case .choice: return lottieNumbers(raw)?.first.flatMap(Int.init(exactly:)).map(PropertyValue.choice)
        case .vec2: return lottieVector(raw).map { .vec2(Vec2($0.x, $0.y)) }
        case .vec3: return lottieVector(raw).map(PropertyValue.vec3)
        case .color: return lottieColor(raw).map(PropertyValue.color)
        case .path: return path(raw).map(PropertyValue.path)
        default: return nil
        }
    }

    static func path(_ raw: Any) -> BezierPath? {
        guard let path = (raw as? LottieObject) ?? (raw as? [LottieObject])?.first,
              let points = path["v"] as? [Any], let incoming = path["i"] as? [Any], let outgoing = path["o"] as? [Any],
              points.count == incoming.count, points.count == outgoing.count else { return nil }
        var vertices: [PathVertex] = []
        for index in points.indices {
            guard let point = lottieVector(points[index]), let into = lottieVector(incoming[index]),
                  let out = lottieVector(outgoing[index]) else { return nil }
            vertices.append(PathVertex(Vec2(point.x, point.y), inTangent: Vec2(into.x, into.y), outTangent: Vec2(out.x, out.y)))
        }
        return vertices.isEmpty ? .empty : BezierPath(vertices: vertices, isClosed: path.flag("c"))
    }
}

struct LottiePropertyWriter {
    let clock: LottieClock
    let warn: LottieWarning

    func write(_ property: AnimatedProperty, encode: ((PropertyValue) -> Any)? = nil) -> LottieObject {
        let encode = encode ?? encoded
        var object: LottieObject = ["a": property.isAnimated ? 1 : 0]
        if let expression = property.expression {
            if expression.isEnabled {
                object["x"] = expression.text
                warn("An expression was exported and may require a player with expression support.")
            } else {
                warn("A disabled expression was left out.")
            }
        }
        guard property.isAnimated else { object["k"] = encode(property.base); return object }
        let keys = property.keyframes
        if keys.contains(where: { $0.isAutoBezier || $0.isRoving }) {
            warn("Auto Bézier and roving keyframes were exported with their current handles and times.")
        }
        object["k"] = keys.indices.map { index -> LottieObject in
            let key = keys[index]
            let value = encode(key.value)
            var record: LottieObject = ["t": clock.frame(key.time), "s": (value as? [Any]) ?? [value]]
            if key.interpolationOut == .hold || !property.kind.interpolates {
                record["h"] = 1
                return record
            }
            guard index + 1 < keys.count else { return record }
            let next = keys[index + 1], span = (next.time - key.time).seconds
            let deltas = lottieDeltas(key, next, spatial: property.isSpatial)
            let linear = key.interpolationOut != .bezier && next.interpolationIn != .bezier
            func handles(_ eases: [TemporalEase], bezier: Bool, incoming: Bool) -> LottieObject {
                var x: [Double] = [], y: [Double] = []
                for (axis, delta) in deltas.enumerated() {
                    let ease = bezier && !eases.isEmpty ? eases[min(axis, eases.count - 1)] : nil
                    let influence = ease?.influence ?? (linear ? 0 : 1.0 / 6)
                    var fraction = influence
                    if let ease, delta != 0 {
                        fraction = (ease.speed * influence) * span / delta
                        if !fraction.isFinite {
                            warn("An easing handle was too large to export.")
                            fraction = influence
                        }
                    } else if let ease, delta == 0, ease.speed * influence != 0 {
                        warn("An easing curve that changes value between equal keyframes was flattened.")
                    }
                    x.append(incoming ? 1 - influence : influence)
                    y.append(incoming ? 1 - fraction : fraction)
                }
                return ["x": x, "y": y]
            }
            record["o"] = handles(key.easeOut, bezier: key.interpolationOut == .bezier, incoming: false)
            record["i"] = handles(next.easeIn, bezier: next.interpolationIn == .bezier, incoming: true)
            if property.isSpatial {
                if let tangent = key.spatialOut { record["to"] = vector(tangent, kind: property.kind) }
                if let tangent = next.spatialIn { record["ti"] = vector(tangent, kind: property.kind) }
                // Some players require both tangents to use the motion path.
                if record["to"] != nil || record["ti"] != nil {
                    if record["to"] == nil { record["to"] = vector(.zero, kind: property.kind) }
                    if record["ti"] == nil { record["ti"] = vector(.zero, kind: property.kind) }
                }
            }
            return record
        }
        return object
    }

    private func vector(_ value: Vec3, kind: ValueKind) -> [Double] {
        kind == .vec2 ? [value.x, value.y] : [value.x, value.y, value.z]
    }

    private func encoded(_ value: PropertyValue) -> Any {
        switch value {
        case .number(let number): return number
        case .vec2(let v): return [v.x, v.y]
        case .vec3(let v): return [v.x, v.y, v.z]
        case .color(let color): return lottieRGB(color) + [color.alpha]
        case .choice(let index): return index
        case .bool(let flag): return flag ? 1 : 0
        case .path(let path):
            if path.contours.count > 1 { warn("Only the first contour of a path could be exported.") }
            let vertices = path.contours.first?.vertices ?? []
            return ["v": vertices.map { [$0.point.x, $0.point.y] },
                    "i": vertices.map { [$0.inTangent.x, $0.inTangent.y] },
                    "o": vertices.map { [$0.outTangent.x, $0.outTangent.y] },
                    "c": path.contours.first?.isClosed ?? false] as LottieObject
        default:
            warn("A property value could not be exported.")
            return 0
        }
    }
}
