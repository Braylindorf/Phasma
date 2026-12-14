import Foundation

extension PropertyValue {
    var hasFiniteNumbers: Bool {
        switch self {
        case .number(let value): value.isFinite
        case .vec2(let value): value.x.isFinite && value.y.isFinite
        case .vec3(let value): value.x.isFinite && value.y.isFinite && value.z.isFinite
        case .color(let value): value.hasFiniteNumbers
        case .path(let path): path.contours.allSatisfy { contour in
            contour.vertices.allSatisfy {
                [$0.point, $0.inTangent, $0.outTangent].allSatisfy { $0.x.isFinite && $0.y.isFinite }
            }
        }
        case .text(let document):
            document.style.hasFiniteNumbers
                && document.runs.allSatisfy { $0.style.hasFiniteNumbers }
                && (document.boxSize.map { $0.x.isFinite && $0.y.isFinite } ?? true)
        case .gradient(let gradient): gradient.stops.allSatisfy {
            $0.color.hasFiniteNumbers && $0.midpoint.isFinite && $0.offset.isFinite
        }
        case .curve(let points): points.allSatisfy { $0.x.isFinite && $0.y.isFinite }
        default: true
        }
    }

    var repairingNumbers: Self {
        switch self {
        case .number(let value): return .number(value.finiteOrZero)
        case .vec2(let value): return .vec2(Vec2(value.x.finiteOrZero, value.y.finiteOrZero))
        case .vec3(let value): return .vec3(Vec3(value.x.finiteOrZero, value.y.finiteOrZero, value.z.finiteOrZero))
        case .color(let color): return .color(color.repairingNumbers)
        case .path(let path):
            return .path(BezierPath(contours: path.contours.map { contour in
                PathContour(vertices: contour.vertices.map { vertex in
                    func clean(_ p: Vec2) -> Vec2 { Vec2(p.x.finiteOrZero, p.y.finiteOrZero) }
                    return PathVertex(clean(vertex.point), inTangent: clean(vertex.inTangent), outTangent: clean(vertex.outTangent))
                }, isClosed: contour.isClosed)
            }))
        case .text(var document):
            document.style.repairNumbers()
            for i in document.runs.indices { document.runs[i].style.repairNumbers() }
            if let size = document.boxSize { document.boxSize = Vec2(size.x.finiteOrZero, size.y.finiteOrZero) }
            return .text(document)
        case .gradient(let gradient):
            return .gradient(Gradient(stops: gradient.stops.map {
                GradientStop(offset: $0.offset.finiteOrZero, color: $0.color.repairingNumbers, midpoint: $0.midpoint.finiteOrZero)
            }))
        case .curve(let points):
            return .curve(points.map { CurvePoint(x: $0.x.finiteOrZero, y: $0.y.finiteOrZero) })
        default: return self
        }
    }
}

extension Double {
    var finiteOrZero: Double { isFinite ? self : 0 }
}

extension RGBAColor {
    var hasFiniteNumbers: Bool { red.isFinite && green.isFinite && blue.isFinite && alpha.isFinite }
    var repairingNumbers: Self {
        RGBAColor(red: red.finiteOrZero, green: green.finiteOrZero, blue: blue.finiteOrZero, alpha: alpha.finiteOrZero)
    }
}

private extension TextStyle {
    var hasFiniteNumbers: Bool {
        fontSize.isFinite && strokeWidth.isFinite && tracking.isFinite && baselineShift.isFinite
            && horizontalScale.isFinite && verticalScale.isFinite && (leading?.isFinite ?? true)
            && (fillColor?.hasFiniteNumbers ?? true) && (strokeColor?.hasFiniteNumbers ?? true)
    }

    mutating func repairNumbers() {
        fontSize = fontSize.isFinite ? fontSize : 72
        strokeWidth = strokeWidth.finiteOrZero
        tracking = tracking.finiteOrZero
        baselineShift = baselineShift.finiteOrZero
        horizontalScale = horizontalScale.isFinite ? horizontalScale : 100
        verticalScale = verticalScale.isFinite ? verticalScale : 100
        if leading?.isFinite == false { leading = nil }
        fillColor = fillColor?.repairingNumbers
        strokeColor = strokeColor?.repairingNumbers
    }
}

extension Keyframe {
    var hasValidHandles: Bool {
        !easeIn.isEmpty && !easeOut.isEmpty && easeIn.allSatisfy(\.isValid) && easeOut.allSatisfy(\.isValid)
            && spatialIn.isFiniteVector && spatialOut.isFiniteVector
    }
}

extension TemporalEase {
    var isValid: Bool { speed.isFinite && (0...1).contains(influence) }
}

private extension Optional where Wrapped == Vec3 {
    var isFiniteVector: Bool { map { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite } ?? true }
}

extension AnimatedProperty {
    var hasValidKeyStorage: Bool {
        base.hasFiniteNumbers && keysAreValid && (keyframes.first.map { $0.value.kind == kind } ?? true)
    }

    static func checkKeys(_ keys: [Keyframe]) -> Bool {
        guard let first = keys.first else { return true }
        var previous = MediaTime(ticks: Int64.min)
        let kind = first.value.kind
        var ids = Set<UUID>()
        if keys.count > 1 { ids.reserveCapacity(keys.count) }
        for key in keys {
            guard key.time > previous, key.time.isDocumentTime, key.value.kind == kind,
                  key.value.hasFiniteNumbers, key.hasValidHandles,
                  keys.count == 1 || ids.insert(key.id).inserted else { return false }
            previous = key.time
        }
        return true
    }

    func hasValidKeys(ids: inout Set<UUID>) -> Bool {
        hasValidKeyStorage && keyframes.allSatisfy { ids.insert($0.id).inserted }
    }

    mutating func repair(ids: inout Set<UUID>) {
        if !base.hasFiniteNumbers { base = base.repairingNumbers }
        func repairHandles(_ eases: [TemporalEase]) -> [TemporalEase] {
            if eases.isEmpty { return [TemporalEase()] }
            return eases.map { TemporalEase(influence: min(1, max(0, $0.influence.finiteOrZero)), speed: $0.speed.finiteOrZero) }
        }
        keyframes = Self.sortedUnique(keyframes.compactMap { key in
            guard key.time.isDocumentTime else { return nil }
            var key = key
            if key.value.kind != kind { key.value = base }
            else if !key.value.hasFiniteNumbers { key.value = key.value.repairingNumbers }
            if !ids.insert(key.id).inserted { key.id = UUID() }
            key.easeIn = repairHandles(key.easeIn)
            key.easeOut = repairHandles(key.easeOut)
            if !key.spatialIn.isFiniteVector { key.spatialIn = nil }
            if !key.spatialOut.isFiniteVector { key.spatialOut = nil }
            return key
        })
    }
}
