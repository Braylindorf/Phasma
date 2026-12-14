// OWNER: lead (contract). Separate Dimensions for a layer's Position (After Effects' command): reading
// and writing Position whichever way it is stored, and converting between the two. The signatures and
// documented meaning are fixed; the conversion internals may be made more exact.
import Foundation
import simd

extension LayerTransform {
    /// True when Position is stored as X, Y (and Z) number properties (`separatedPosition`).
    public var isPositionSeparated: Bool { separatedPosition != nil }

    /// The keyframed Position at `time` (layer time), joined or separated, ignoring expressions.
    /// `.vec2` or `.vec3`, the same kind as `position.base`.
    public func positionValue(at time: MediaTime) -> PropertyValue {
        guard let separated = separatedPosition else { return position.value(at: time) }
        let x = separated.x.value(at: time).number ?? 0, y = separated.y.value(at: time).number ?? 0
        if case .vec3 = position.base { return .vec3(Vec3(x, y, separated.z.value(at: time).number ?? 0)) }
        return .vec2(Vec2(x, y))
    }

    /// Sets Position at `time` the way `AnimatedProperty.setValue(_:at:)` does (the constant value of
    /// a property that isn't animated, else a keyframe there). Separated, only the dimensions whose
    /// value actually changes are written, so a horizontal move leaves Y's keyframes as they were.
    public mutating func setPositionValue(_ value: PropertyValue, at time: MediaTime) {
        guard var separated = separatedPosition else { position.setValue(value, at: time); return }
        guard let components = value.components else { return }
        let count = min(components.count, position.base.kind == .vec3 ? 3 : 2)
        for d in 0..<count {
            let current = separated[d].value(at: time).number ?? 0
            guard components[d].isFinite, abs(current - components[d]) > 1e-9 else { continue }
            separated[d].setValue(.number(components[d]), at: time)
        }
        separatedPosition = separated
    }

    /// Moves Position's whole animation (the constant value and every keyframe) by `delta`.
    public mutating func translatePosition(by delta: Vec3) {
        guard var separated = separatedPosition else { position.translate(by: delta); return }
        for (d, amount) in [delta.x, delta.y, delta.z].enumerated() where amount != 0 {
            separated[d].offsetNumbers(by: amount)
        }
        separatedPosition = separated
    }
}

extension Layer {
    /// True when Position is separated into X, Y (and Z) properties.
    public var isPositionSeparated: Bool { transform.separatedPosition != nil }

    /// Whether this layer has a Z Position row while separated (3D layers and cameras).
    var hasZPosition: Bool { switches.is3D || source.camera != nil }

    /// The paths of Position's properties as stored now: `transform/position`, or X, Y (and Z).
    public var positionPaths: [PropertyPath] {
        guard isPositionSeparated else { return [.position] }
        return hasZPosition ? [.xPosition, .yPosition, .zPosition] : [.xPosition, .yPosition]
    }

    /// Separate Dimensions: Position becomes X, Y and (3D) Z number properties.
    ///
    /// Each dimension gets a keyframe at every Position keyframe's time with that key's value and
    /// interpolation. Where the motion path is straight between two keys, each dimension's eases are
    /// the path's influence and its speed times the path direction's component, so the motion is
    /// exactly the same; holds stay holds. Where the path curves, each dimension is fitted with
    /// Bézier eases from the motion's velocity at the keys, and keyframes are added inside the segment
    /// (at the original motion's values) until every dimension is within 0.1 px of the original motion
    /// everywhere. Throws, changing nothing, when Position has an expression.
    public mutating func separatePosition() throws {
        guard transform.separatedPosition == nil else { return }
        let position = transform.position
        if position.expression != nil {
            throw PhasmaError("Remove Position's expression before separating its dimensions.")
        }
        transform.separatedPosition = PositionDimensions.separate(position)
        transform.position.base = position.value(at: position.keyframes.first?.time ?? .zero)
        transform.position.keyframes = []
        transform.position.expression = nil
    }

