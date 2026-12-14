// OWNER: Viewer workstream. The one mapping between composition pixels and the viewer's points, used
// by drawing and hit-testing alike, and the viewport (zoom and pan) that produces it.
import CoreGraphics
import Foundation
import PhasmaCore
import simd

/// A 2D affine transform in doubles: `x' = a·x + c·y + tx`, `y' = b·x + d·y + ty`.
///
/// A layer's world matrix carries its z = 0 plane to the composition; with no camera (Round 1) the
/// picture is that plane seen straight on, so the matrix's 2D part (`Matrix4.affine2D`) is exact for
/// every point the viewer draws or hit-tests, 2D or 3D layer alike.
nonisolated struct Affine2: Hashable, Sendable {
    var a = 1.0, b = 0.0, c = 0.0, d = 1.0, tx = 0.0, ty = 0.0

    static let identity = Affine2()

    init(a: Double = 1, b: Double = 0, c: Double = 0, d: Double = 1, tx: Double = 0, ty: Double = 0) {
        self.a = a; self.b = b; self.c = c; self.d = d; self.tx = tx; self.ty = ty
    }

    init(_ m: Matrix4) {
        let p = m.affine2D
        self.init(a: p.a, b: p.b, c: p.c, d: p.d, tx: p.tx, ty: p.ty)
    }

    static func translation(_ t: Vec2) -> Affine2 { Affine2(tx: t.x, ty: t.y) }
    static func scale(_ s: Vec2) -> Affine2 { Affine2(a: s.x, d: s.y) }
    /// Clockwise in a y-down space, as After Effects measures rotation.
    static func rotation(degrees: Double) -> Affine2 {
        let r = degrees * .pi / 180, cs = cos(r), sn = sin(r)
        return Affine2(a: cs, b: sn, c: -sn, d: cs)
    }

    func apply(_ p: Vec2) -> Vec2 { Vec2(a * p.x + c * p.y + tx, b * p.x + d * p.y + ty) }
    /// A direction (no translation).
    func applyVector(_ v: Vec2) -> Vec2 { Vec2(a * v.x + c * v.y, b * v.x + d * v.y) }

    var determinant: Double { a * d - b * c }
    var isInvertible: Bool { abs(determinant) > 1e-12 && determinant.isFinite }

    var inverse: Affine2 {
        let det = determinant
        guard abs(det) > 1e-12 else { return .identity }
        let ia = d / det, ib = -b / det, ic = -c / det, id = a / det
        return Affine2(a: ia, b: ib, c: ic, d: id, tx: -(ia * tx + ic * ty), ty: -(ib * tx + id * ty))
    }

    /// `self · other`: `other` applies first.
    static func * (l: Affine2, r: Affine2) -> Affine2 {
        Affine2(a: l.a * r.a + l.c * r.b, b: l.b * r.a + l.d * r.b,
                c: l.a * r.c + l.c * r.d, d: l.b * r.c + l.d * r.d,
                tx: l.a * r.tx + l.c * r.ty + l.tx, ty: l.b * r.tx + l.d * r.ty + l.ty)
    }

    var cg: CGAffineTransform { CGAffineTransform(a: a, b: b, c: c, d: d, tx: tx, ty: ty) }
}

/// Composition pixels ↔ the overlay's points (y down, like the composition).
nonisolated public struct ViewMapping: Hashable, Sendable {
    /// Where the composition's (0, 0) sits in the view.
    public var origin: CGPoint
    /// View points per composition pixel.
    public var scale: CGFloat

    public init(origin: CGPoint, scale: CGFloat) {
        self.origin = origin
        self.scale = scale
    }

    /// The mapping that puts a `compositionSize` picture exactly in `pictureRect` (in a flipped view).
    public init(pictureRect: CGRect, compositionSize: PixelSize) {
        origin = pictureRect.origin
        scale = compositionSize.width > 0 ? pictureRect.width / CGFloat(compositionSize.width) : 1
    }

    public func view(_ p: Vec2) -> CGPoint { CGPoint(x: origin.x + p.x * scale, y: origin.y + p.y * scale) }

    public func composition(_ v: CGPoint) -> Vec2 {
        guard scale > 0 else { return .zero }
        return Vec2((v.x - origin.x) / scale, (v.y - origin.y) / scale)
    }

    /// A length in view points as composition pixels.
    public func pixels(_ points: CGFloat) -> Double { scale > 0 ? Double(points / scale) : 0 }

    /// Composition pixels → view points as an affine transform.
    var transform: Affine2 { Affine2(a: scale, d: scale, tx: origin.x, ty: origin.y) }
}

