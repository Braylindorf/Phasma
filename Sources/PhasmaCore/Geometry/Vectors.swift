// OWNER: lead (contract)
import Foundation
import simd

/// A point or a 2D amount, in pixels unless a property says otherwise. x right, y down.
public typealias Vec2 = SIMD2<Double>
/// A point or a 3D amount. x right, y down, z away from the viewer (After Effects' convention).
public typealias Vec3 = SIMD3<Double>

/// An axis-aligned rectangle in pixels: origin top-left, y down.
public struct Rect: Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public static let zero = Rect(x: 0, y: 0, width: 0, height: 0)

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var center: Vec2 { Vec2(x + width / 2, y + height / 2) }
    public var isEmpty: Bool { !(width > 0 && height > 0) }

    public func contains(_ p: Vec2) -> Bool { p.x >= minX && p.x < maxX && p.y >= minY && p.y < maxY }

    /// The smallest rectangle holding both. An empty rectangle contributes nothing.
    public func union(_ other: Rect) -> Rect {
        if isEmpty { return other }
        if other.isEmpty { return self }
        let x0 = min(minX, other.minX), y0 = min(minY, other.minY)
        return Rect(x: x0, y: y0, width: max(maxX, other.maxX) - x0, height: max(maxY, other.maxY) - y0)
    }

    public func intersection(_ other: Rect) -> Rect {
        let x0 = max(minX, other.minX), y0 = max(minY, other.minY)
        let x1 = min(maxX, other.maxX), y1 = min(maxY, other.maxY)
        return x1 > x0 && y1 > y0 ? Rect(x: x0, y: y0, width: x1 - x0, height: y1 - y0) : .zero
    }

    /// Shrunk by `amount` on every side, as `CGRect.insetBy` (a negative amount grows it).
    public func insetBy(_ amount: Double) -> Rect {
        Rect(x: x + amount, y: y + amount, width: width - 2 * amount, height: height - 2 * amount)
    }
}

/// A 4×4 transform, column-major, applied to column vectors: `p' = M · p`.
///
/// Every transform in Phasma is one of these, 2D or 3D: a 2D layer simply has z = 0 and no perspective.
/// Composition space is pixels with the origin at the composition's top-left corner, x right, y down,
/// z away from the viewer. A layer's matrix maps its own pixel space (origin at the layer's top-left)
/// into its parent's space, or into composition space once the parent chain is multiplied in.
public struct Matrix4: Hashable, Sendable {
    public var columns: (SIMD4<Double>, SIMD4<Double>, SIMD4<Double>, SIMD4<Double>)

    public init(_ c0: SIMD4<Double>, _ c1: SIMD4<Double>, _ c2: SIMD4<Double>, _ c3: SIMD4<Double>) {
        columns = (c0, c1, c2, c3)
    }

    public init(_ m: simd_double4x4) { columns = m.columns }

    public var simd: simd_double4x4 { simd_double4x4(columns.0, columns.1, columns.2, columns.3) }

    public static let identity = Matrix4(matrix_identity_double4x4)

    public static func == (a: Matrix4, b: Matrix4) -> Bool {
        a.columns.0 == b.columns.0 && a.columns.1 == b.columns.1 && a.columns.2 == b.columns.2 && a.columns.3 == b.columns.3
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(columns.0)
        hasher.combine(columns.1)
        hasher.combine(columns.2)
        hasher.combine(columns.3)
    }

    public static func * (a: Matrix4, b: Matrix4) -> Matrix4 { Matrix4(a.simd * b.simd) }

    public var inverse: Matrix4 { Matrix4(simd.inverse) }

    /// True when the matrix has an inverse (a layer scaled to zero has none).
    public var isInvertible: Bool {
        let d = simd.determinant
        return d.isFinite && abs(d) > 1e-12
    }

    public static func translation(_ t: Vec3) -> Matrix4 {
        var m = matrix_identity_double4x4
        m.columns.3 = SIMD4(t.x, t.y, t.z, 1)
        return Matrix4(m)
    }