    /// Joins X, Y (and Z) back into one Position property.
    ///
    /// Keyframes go at every time any dimension has one; dimensions without a key there are split
    /// exactly at that time, so the motion is kept. The result is a spatial Position with a straight
    /// motion path when every dimension shares the same key times and timing (as after separating a
    /// straight path); otherwise a non-spatial Position whose dimensions keep their own eases (each
    /// key side then has one ease per dimension). One case can't be kept exactly: a dimension that
    /// holds while another moves in the same interval eases into its next value instead of jumping.
    /// Throws, changing nothing, when a dimension has an expression.
    public mutating func joinPosition() throws {
        guard let separated = transform.separatedPosition else { return }
        let count = hasZPosition ? 3 : 2
        let names = ["X Position", "Y Position", "Z Position"]
        for d in 0..<count where separated[d].expression != nil {
            throw PhasmaError("Remove \(names[d])'s expression before joining Position's dimensions.")
        }
        let kind: ValueKind = transform.position.base.kind == .vec3 ? .vec3 : .vec2
        transform.position = PositionDimensions.join(separated, kind: kind)
        transform.separatedPosition = nil
    }
}

extension Composition {
    /// Separates (or joins) Position on every layer in `ids`, all or nothing: when any layer can't be
    /// converted, nothing changes and the first layer's reason is thrown.
    public mutating func setPositionSeparated(_ separated: Bool, of ids: Set<UUID>) throws {
        var edited = layers
        for i in edited.indices where ids.contains(edited[i].id) {
            if separated { try edited[i].separatePosition() } else { try edited[i].joinPosition() }
        }
        layers = edited
    }
}

// MARK: - Conversion internals

extension AnimatedProperty {
    /// Adds `amount` to a number property's constant value and keyframes.
    mutating func offsetNumbers(by amount: Double) {
        if case .number(let v) = base { base = .number(v + amount) }
        keyframes = keyframes.map { key in
            var key = key
            if case .number(let v) = key.value { key.value = .number(v + amount) }
            return key
        }
    }
}

enum PositionDimensions {
    /// The largest distance, in pixels, a separated curved path may stray from the original motion.
    static let tolerance = 0.1
    /// How many times a curved segment may be halved while fitting (at most 2^6 − 1 added keys).
    static let maximumDepth = 6

    private static func seconds(_ ticks: Double) -> Double { ticks / Double(MediaTime.ticksPerSecond) }

    // MARK: Separate

    /// One side of a key for one dimension.
    private struct Side {
        var interpolation: KeyInterpolation
        var ease: TemporalEase
    }

    /// A key being built for the dimensions.
    private struct Draft {
        var time: MediaTime
        var values: [Double]
        var incoming: [Side]
        var outgoing: [Side]
    }

    static func separate(_ position: AnimatedProperty) -> SeparatedPosition {
        let base = position.base.components ?? [0, 0]
        let dimensions = position.kind == .vec3 ? 3 : 2
        guard !position.keyframes.isEmpty else {
            return SeparatedPosition(x: .number(base[0]), y: .number(base.count > 1 ? base[1] : 0),
                                     z: .number(base.count > 2 ? base[2] : 0))
        }
        let keys = position.keyframes
        func values(_ key: Keyframe) -> [Double] {
            let c = key.value.components ?? []
            return (0..<dimensions).map { c.indices.contains($0) ? c[$0] : 0 }
        }
        func copySide(_ interpolation: KeyInterpolation, _ eases: [TemporalEase], _ d: Int, scale: Double = 1) -> Side {
            let ease = eases.isEmpty ? TemporalEase() : eases[min(d, eases.count - 1)]
            return Side(interpolation: interpolation, ease: TemporalEase(influence: ease.influence, speed: ease.speed * scale))
        }
        var drafts: [Draft] = []
        let first = keys[0]
        drafts.append(Draft(time: first.time, values: values(first),
                            incoming: (0..<dimensions).map { copySide(first.interpolationIn, first.easeIn, $0, scale: position.isSpatial ? 0 : 1) },
                            outgoing: []))
        for i in 1..<keys.count {
            let a = keys[i - 1], b = keys[i]
            let v0 = values(a), v1 = values(b)
            var interior: [Draft] = []
            var out: [Side], into: [Side]
            if a.interpolationOut == .hold {
                out = (0..<dimensions).map { _ in Side(interpolation: .hold, ease: TemporalEase(speed: 0)) }
                into = (0..<dimensions).map { copySide(b.interpolationIn, b.easeIn, $0, scale: 0) }
            } else if !position.isSpatial {
                out = (0..<dimensions).map { copySide(a.interpolationOut, a.easeOut, $0) }
                into = (0..<dimensions).map { copySide(b.interpolationIn, b.easeIn, $0) }
            } else if a.spatialOut == nil && b.spatialIn == nil {
                // A straight path: each dimension is the distance along it times the direction's component.
                let delta = zip(v1, v0).map { $0 - $1 }
                let length = sqrt(delta.reduce(0) { $0 + $1 * $1 })
                let direction = length > 0 ? delta.map { $0 / length } : delta.map { _ in 0 }
                out = (0..<dimensions).map { copySide(a.interpolationOut, a.easeOut, $0, scale: direction[$0]) }
                into = (0..<dimensions).map { copySide(b.interpolationIn, b.easeIn, $0, scale: direction[$0]) }
            } else {
                (out, interior, into) = fitCurved(position, from: a.time, to: b.time, dimensions: dimensions)
            }
            drafts[drafts.count - 1].outgoing = out
            drafts += interior
            drafts.append(Draft(time: b.time, values: v1, incoming: into, outgoing: []))
        }
        let last = keys[keys.count - 1]
        drafts[drafts.count - 1].outgoing = (0..<dimensions).map {
            copySide(last.interpolationOut, last.easeOut, $0, scale: position.isSpatial ? 0 : 1)
        }
        func property(_ d: Int) -> AnimatedProperty {
            guard d < dimensions else { return .number(0) }
            let keyframes = drafts.map { draft in
                Keyframe(time: draft.time, value: .number(draft.values[d]),
                         interpolationIn: draft.incoming[d].interpolation, interpolationOut: draft.outgoing[d].interpolation,
                         easeIn: [draft.incoming[d].ease], easeOut: [draft.outgoing[d].ease])
            }
            return AnimatedProperty(.number(base.indices.contains(d) ? base[d] : 0), keyframes: keyframes)
        }
        return SeparatedPosition(x: property(0), y: property(1), z: property(2))
    }

