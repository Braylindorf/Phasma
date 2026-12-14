import Metal
import PhasmaCore
import simd

extension PixelSize {
    var renderRect: Rect { Rect(x: 0, y: 0, width: Double(width), height: Double(height)) }
    var isMetalSize: Bool { !isEmpty && width > 0 && height > 0 && width <= 16_384 && height <= 16_384 }
}

extension Rect {
    var renderVector: SIMD4<Float> { SIMD4(Float(x), Float(y), Float(width), Float(height)) }
    var renderEdges: SIMD4<Float> { SIMD4(Float(minX), Float(minY), Float(maxX), Float(maxY)) }

    func expanded(by margin: Double) -> Rect {
        Rect(x: x - margin, y: y - margin, width: width + 2 * margin, height: height + 2 * margin)
    }

    func scissor(in size: PixelSize) -> MTLScissorRect? {
        let clipped = intersection(size.renderRect)
        guard !clipped.isEmpty else { return nil }
        let x = Int(floor(clipped.minX)), y = Int(floor(clipped.minY))
        return MTLScissorRect(x: x, y: y, width: Int(ceil(clipped.maxX)) - x, height: Int(ceil(clipped.maxY)) - y)
    }
}

/// A pixel-aligned backing texture covering a rectangle in layer or composition coordinates.
struct RasterGrid: Sendable {
    let size: PixelSize
    let rect: Rect
    let scale: Double

    init(size: PixelSize, scale: Double, pixelOrigin: Vec2 = .zero) {
        self.size = size
        self.scale = scale
        rect = Rect(x: pixelOrigin.x / scale, y: pixelOrigin.y / scale,
                    width: Double(size.width) / scale, height: Double(size.height) / scale)
    }

    init(covering rect: Rect, scale: Double) throws {
        func align(_ coordinate: Double) -> Double {
            let pixels = coordinate * scale
            let nearest = pixels.rounded()
            return abs(pixels - nearest) <= 8 * pixels.ulp ? nearest : pixels
        }
        let x = floor(align(rect.minX)), y = floor(align(rect.minY))
        let width = max(1, ceil(align(rect.maxX)) - x), height = max(1, ceil(align(rect.maxY)) - y)
        guard x.isFinite, y.isFinite, width.isFinite, height.isFinite, width <= 16_384, height <= 16_384 else {
            throw PhasmaError("A layer's raster exceeds the GPU texture limit.")
        }
        self.init(size: PixelSize(width: Int(width), height: Int(height)), scale: scale, pixelOrigin: Vec2(x, y))
    }

    func pixelRect(_ bounds: Rect) -> Rect {
        Rect(x: (bounds.x - rect.x) * scale, y: (bounds.y - rect.y) * scale,
             width: bounds.width * scale, height: bounds.height * scale)
    }

    func pointInRaster(_ point: Vec2) -> Vec2 { (point - Vec2(rect.x, rect.y)) * scale }
}

/// The restriction of a 4×4 placement to its z=0 picture plane, including its projective divide.
struct PictureTransform {
    let matrix: simd_double3x3

    init(matrix: simd_double3x3) { self.matrix = matrix }

    init(_ transform: Matrix4, grid: RasterGrid) {
        let c = transform.columns
        let layer = simd_double3x3(SIMD3(c.0.x, c.0.y, c.0.w), SIMD3(c.1.x, c.1.y, c.1.w), SIMD3(c.3.x, c.3.y, c.3.w))
        let output = simd_double3x3(SIMD3(grid.scale, 0, 0), SIMD3(0, grid.scale, 0),
                                     SIMD3(-grid.rect.x * grid.scale, -grid.rect.y * grid.scale, 1))
        matrix = output * layer
    }

    var isProjective: Bool { matrix[0].z != 0 || matrix[1].z != 0 }

    var isInvertible: Bool { matrix.determinant.isFinite && abs(matrix.determinant) > 1e-16 }

    private func corners(_ rect: Rect) -> [SIMD3<Double>] {
        [matrix * SIMD3(rect.minX, rect.minY, 1), matrix * SIMD3(rect.maxX, rect.minY, 1),
         matrix * SIMD3(rect.minX, rect.maxY, 1), matrix * SIMD3(rect.maxX, rect.maxY, 1)]
    }

