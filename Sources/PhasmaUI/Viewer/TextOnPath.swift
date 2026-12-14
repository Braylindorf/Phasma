// OWNER: Viewer workstream (B1). Text on a path while it is edited: the caret, the selection and the
// marked text follow the path the characters are drawn along. The placement mirrors the renderer's
// (PhasmaVector's `TextPathPlacement`): a point of a line at x travels the path by `x − line.minX` from
// the first margin (or right / centre aligned against the last margin, or spread evenly with Force
// Alignment), turned to the path's direction when Perpendicular To Path is on, reversed with Reverse
// Path, and offset by the line's distance below the first baseline. If PhasmaVector makes its placement
// public this should call it instead (see the report).
import Foundation
import PhasmaCore
import PhasmaEval
import PhasmaVector
import simd

struct TextPathMapping {
    let options: SampledTextPath
    let measure: PathMeasure
    let justification: TextJustification
    let lines: [TextLayout.Line]
    let firstBaseline: Double
    let closed: Bool

    /// The mapping for a text layer on a path at composition time `time`, or nil when it isn't on one.
    init?(layer: Layer, document: TextDocument, layout: TextLayout, evaluator: Evaluator, compositionID: UUID, time: MediaTime) {
        guard let options = layer.source.text?.pathOptions, let mask = layer.masks.first(where: { $0.id == options.maskID }) else { return nil }
        func value(_ path: PropertyPath) -> PropertyValue? {
            evaluator.value(of: PropertyAddress(compositionID: compositionID, layerID: layer.id, path: path), at: time)
        }
        let maskPath = value(PropertyPath(["masks", mask.id.uuidString, "path"]))?.path ?? mask.path.base.path ?? .empty
        let sampled = SampledTextPath(path: maskPath,
                                      firstMargin: value(PropertyPath(["text", "pathOptions", "firstMargin"]))?.number ?? 0,
                                      lastMargin: value(PropertyPath(["text", "pathOptions", "lastMargin"]))?.number ?? 0,
                                      perpendicular: options.isPerpendicular, reversed: options.isReversed, forceAlignment: options.forcesAlignment)
        let measure = PathMeasure(maskPath)
        guard measure.length.isFinite, measure.length > 0 else { return nil }
        self.options = sampled
        self.measure = measure
        justification = document.justification
        lines = layout.lines
        firstBaseline = layout.lines.first?.baseline ?? 0
        closed = maskPath.contours.count == 1 && maskPath.contours[0].isClosed
    }

    /// The line a layout point belongs to (the nearest by its vertical extent).
    private func line(for y: Double) -> TextLayout.Line? {
        lines.min { a, b in distance(y, a) < distance(y, b) }
    }

    private func distance(_ y: Double, _ line: TextLayout.Line) -> Double {
        let top = line.baseline - line.ascent, bottom = line.baseline + line.descent
        return y < top ? top - y : (y > bottom ? y - bottom : 0)
    }

    /// Where the column at `x` of `line` goes: pivot (x, baseline) → path.
    func transform(x: Double, line: TextLayout.Line) -> Affine2 {
        let first = options.firstMargin, last = measure.length - options.lastMargin
        let width = line.maxX - line.minX
        let along = x - line.minX
        let distance: Double
        if options.forceAlignment, width > 0 {
            distance = first + (last - first) * (along / width)
        } else {
            switch justification {
            case .right, .justifyLastRight: distance = last - width + along
            case .center, .justifyLastCenter: distance = (first + last - width) / 2 + along
            case .left, .justifyLastLeft, .justifyAll: distance = first + along
            }
        }
        let forward = options.reversed ? measure.length - distance : distance
        let target = closed ? forward - (forward / measure.length).rounded(.down) * measure.length : min(max(forward, 0), measure.length)
        guard let location = measure.location(at: target) else { return .identity }
        let point = location.point + location.tangent * (closed ? 0 : forward - target)
        let tangent = options.reversed ? -location.tangent : location.tangent
        let turn = options.perpendicular ? atan2(tangent.y, tangent.x) * 180 / .pi : 0
        // Each line keeps its distance below the first baseline (the renderer's line offset).
        let pivot = Vec2(x, firstBaseline)
        return Affine2.translation(point) * Affine2.rotation(degrees: turn) * Affine2.translation(-pivot)
    }

    /// A point of the straight layout, carried onto the path.
    func point(_ p: Vec2) -> Vec2 {
        guard let line = line(for: p.y) else { return p }
        return transform(x: p.x, line: line).apply(p)
    }

    /// A rectangle of the straight layout as quads along the path (slices no wider than `step`).
    func quads(_ r: Rect, step: Double = 3) -> [[Vec2]] {
        guard r.width > 0, let line = line(for: r.y + r.height / 2) else { return [] }
        let count = max(Int((r.width / step).rounded(.up)), 1)
        return (0..<count).map { i in
            let x0 = r.minX + r.width * Double(i) / Double(count), x1 = r.minX + r.width * Double(i + 1) / Double(count)
            let t = transform(x: (x0 + x1) / 2, line: line)
            // Neighbouring slices overlap a little so no seam shows between them.
            let a = i == 0 ? x0 : x0 - 0.3, b = i == count - 1 ? x1 : x1 + 0.3
            return [Vec2(a, r.minY), Vec2(b, r.minY), Vec2(b, r.maxY), Vec2(a, r.maxY)].map(t.apply)
        }
    }
}