    /// Fits a curved segment of `position` between `t0` and `t1` with cubic Hermite eases per dimension
    /// (influence 1/3 on both sides, speeds from the motion's velocity), halving it where the fit strays
    /// more than `tolerance` from the original.
    private static func fitCurved(_ position: AnimatedProperty, from t0: MediaTime, to t1: MediaTime,
                                  dimensions: Int) -> (out: [Side], interior: [Draft], into: [Side]) {
        func sample(_ time: MediaTime) -> [Double] {
            let c = position.value(at: time).components ?? []
            return (0..<dimensions).map { c.indices.contains($0) ? c[$0] : 0 }
        }
        // Velocities by finite differences inside the segment (second order), so a velocity is always
        // the derivative of the very values being fitted.
        let h = MediaTime(ticks: max(1, min(MediaTime.ticksPerSecond / 100_000, (t1.ticks - t0.ticks) / 64)))
        let hSeconds = seconds(Double(h.ticks))
        func velocity(at time: MediaTime, side: Int) -> [Double] {
            // side −1: approaching from earlier (one-sided backward); +1: leaving (one-sided forward); 0: central.
            switch side {
            case 1:
                let p0 = sample(time), p1 = sample(time + h), p2 = sample(time + h + h)
                return (0..<dimensions).map { (-3 * p0[$0] + 4 * p1[$0] - p2[$0]) / (2 * hSeconds) }
            case -1:
                let p0 = sample(time), p1 = sample(time - h), p2 = sample(time - h - h)
                return (0..<dimensions).map { (3 * p0[$0] - 4 * p1[$0] + p2[$0]) / (2 * hSeconds) }
            default:
                let a = sample(time - h), b = sample(time + h)
                return (0..<dimensions).map { (b[$0] - a[$0]) / (2 * hSeconds) }
            }
        }
        func hermite(_ v0: Double, _ v1: Double, _ s0: Double, _ s1: Double, span: Double, u: Double) -> Double {
            // The documented cubic with both influences 1/3 is the cubic Hermite interpolant in time.
            let u2 = u * u, u3 = u2 * u
            return (2 * u3 - 3 * u2 + 1) * v0 + (u3 - 2 * u2 + u) * span * s0
                + (-2 * u3 + 3 * u2) * v1 + (u3 - u2) * span * s1
        }
        func error(_ a: MediaTime, _ b: MediaTime, _ va: [Double], _ vb: [Double], _ sa: [Double], _ sb: [Double]) -> Double {
            let span = seconds(Double(b.ticks - a.ticks))
            var worst = 0.0
            for k in 1..<16 {
                let u = Double(k) / 16
                let t = MediaTime(ticks: a.ticks + Int64((Double(b.ticks - a.ticks) * u).rounded()))
                let uu = Double(t.ticks - a.ticks) / Double(b.ticks - a.ticks)
                let original = sample(t)
                var squared = 0.0
                for d in 0..<dimensions {
                    let fitted = hermite(va[d], vb[d], sa[d], sb[d], span: span, u: uu)
                    squared += (fitted - original[d]) * (fitted - original[d])
                }
                worst = max(worst, squared.squareRoot())
            }
            return worst
        }
        func finite(_ values: [Double]) -> [Double] { values.map { $0.isFinite ? $0 : 0 } }

        var interior: [Draft] = []
        let startSpeeds = finite(velocity(at: t0, side: 1))
        let endSpeeds = finite(velocity(at: t1, side: -1))
        // Depth-first halving in time order, so `interior` comes out sorted.
        func refine(_ a: MediaTime, _ b: MediaTime, _ va: [Double], _ vb: [Double], _ sa: [Double], _ sb: [Double], depth: Int) {
            guard depth < maximumDepth, b.ticks - a.ticks > 4 * h.ticks,
                  error(a, b, va, vb, sa, sb) > tolerance else { return }
            let middle = MediaTime(ticks: a.ticks + (b.ticks - a.ticks) / 2)
            let vm = sample(middle), sm = finite(velocity(at: middle, side: 0))
            refine(a, middle, va, vm, sa, sm, depth: depth + 1)
            let sides = (0..<dimensions).map { Side(interpolation: .bezier, ease: TemporalEase(influence: 1.0 / 3, speed: sm[$0])) }
            interior.append(Draft(time: middle, values: vm, incoming: sides, outgoing: sides))
            refine(middle, b, vm, vb, sm, sb, depth: depth + 1)
        }
        refine(t0, t1, sample(t0), sample(t1), startSpeeds, endSpeeds, depth: 0)
        let out = (0..<dimensions).map { Side(interpolation: .bezier, ease: TemporalEase(influence: 1.0 / 3, speed: startSpeeds[$0])) }
        let into = (0..<dimensions).map { Side(interpolation: .bezier, ease: TemporalEase(influence: 1.0 / 3, speed: endSpeeds[$0])) }
        return (out, interior, into)
    }