/// The viewer's zoom.
nonisolated public enum ViewerZoom: Hashable, Sendable {
    /// The whole composition, as large as fits.
    case fit
    /// Fit, but never larger than 100%.
    case fitUpTo100
    /// 1 = 100%: one composition pixel per screen pixel (as `ViewerView.Zoom.scale` counts).
    case percent(Double)
}

/// Zoom and pan, and the picture rectangle they give in a view of a known size.
nonisolated public struct Viewport: Hashable, Sendable {
    public var zoom: ViewerZoom = .fit
    /// The picture centre's offset from the view centre, in points, y down. Ignored by fit zooms.
    public var pan: CGPoint = .zero

    public init(zoom: ViewerZoom = .fit, pan: CGPoint = .zero) {
        self.zoom = zoom
        self.pan = pan
    }

    /// The zoom menu's steps, as After Effects lists them.
    public static let steps: [Double] = [0.015, 0.031, 0.0625, 0.125, 0.25, 0.333, 0.5, 1, 2, 4, 8, 16, 32]
    public static let minimum = 0.015
    public static let maximum = 32.0

    /// View points per composition pixel.
    public func pointsPerPixel(viewSize: CGSize, compositionSize: PixelSize, backingScale: CGFloat) -> CGFloat {
        guard compositionSize.width > 0, compositionSize.height > 0, viewSize.width > 0, viewSize.height > 0 else { return 0 }
        let fit = min(viewSize.width / CGFloat(compositionSize.width), viewSize.height / CGFloat(compositionSize.height))
        let backing = max(backingScale, 1)
        switch zoom {
        case .fit: return fit
        case .fitUpTo100: return min(fit, 1 / backing)
        case .percent(let value): return CGFloat(min(max(value, Self.minimum), Self.maximum)) / backing
        }
    }

    /// The zoom as a fraction (1 = 100%) for the readout.
    public func percent(viewSize: CGSize, compositionSize: PixelSize, backingScale: CGFloat) -> Double {
        Double(pointsPerPixel(viewSize: viewSize, compositionSize: compositionSize, backingScale: backingScale) * max(backingScale, 1))
    }

    /// The picture's rectangle in a flipped view of `viewSize`.
    public func pictureRect(viewSize: CGSize, compositionSize: PixelSize, backingScale: CGFloat) -> CGRect {
        let ppp = pointsPerPixel(viewSize: viewSize, compositionSize: compositionSize, backingScale: backingScale)
        let size = CGSize(width: CGFloat(compositionSize.width) * ppp, height: CGFloat(compositionSize.height) * ppp)
        let offset = zoom == .fit ? .zero : pan
        return CGRect(x: viewSize.width / 2 - size.width / 2 + offset.x, y: viewSize.height / 2 - size.height / 2 + offset.y,
                      width: size.width, height: size.height)
    }

    public func mapping(viewSize: CGSize, compositionSize: PixelSize, backingScale: CGFloat) -> ViewMapping {
        ViewMapping(pictureRect: pictureRect(viewSize: viewSize, compositionSize: compositionSize, backingScale: backingScale),
                    compositionSize: compositionSize)
    }

    /// Zooms to `percent`, keeping the composition point under `anchor` (a view point) where it is.
    public mutating func zoom(to percent: Double, about anchor: CGPoint, viewSize: CGSize, compositionSize: PixelSize, backingScale: CGFloat) {
        let before = mapping(viewSize: viewSize, compositionSize: compositionSize, backingScale: backingScale)
        let pinned = before.composition(anchor)
        let clamped = min(max(percent, Self.minimum), Self.maximum)
        let ppp = CGFloat(clamped) / max(backingScale, 1)
        // The new rectangle's origin puts `pinned` back under `anchor`; pan follows from the centre.
        let origin = CGPoint(x: anchor.x - CGFloat(pinned.x) * ppp, y: anchor.y - CGFloat(pinned.y) * ppp)
        let size = CGSize(width: CGFloat(compositionSize.width) * ppp, height: CGFloat(compositionSize.height) * ppp)
        zoom = .percent(clamped)
        pan = CGPoint(x: origin.x + size.width / 2 - viewSize.width / 2, y: origin.y + size.height / 2 - viewSize.height / 2)
    }

    /// The next step in (`direction` > 0) or out from the current zoom.
    public func steppedPercent(_ direction: Int, current: Double) -> Double {
        if direction > 0 { return Self.steps.first { $0 > current * 1.0001 } ?? Self.maximum }
        return Self.steps.last { $0 < current * 0.9999 } ?? Self.minimum
    }

    /// Moves the picture by `delta` points. From a fit zoom, the current size becomes a percentage first.
    public mutating func pan(by delta: CGPoint, viewSize: CGSize, compositionSize: PixelSize, backingScale: CGFloat) {
        if zoom == .fit || zoom == .fitUpTo100 {
            zoom = .percent(percent(viewSize: viewSize, compositionSize: compositionSize, backingScale: backingScale))
            pan = .zero
        }
        pan.x += delta.x
        pan.y += delta.y
    }
}

