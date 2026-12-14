import PhasmaCore

extension LottiePropertyReader {
    func separatedPosition(_ object: LottieObject, dimensions: Int, defaults: [Double] = [0, 0, 0]) -> SeparatedPosition {
        if object["sid"] != nil { warn("A property uses an animation slot whose override was left out.") }
        func axis(_ index: Int, _ key: String) -> AnimatedProperty {
            let fallback = defaults.indices.contains(index) ? defaults[index] : 0
            guard index < dimensions else { return .number(fallback) }
            return read(object[key] ?? object["p" + key], default: .number(fallback))
        }
        return SeparatedPosition(x: axis(0, "x"), y: axis(1, "y"), z: axis(2, "z"))
    }

    func splitPosition(_ object: LottieObject, fallback: AnimatedProperty) -> AnimatedProperty {
        let dimensions = fallback.kind.dimensions
        let defaults = fallback.base.components ?? [0, 0, 0]
        let axes = ["x", "y", "z"].prefix(dimensions).enumerated().map { index, key in
            read(object[key] ?? object["p" + key], default: .number(defaults[index]))
        }
        if axes.contains(where: { $0.expression != nil }) {
            warn("Expressions on separated position axes were left out.")
        }
        func packed(_ values: [Double]) -> PropertyValue {
            dimensions == 2 ? .vec2(Vec2(values[0], values[1])) : .vec3(Vec3(values[0], values[1], values[2]))
        }
        var times = Set(axes.flatMap { $0.keyframes.map(\.time) })
        for axis in axes {
            for (first, next) in zip(axis.keyframes, axis.keyframes.dropFirst())
                where first.interpolationOut == .hold && first.value != next.value {
                let justBefore = MediaTime(ticks: next.time.ticks - 1)
                if justBefore > first.time,
                   axes.contains(where: { other in
                       other.value(at: first.time) != other.value(at: justBefore)
                   }) {
                    times.insert(justBefore)
                }
            }
        }
        var keys = times.sorted().map { time in
            Keyframe(time: time, value: packed(axes.map { $0.value(at: time).number ?? 0 }))
        }
        for index in keys.indices.dropLast() {
            let start = keys[index].time, end = keys[index + 1].time
            let curves = axes.map { Self.axisEases($0, from: start, to: end) }
            if end.ticks - start.ticks == 1 || (curves.contains { $0.hold } && curves.allSatisfy { $0.hold || !$0.changes }) {
                keys[index].interpolationOut = .hold
            } else if curves.contains(where: { $0.ease != nil }) {
                let span = (end - start).seconds
                let outgoing = keys[index].value.components ?? defaults
                let incoming = keys[index + 1].value.components ?? defaults
                let eases = curves.enumerated().map { axis, curve in
                    let linear = TemporalEase(influence: 1.0 / 6, speed: (incoming[axis] - outgoing[axis]) / span)
                    return curve.ease ?? (linear, linear)
                }
                keys[index].interpolationOut = .bezier
                keys[index + 1].interpolationIn = .bezier
                keys[index].easeOut = eases.map { $0.0 }
                keys[index + 1].easeIn = eases.map { $0.1 }
            }
        }
        return AnimatedProperty(keys.first?.value ?? packed(axes.map { $0.base.number ?? 0 }),
                                keyframes: keys, expression: fallback.expression, isSpatial: false)
    }

    private static func axisEases(_ axis: AnimatedProperty, from start: MediaTime, to end: MediaTime)
        -> (ease: (TemporalEase, TemporalEase)?, hold: Bool, changes: Bool) {
        guard let next = axis.index(atOrAfter: end), next > 0 else { return (nil, false, false) }
        let a = axis.keyframes[next - 1], b = axis.keyframes[next]
        guard start >= a.time else { return (nil, false, false) }
        if a.interpolationOut == .hold { return (nil, end == b.time, false) }
        guard a.interpolationOut == .bezier || b.interpolationIn == .bezier else { return (nil, false, a.value != b.value) }
        let duration = (b.time - a.time).seconds
        let delta = (b.value.number ?? 0) - (a.value.number ?? 0)
        let linear = TemporalEase(speed: delta / duration)
        let out = (a.interpolationOut == .bezier ? a.easeOut.first : nil) ?? linear
        let into = (b.interpolationIn == .bezier ? b.easeIn.first : nil) ?? linear
        if a.time == start, b.time == end { return ((out, into), false, true) }
        let x = CubicAxis(first: out.influence, second: 1 - into.influence, end: 1)
        let y = CubicAxis(first: out.influence * out.speed * duration,
                          second: delta - into.influence * into.speed * duration, end: delta)
        let p = x.parameter((start - a.time).seconds / duration)
        let q = x.parameter((end - a.time).seconds / duration)
        let span = (end - start).seconds
        func ease(at parameter: Double) -> TemporalEase {
            let width = max(0, x.derivative(parameter) * (q - p) / 3)
            let influence = min(1, width * duration / span)
            let speed = width > 0 ? y.derivative(parameter) * (q - p) / (3 * influence * span) : 0
            return TemporalEase(influence: influence, speed: speed.isFinite ? speed : 0)
        }
        return ((ease(at: p), ease(at: q)), false, true)
    }
}

private struct CubicAxis {
    let first: Double
    let second: Double
    let end: Double

    func value(_ t: Double) -> Double {
        let u = 1 - t
        return 3 * u * t * (u * first + t * second) + t * t * t * end
    }

    func derivative(_ t: Double) -> Double {
        let u = 1 - t
        return 3 * (u * u * first + 2 * u * t * (second - first) + t * t * (end - second))
    }

    func parameter(_ value: Double) -> Double {
        if value <= 0 { return 0 }
        if value >= 1 { return 1 }
        var low = 0.0, high = 1.0
        for _ in 0..<52 {
            let middle = (low + high) / 2
            if self.value(middle) < value { low = middle }
            else { high = middle }
        }
        return (low + high) / 2
    }
}

extension LottiePropertyWriter {
    func layerPosition(_ transform: LayerTransform, is3D: Bool) -> LottieObject {
        guard let separated = transform.separatedPosition else { return position(transform.position) }
        var object: LottieObject = ["s": true, "x": write(separated.x), "y": write(separated.y)]
        if is3D { object["z"] = write(separated.z) }
        return object
    }

    func position(_ property: AnimatedProperty) -> LottieObject {
        guard !property.isSpatial, property.expression == nil,
              property.kind == .vec2 || property.kind == .vec3 else { return write(property) }
        var object: LottieObject = ["s": true]
        for (axis, name) in ["x", "y", "z"].prefix(property.kind.dimensions).enumerated() {
            func scalar(_ value: PropertyValue) -> PropertyValue { .number(value.components?[axis] ?? 0) }
            let keys = property.keyframes.map { vector -> Keyframe in
                var key = vector
                key.value = scalar(vector.value)
                key.easeIn = [vector.easeIn[min(axis, vector.easeIn.count - 1)]]
                key.easeOut = [vector.easeOut[min(axis, vector.easeOut.count - 1)]]
                return key
            }
            object[name] = write(AnimatedProperty(scalar(property.base), keyframes: keys))
        }
        return object
    }
}