    // MARK: Join

    /// One dimension's segment between two consecutive union times, as the documented cubic.
    private struct Segment {
        var v0: Double
        var v1: Double
        /// The outgoing side at the start (nil = not Bézier: the documented 1/6, average-speed handle).
        var out: TemporalEase?
        /// The incoming side at the end (nil = not Bézier).
        var into: TemporalEase?
        var holds: Bool
        var isLinear: Bool { out == nil && into == nil && !holds }
    }

    static func join(_ separated: SeparatedPosition, kind: ValueKind) -> AnimatedProperty {
        let dimensions = kind == .vec3 ? 3 : 2
        let properties = (0..<dimensions).map { separated[$0] }
        func composite(_ values: [Double]) -> PropertyValue {
            dimensions == 3 ? .vec3(Vec3(values[0], values[1], values[2])) : .vec2(Vec2(values[0], values[1]))
        }
        let bases = properties.map { $0.base.number ?? 0 }
        let times = Array(Set(properties.flatMap { $0.keyframes.map(\.time) })).sorted()
        guard !times.isEmpty else { return AnimatedProperty(composite(bases), isSpatial: true) }

        // Every dimension's segments over the union times, split exactly where it had no key.
        let segments: [[Segment]] = properties.map { property in
            (1..<max(times.count, 1)).map { i in segment(of: property, from: times[i - 1], to: times[i]) }
        }
        let values = times.map { t in properties.map { $0.value(at: t).number ?? 0 } }
        func span(_ i: Int) -> Double { seconds(Double(times[i + 1].ticks - times[i].ticks)) }

        // Spatial with a straight path when every segment's moving dimensions share one normalised curve.
        var straight = true
        for i in 0..<(times.count - 1) where straight {
            let parts = segments.map { $0[i] }
            if parts.contains(where: \.holds) && !parts.allSatisfy(\.holds) { straight = false; break }
            if parts.allSatisfy(\.holds) { continue }
            let moving = parts.filter { abs($0.v1 - $0.v0) > 1e-12 }
            if parts.contains(where: { abs($0.v1 - $0.v0) <= 1e-12 && (($0.out?.speed ?? 0) != 0 || ($0.into?.speed ?? 0) != 0) }) {
                straight = false; break
            }
            guard let reference = moving.first else { continue }
            func normalised(_ s: Segment) -> [Double?] {
                let delta = s.v1 - s.v0
                return [s.out?.influence, s.out.map { $0.speed / delta }, s.into?.influence, s.into.map { $0.speed / delta }]
            }
            let expected = normalised(reference)
            for part in moving where !zip(normalised(part), expected).allSatisfy({ a, b in
                switch (a, b) {
                case (nil, nil): true
                case let (x?, y?): abs(x - y) <= 1e-9 * max(1, abs(y))
                default: false
                }
            }) { straight = false; break }
        }

        var keys: [Keyframe] = []
        for (i, time) in times.enumerated() {
            var key = Keyframe(time: time, value: composite(values[i]))
            // Incoming side from segment i − 1, outgoing from segment i.
            if i > 0 { (key.interpolationIn, key.easeIn) = side(segments.map { $0[i - 1] }, incoming: true, span: span(i - 1), straight: straight) }
            if i < times.count - 1 { (key.interpolationOut, key.easeOut) = side(segments.map { $0[i] }, incoming: false, span: span(i), straight: straight) }
            keys.append(key)
        }
        // The outer sides don't shape anything; keep them plain.
        keys[0].easeIn = straight ? [TemporalEase()] : Array(repeating: TemporalEase(), count: dimensions)
        keys[keys.count - 1].easeOut = keys[0].easeIn
        if keys.count == 1 { keys[0].easeOut = keys[0].easeIn }
        return AnimatedProperty(composite(bases), keyframes: keys, isSpatial: straight)
    }