// MARK: - Small geometry helpers

nonisolated extension CGPoint {
    init(_ v: Vec2) { self.init(x: v.x, y: v.y) }
    var vec: Vec2 { Vec2(Double(x), Double(y)) }
    func distance(to other: CGPoint) -> CGFloat { hypot(x - other.x, y - other.y) }
}

nonisolated extension Rect {
    var corners: [Vec2] { [Vec2(minX, minY), Vec2(maxX, minY), Vec2(maxX, maxY), Vec2(minX, maxY)] }
    var cg: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    init(from a: Vec2, to b: Vec2) {
        self.init(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    init(enclosing points: [Vec2]) {
        guard let first = points.first else { self = .zero; return }
        var lo = first, hi = first
        for p in points.dropFirst() { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        self.init(x: lo.x, y: lo.y, width: hi.x - lo.x, height: hi.y - lo.y)
    }
}

nonisolated enum Geometry2D {
    /// Distance from `p` to the segment `a`–`b`, and the parameter of the nearest point.
    static func distance(_ p: Vec2, toSegment a: Vec2, _ b: Vec2) -> (distance: Double, t: Double) {
        let ab = b - a
        let length = simd_length_squared(ab)
        let t = length > 0 ? min(max(simd_dot(p - a, ab) / length, 0), 1) : 0
        return (simd_length(p - (a + ab * t)), t)
    }

    /// True when the convex polygon `quad` and the rectangle overlap (separating axis test).
    static func convexPolygon(_ polygon: [Vec2], intersects rect: Rect) -> Bool {
        guard polygon.count >= 3 else { return polygon.contains { rect.containsInclusive($0) } }
        let box = rect.corners
        func separated(_ axis: Vec2) -> Bool {
            let a = polygon.map { simd_dot($0, axis) }, b = box.map { simd_dot($0, axis) }
            return a.max()! < b.min()! || b.max()! < a.min()!
        }
        let axes = [Vec2(1, 0), Vec2(0, 1)] + polygon.indices.map { i -> Vec2 in
            let e = polygon[(i + 1) % polygon.count] - polygon[i]
            return Vec2(-e.y, e.x)
        }
        return !axes.contains { simd_length_squared($0) > 0 && separated($0) }
    }

    static func polygonContains(_ polygon: [Vec2], _ p: Vec2) -> Bool {
        var inside = false
        var j = polygon.count - 1
        for i in polygon.indices {
            let a = polygon[i], b = polygon[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }

    /// Angle of `v` in degrees, clockwise from +x in a y-down space.
    static func angle(_ v: Vec2) -> Double { atan2(v.y, v.x) * 180 / .pi }
}

nonisolated extension Rect {
    func containsInclusive(_ p: Vec2) -> Bool { p.x >= minX && p.x <= maxX && p.y >= minY && p.y <= maxY }
}
