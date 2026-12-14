// OWNER: Viewer workstream. Snapping while dragging: edges and centres of what moves to the
// composition's edges and centre, to other layers' edges, centres and anchor points, and to guides.
import Foundation
import PhasmaCore

/// A line drawn while a snap holds, in composition pixels.
struct SnapLine: Hashable {
    var axis: ViewerGuide.Axis
    /// x of a vertical line, y of a horizontal one.
    var position: Double
    /// The line's extent along the other axis.
    var from: Double
    var to: Double
}

struct SnapTargets {
    struct Target {
        var value: Double
        /// The extent along the other axis of what offers it (for the snap line).
        var from: Double
        var to: Double
    }

    var x: [Target] = []
    var y: [Target] = []

    var isEmpty: Bool { x.isEmpty && y.isEmpty }

    /// The targets of a composition: its edges and centre, every other selectable layer's box edges,
    /// centre and anchor point, and the guides.
    static func make(compositionSize: PixelSize, others: [LayerPose], guides: [ViewerGuide]) -> SnapTargets {
        var t = SnapTargets()
        let w = Double(compositionSize.width), h = Double(compositionSize.height)
        for v in [0, w / 2, w] { t.x.append(Target(value: v, from: 0, to: h)) }
        for v in [0, h / 2, h] { t.y.append(Target(value: v, from: 0, to: w)) }
        for pose in others where pose.isActive && pose.isVisible && pose.kind != .camera && !pose.bounds.isEmpty {
            let box = pose.compositionBox
            for v in [box.minX, box.center.x, box.maxX] { t.x.append(Target(value: v, from: box.minY, to: box.maxY)) }
            for v in [box.minY, box.center.y, box.maxY] { t.y.append(Target(value: v, from: box.minX, to: box.maxX)) }
            let a = pose.anchorInComposition
            t.x.append(Target(value: a.x, from: a.y, to: a.y))
            t.y.append(Target(value: a.y, from: a.x, to: a.x))
        }
        for guide in guides {
            switch guide.axis {
            case .vertical: t.x.append(Target(value: guide.position, from: 0, to: h))
            case .horizontal: t.y.append(Target(value: guide.position, from: 0, to: w))
            }
        }
        return t
    }
}

enum Snapping {
    struct Result {
        var offset: Vec2
        var lines: [SnapLine]
    }

    /// The smallest move (within `threshold` composition pixels, per axis) that puts one of the
    /// moving features on a target. `features` are the x and y values of what moves (box edges and
    /// centre, anchor points); `extent` is the moving box, for drawing the lines.
    static func snap(xs: [Double], ys: [Double], extent: Rect, to targets: SnapTargets, threshold: Double) -> Result {
        func best(_ features: [Double], _ list: [SnapTargets.Target]) -> (offset: Double, value: Double, target: SnapTargets.Target)? {
            var found: (offset: Double, value: Double, target: SnapTargets.Target)?
            for f in features {
                for target in list {
                    let d = target.value - f
                    if abs(d) <= threshold, abs(d) < abs(found?.offset ?? .infinity) { found = (d, target.value, target) }
                }
            }
            return found
        }
        var result = Result(offset: .zero, lines: [])
        let bx = best(xs, targets.x), by = best(ys, targets.y)
        if let bx { result.offset.x = bx.offset }
        if let by { result.offset.y = by.offset }
        let moved = Rect(x: extent.x + result.offset.x, y: extent.y + result.offset.y, width: extent.width, height: extent.height)
        if let bx {
            result.lines.append(SnapLine(axis: .vertical, position: bx.value, from: min(bx.target.from, moved.minY), to: max(bx.target.to, moved.maxY)))
        }
        if let by {
            result.lines.append(SnapLine(axis: .horizontal, position: by.value, from: min(by.target.from, moved.minX), to: max(by.target.to, moved.maxX)))
        }
        return result
    }

    /// Snaps a box (and extra points that travel with it) that has been moved by `delta`.
    static func snapMove(box: Rect, points: [Vec2], delta: Vec2, targets: SnapTargets, threshold: Double) -> Result {
        let moved = Rect(x: box.x + delta.x, y: box.y + delta.y, width: box.width, height: box.height)
        let xs = [moved.minX, moved.center.x, moved.maxX] + points.map { $0.x + delta.x }
        let ys = [moved.minY, moved.center.y, moved.maxY] + points.map { $0.y + delta.y }
        return snap(xs: xs, ys: ys, extent: moved, to: targets, threshold: threshold)
    }

    /// Snaps a single point (an anchor, a handle, a vertex).
    static func snapPoint(_ p: Vec2, targets: SnapTargets, threshold: Double) -> Result {
        snap(xs: [p.x], ys: [p.y], extent: Rect(x: p.x, y: p.y, width: 0, height: 0), to: targets, threshold: threshold)
    }
}