    /// One key side of the joined Position from the dimensions' segments on that side.
    private static func side(_ parts: [Segment], incoming: Bool, span: Double, straight: Bool) -> (KeyInterpolation, [TemporalEase]) {
        if !incoming && parts.allSatisfy(\.holds) {
            return (.hold, straight ? [TemporalEase()] : Array(repeating: TemporalEase(), count: parts.count))
        }
        let eases = parts.map { incoming ? $0.into : $0.out }
        if straight {
            // The path's distance curve: any moving dimension's ease divided by its direction component.
            let delta = parts.map { $0.v1 - $0.v0 }
            let length = sqrt(delta.reduce(0) { $0 + $1 * $1 })
            guard let index = delta.indices.first(where: { abs(delta[$0]) > 1e-12 }) else {
                let any = eases.compactMap { $0 }.first
                return any == nil ? (.linear, [TemporalEase()]) : (.bezier, [TemporalEase(influence: any!.influence, speed: 0)])
            }
            guard let ease = eases[index] else { return (.linear, [TemporalEase()]) }
            return (.bezier, [TemporalEase(influence: ease.influence, speed: ease.speed * length / delta[index])])
        }
        if parts.allSatisfy({ (incoming ? $0.into : $0.out) == nil && !$0.holds }) {
            return (.linear, Array(repeating: TemporalEase(), count: parts.count))
        }
        // Mixed: a non-Bézier side is written as the handle the documented cubic gives it (influence
        // 1/6 at the segment's average speed), which draws the identical curve. A holding dimension
        // among moving ones can't jump in a shared Bézier side: it eases flat into its next value.
        let written = parts.enumerated().map { d, part -> TemporalEase in
            if part.holds { return TemporalEase(influence: 1.0 / 3, speed: 0) }
            if let ease = eases[d] { return ease }
            return TemporalEase(influence: 1.0 / 6, speed: (part.v1 - part.v0) / span)
        }
        return (.bezier, written)
    }