    func bounds(_ rect: Rect, clippedTo limit: Rect) -> Rect {
        if !isProjective {
            let w = matrix[2].z
            guard w > 1e-8 else { return .zero }
            let x = Vec2(matrix[0].x, matrix[0].y), y = Vec2(matrix[1].x, matrix[1].y)
            let origin = (x * rect.x + y * rect.y + Vec2(matrix[2].x, matrix[2].y)) / w
            let right = x * (rect.width / w), down = y * (rect.height / w)
            let lo = origin + simd_min(right, .zero) + simd_min(down, .zero)
            let size = simd_abs(right) + simd_abs(down)
            return Rect(x: lo.x, y: lo.y, width: size.x, height: size.y).expanded(by: 1).intersection(limit)
        }
        let points = corners(rect)
        if points.allSatisfy({ $0.z <= 1e-8 }) { return .zero }
        guard points.allSatisfy({ $0.z > 1e-8 }) else { return limit }
        let first = points[0]
        var lo = Vec2(first.x, first.y) / first.z, hi = lo
        for p in points.dropFirst() {
            let xy = Vec2(p.x, p.y) / p.z
            lo = simd_min(lo, xy)
            hi = simd_max(hi, xy)
        }
        return Rect(x: lo.x, y: lo.y, width: hi.x - lo.x, height: hi.y - lo.y).expanded(by: 1).intersection(limit)
    }

    /// Largest sampled projected scale along each texture axis. The affine case is exact.
    func density(in rect: Rect) -> Vec2 {
        let m = matrix
        if m[0].z == 0, m[1].z == 0 {
            return Vec2(simd_length(Vec2(m[0].x, m[0].y)), simd_length(Vec2(m[1].x, m[1].y))) / abs(m[2].z)
        }
        var result = Vec2.zero
        for p in corners(rect) where p.z > 1e-10 {
            let pos = Vec2(p.x, p.y) / p.z
            let dx = (Vec2(m[0].x, m[0].y) - pos * m[0].z) / p.z
            let dy = (Vec2(m[1].x, m[1].y) - pos * m[1].z) / p.z
            result = simd_max(result, Vec2(simd_length(dx), simd_length(dy)))
        }
        return result
    }

    func inverseUV(of rect: Rect) -> simd_double3x3 {
        if !isProjective, matrix[0].y == 0, matrix[1].x == 0 {
            let x = 1 / (matrix[0].x * rect.width), y = 1 / (matrix[1].y * rect.height), w = 1 / matrix[2].z
            return simd_double3x3(SIMD3(x, 0, 0), SIMD3(0, y, 0),
                                  SIMD3(-matrix[2].x * x * w - rect.x * w / rect.width,
                                        -matrix[2].y * y * w - rect.y * w / rect.height, w))
        }
        let local = simd_double3x3(SIMD3(1 / rect.width, 0, 0), SIMD3(0, 1 / rect.height, 0),
                                   SIMD3(-rect.x / rect.width, -rect.y / rect.height, 1))
        return local * matrix.inverse
    }
}

func rasterScale(for bounds: Rect, density: Double) -> Double {
    if density == 1, max(bounds.width, bounds.height) <= 16_382 { return 1 }
    let requested = max(1.0 / 64, min(256, density))
    // Subtract roundoff at exact powers (e.g. sqrt(2) squared).
    let step = pow(2, ceil(2 * log2(requested) - 1e-10) / 2)
    return min(step, 16_382 / max(bounds.width, bounds.height, 1))
}

/// Reuse one backing while an animated raster's logical bounds move by a few texels.
/// Small glyphs share a 64-pixel minimum class and large rasters grow in powers of two.
func vectorStorageSize(_ size: PixelSize) -> PixelSize {
    func axis(_ value: Int) -> Int {
        1 << (Int.bitWidth - (max(64, value) - 1).leadingZeroBitCount)
    }
    return PixelSize(width: axis(size.width), height: axis(size.height))
}
