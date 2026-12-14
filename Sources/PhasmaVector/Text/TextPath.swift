import Foundation
import PhasmaCore

/// Path Options with the mask and its animatable settings already sampled, in layer pixels.
public struct SampledTextPath: Hashable, Sendable {
    public var path: BezierPath
    public var firstMargin: Double
    public var lastMargin: Double
    public var perpendicular: Bool
    public var reversed: Bool
    public var forceAlignment: Bool

    public init(path: BezierPath, firstMargin: Double = 0, lastMargin: Double = 0, perpendicular: Bool = true,
                reversed: Bool = false, forceAlignment: Bool = false) {
        self.path = path
        self.firstMargin = firstMargin
        self.lastMargin = lastMargin
        self.perpendicular = perpendicular
        self.reversed = reversed
        self.forceAlignment = forceAlignment
    }
}

struct TextPathPlacement {
    let options: SampledTextPath
    let measure: PathMeasure
    let just: TextJustification
    let closed: Bool
    let firstBaseline: Double

    init?(_ options: SampledTextPath, layout: TextLayout, justification: TextJustification) {
        let measure = PathMeasure(options.path)
        guard measure.length.isFinite, measure.length > 0, options.firstMargin.isFinite, options.lastMargin.isFinite else { return nil }
        self.options = options
        self.measure = measure
        just = justification
        closed = options.path.contours.count == 1 && options.path.contours[0].isClosed
        firstBaseline = layout.lines.first?.baseline ?? 0
    }

    /// Distances use the directed baseline. Closed paths wrap; an open path retains only
    /// glyph clusters (or caret stops) whose anchor lands on the path.
    func transform(pivot: Vec2, distanceFromStart x: Double, line: TextLayout.Line,
                   forcedFraction: Double?) -> Matrix4? {
        let first = options.firstMargin, last = measure.length - options.lastMargin
        let width = line.maxX - line.minX
        let distance: Double
        if let forcedFraction, options.forceAlignment {
            distance = first + (last - first) * forcedFraction
        } else {
            switch just {
            case .right, .justifyLastRight: distance = last - width + x
            case .center, .justifyLastCenter: distance = (first + last - width) / 2 + x
            case .left, .justifyLastLeft, .justifyAll: distance = first + x
            }
        }
        let forward = options.reversed ? measure.length - distance : distance
        guard closed || (0...measure.length).contains(forward) else { return nil }
        let target = closed ? wrap(forward, period: measure.length) : forward
        guard let location = measure.location(at: target) else { return nil }
        let point = location.point
        let tangent = options.reversed ? -location.tangent : location.tangent
        let turn = options.perpendicular ? atan2(tangent.y, tangent.x) * 180 / .pi : 0
        let lineOffset = Vec2(0, line.baseline - firstBaseline)
        return .translation(Vec3(point.x, point.y, 0)) * .rotationZ(degrees: turn) *
            .translation(Vec3(-pivot.x + lineOffset.x, -pivot.y + lineOffset.y, 0))
    }
}