    /// `property`'s curve between `t0` and `t1`, which lie at or between its keys (split exactly when
    /// they fall inside one of its segments).
    private static func segment(of property: AnimatedProperty, from t0: MediaTime, to t1: MediaTime) -> Segment {
        let keys = property.keyframes
        let v0 = property.value(at: t0).number ?? 0, v1 = property.value(at: t1).number ?? 0
        guard keys.count > 1, t0 >= keys[0].time, t1 <= keys[keys.count - 1].time,
              let next = property.index(atOrAfter: t1) else {
            return Segment(v0: v0, v1: v1, out: nil, into: nil, holds: false)
        }
        // The key segment [start, b] that contains [t0, t1]: the union times include every key of
        // `property`, so none lies strictly between t0 and t1.
        guard next > 0 else { return Segment(v0: v0, v1: v1, out: nil, into: nil, holds: false) }
        let b = keys[next], start = keys[next - 1]
        guard start.time <= t0 else { return Segment(v0: v0, v1: v1, out: nil, into: nil, holds: false) }
        if start.interpolationOut == .hold { return Segment(v0: v0, v1: v1, out: nil, into: nil, holds: true) }
        let outE = start.interpolationOut == .bezier ? start.easeOut.first : nil
        let inE = b.interpolationIn == .bezier ? b.easeIn.first : nil
        if outE == nil && inE == nil { return Segment(v0: v0, v1: v1, out: nil, into: nil, holds: false) }
        if start.time == t0 && b.time == t1 { return Segment(v0: v0, v1: v1, out: outE, into: inE, holds: false) }

        // The documented cubic of [start, b] in normalised time, then de Casteljau at the parameters
        // of t0 and t1.
        let total = seconds(Double(b.time.ticks - start.time.ticks))
        let a0 = start.value.number ?? 0, a1 = b.value.number ?? 0
        let delta = a1 - a0, average = delta / total
        let x1 = min(max(outE?.influence ?? 1.0 / 6, 0), 1)
        let xi = min(max(inE?.influence ?? 1.0 / 6, 0), 1)
        let p0 = SIMD2(0.0, a0)
        let p1 = SIMD2(x1, a0 + (outE?.speed ?? average) * x1 * total)
        let p2 = SIMD2(1 - xi, a1 - (inE?.speed ?? average) * xi * total)
        let p3 = SIMD2(1.0, a1)
        func split(_ c: [SIMD2<Double>], at s: Double) -> (left: [SIMD2<Double>], right: [SIMD2<Double>]) {
            let q0 = c[0] + (c[1] - c[0]) * s, q1 = c[1] + (c[2] - c[1]) * s, q2 = c[2] + (c[3] - c[2]) * s
            let r0 = q0 + (q1 - q0) * s, r1 = q1 + (q2 - q1) * s
            let m = r0 + (r1 - r0) * s
            return ([c[0], q0, r0, m], [m, r1, q2, c[3]])
        }
        let curve = UnitCurveSolver(x1: x1, x2: 1 - xi)
        var piece = [p0, p1, p2, p3]
        let u0 = Double(t0.ticks - start.time.ticks) / Double(b.time.ticks - start.time.ticks)
        let u1 = Double(t1.ticks - start.time.ticks) / Double(b.time.ticks - start.time.ticks)
        let s0 = curve.parameter(at: u0), s1 = curve.parameter(at: u1)
        if s1 < 1 { piece = split(piece, at: s1).left }
        if s0 > 0 { piece = split(piece, at: s1 > 0 ? s0 / s1 : 0).right }
        // Back to eases over the piece's own interval.
        let width = piece[3].x - piece[0].x
        let pieceSeconds = width * total
        guard width > 0 else { return Segment(v0: v0, v1: v1, out: nil, into: nil, holds: false) }
        let outInfluence = (piece[1].x - piece[0].x) / width
        let inInfluence = (piece[3].x - piece[2].x) / width
        let outSpeed = outInfluence > 0 ? (piece[1].y - piece[0].y) / (outInfluence * pieceSeconds) : 0
        let inSpeed = inInfluence > 0 ? (piece[3].y - piece[2].y) / (inInfluence * pieceSeconds) : 0
        return Segment(v0: piece[0].y, v1: piece[3].y,
                       out: TemporalEase(influence: min(max(outInfluence, 0), 1), speed: outSpeed),
                       into: TemporalEase(influence: min(max(inInfluence, 0), 1), speed: inSpeed), holds: false)
    }

    /// The time coordinate of the documented cubic, inverted (KeyframeMath's solver).
    private struct UnitCurveSolver {
        let curve: KeyframeMath.UnitTimeCurve
        init(x1: Double, x2: Double) { curve = KeyframeMath.UnitTimeCurve(x1, x2) }
        func parameter(at u: Double) -> Double { curve.parameter(at: u) }
    }
}