    public static func scale(_ s: Vec3) -> Matrix4 {
        Matrix4(simd_double4x4(diagonal: SIMD4(s.x, s.y, s.z, 1)))
    }

    /// Rotation about the z axis by `degrees`, clockwise on screen (y is down), as After Effects' Rotation.
    public static func rotationZ(degrees: Double) -> Matrix4 {
        let r = degrees * .pi / 180
        let c = cos(r), s = sin(r)
        return Matrix4(SIMD4(c, s, 0, 0), SIMD4(-s, c, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, 0, 0, 1))
    }

    public static func rotationX(degrees: Double) -> Matrix4 {
        let r = degrees * .pi / 180
        let c = cos(r), s = sin(r)
        return Matrix4(SIMD4(1, 0, 0, 0), SIMD4(0, c, s, 0), SIMD4(0, -s, c, 0), SIMD4(0, 0, 0, 1))
    }

    public static func rotationY(degrees: Double) -> Matrix4 {
        let r = degrees * .pi / 180
        let c = cos(r), s = sin(r)
        return Matrix4(SIMD4(c, 0, -s, 0), SIMD4(0, 1, 0, 0), SIMD4(s, 0, c, 0), SIMD4(0, 0, 0, 1))
    }

    /// The point `p` (z = 0) carried through the matrix, with the perspective divide.
    public func apply(_ p: Vec2) -> Vec2 {
        let v = simd * SIMD4(p.x, p.y, 0, 1)
        let w = abs(v.w) > 1e-12 ? v.w : 1
        return Vec2(v.x / w, v.y / w)
    }

    public func apply(_ p: Vec3) -> Vec3 {
        let v = simd * SIMD4(p.x, p.y, p.z, 1)
        let w = abs(v.w) > 1e-12 ? v.w : 1
        return Vec3(v.x / w, v.y / w, v.z / w)
    }

    /// True when the matrix moves points only within the plane: no z, no perspective. Such a matrix
    /// can be drawn as a 2D affine transform.
    public var isAffine2D: Bool {
        let m = simd
        return m.columns.0.z == 0 && m.columns.0.w == 0 && m.columns.1.z == 0 && m.columns.1.w == 0
            && m.columns.3.z == 0 && m.columns.3.w == 1 && m.columns.2 == SIMD4(0, 0, 1, 0)
    }

    /// The 2D part as (a, b, c, d, tx, ty): `x' = a·x + c·y + tx`, `y' = b·x + d·y + ty`.
    public var affine2D: (a: Double, b: Double, c: Double, d: Double, tx: Double, ty: Double) {
        (columns.0.x, columns.0.y, columns.1.x, columns.1.y, columns.3.x, columns.3.y)
    }

    /// The smallest rectangle holding `rect`'s four corners after the transform.
    public func boundingBox(of rect: Rect) -> Rect {
        let corners = [Vec2(rect.minX, rect.minY), Vec2(rect.maxX, rect.minY), Vec2(rect.maxX, rect.maxY), Vec2(rect.minX, rect.maxY)]
            .map { apply($0) }
        let xs = corners.map(\.x), ys = corners.map(\.y)
        return Rect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }
}

extension Matrix4: Codable {
    public init(from decoder: any Decoder) throws {
        let values = try decoder.singleValueContainer().decode([Double].self)
        guard values.count == 16 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "A matrix needs 16 numbers."))
        }
        self.init(SIMD4(values[0], values[1], values[2], values[3]), SIMD4(values[4], values[5], values[6], values[7]),
                  SIMD4(values[8], values[9], values[10], values[11]), SIMD4(values[12], values[13], values[14], values[15]))
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        let c = columns
        try container.encode([c.0.x, c.0.y, c.0.z, c.0.w, c.1.x, c.1.y, c.1.z, c.1.w,
                              c.2.x, c.2.y, c.2.z, c.2.w, c.3.x, c.3.y, c.3.z, c.3.w])
    }
}
