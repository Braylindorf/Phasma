import CoreVideo
import Foundation
import ImageIO
import PhasmaCore

/// A local translation refinement around Vision's accepted rectangle. Vision still supplies the
/// search location, scale, confidence and loss detection. A poorly matched template leaves its
/// estimate alone, so a subject that changes shape or rotates can still be followed.
struct TrackRefinement {
    private struct Tap {
        let x: Int
        let y: Int
        var value: Double
    }

    private let taps: [Tap]
    private let energy: Double
    private let centerFraction: Vec2
    private let orientation: CGImagePropertyOrientation
    private let size: Vec2
    private static let radius = 5

    init?(_ frame: VideoFrame, region: Rect, displaySize: PixelSize, orientation: CGImagePropertyOrientation) {
        self.orientation = orientation
        size = Vec2(Double(frame.size.width), Double(frame.size.height))
        let display = Vec2(Double(displaySize.width), Double(displaySize.height))
        let center = Self.encoded(region.center / display, orientation) * size
        let cornerA = Self.encoded(Vec2(region.minX, region.minY) / display, orientation) * size
        let cornerB = Self.encoded(Vec2(region.maxX, region.maxY) / display, orientation) * size
        let width = abs(cornerA.x - cornerB.x), height = abs(cornerA.y - cornerB.y)
        guard width >= 8, height >= 8 else { return nil }
        let origin = Vec2(center.x.rounded(.down), center.y.rounded(.down))
        centerFraction = center - origin
        guard var samples = Self.read(frame, body: { luma -> [Tap] in
            // Sample the interior of the seed box on a fixed grid, regardless of its pixel size.
            // Avoid the outer edge, which can include moving background.
            let cols = min(16, Int(width)), rows = min(16, Int(height))
            var result: [Tap] = []
            for row in 0..<rows {
                let dy = Int(((Double(row) + 0.5) / Double(rows) - 0.5) * height * 0.9)
                for col in 0..<cols {
                    let dx = Int(((Double(col) + 0.5) / Double(cols) - 0.5) * width * 0.9)
                    let x = Int(origin.x) + dx, y = Int(origin.y) + dy
                    guard x >= 0, y >= 0, x < frame.size.width, y < frame.size.height else { continue }
                    result.append(Tap(x: dx, y: dy, value: luma(x, y)))
                }
            }
            return result
        }), !samples.isEmpty else { return nil }
        let average = samples.reduce(0) { $0 + $1.value } / Double(samples.count)
        var sumSquares = 0.0
        for index in samples.indices {
            samples[index].value -= average
            sumSquares += samples[index].value * samples[index].value
        }
        guard sumSquares >= 36 * Double(samples.count) else { return nil }
        taps = samples
        energy = sumSquares
    }

    func center(in frame: VideoFrame, near displayCenter: Vec2, displaySize: PixelSize) -> Vec2? {
        guard frame.size.width == Int(size.x), frame.size.height == Int(size.y) else { return nil }
        let display = Vec2(Double(displaySize.width), Double(displaySize.height))
        let encoded = Self.encoded(displayCenter / display, orientation) * size - centerFraction
        guard encoded.x.isFinite, encoded.y.isFinite else { return nil }
        let px = Int(encoded.x.rounded()), py = Int(encoded.y.rounded())
        let radius = Self.radius
        return Self.read(frame) { luma -> Vec2? in
            let side = 2 * radius + 1
            var scores = [Double](repeating: -1, count: side * side)
            var best = -1.0
            var peakX = 0, peakY = 0
            // Zero-mean normalised cross-correlation (Lewis, Vision Interface 1995, §2).
            // https://scribblethink.org/Work/nvisionInterface/nip.pdf
            for dy in -radius...radius {
                let y = py + dy
                for dx in -radius...radius {
                    let x = px + dx
                    var sum = 0.0, squared = 0.0, dot = 0.0
                    var inside = true
                    for tap in taps {
                        let i = x + tap.x, j = y + tap.y
                        guard i >= 0, j >= 0, i < Int(size.x), j < Int(size.y) else { inside = false; break }
                        let value = luma(i, j)
                        sum += value
                        squared += value * value
                        dot += value * tap.value
                    }
                    let variance = squared - sum * sum / Double(taps.count)
                    guard inside, variance > 0 else { continue }
                    let score = dot / sqrt(variance * energy)
                    scores[(dy + radius) * side + dx + radius] = score
                    if score > best || (score == best && dx * dx + dy * dy < peakX * peakX + peakY * peakY) {
                        best = score
                        peakX = dx
                        peakY = dy
                    }
                }
            }
            // A strong peak with neighbours on all sides is required before refining.
            guard best >= 0.82, abs(peakX) < radius, abs(peakY) < radius else { return nil }
            let index = (peakY + radius) * side + peakX + radius
            func offset(_ before: Double, _ after: Double) -> Double {
                let curvature = before - 2 * best + after
                return curvature < -1e-10 ? max(-0.5, min(0.5, 0.5 * (before - after) / curvature)) : 0
            }
            let point = Vec2(Double(px + peakX) + offset(scores[index - 1], scores[index + 1]),
                             Double(py + peakY) + offset(scores[index - side], scores[index + side])) + centerFraction
            return Self.display(point / size, orientation) * display
        } ?? nil
    }

    private static func encoded(_ point: Vec2, _ orientation: CGImagePropertyOrientation) -> Vec2 {
        switch orientation {
        case .right: Vec2(point.y, 1 - point.x)
        case .left: Vec2(1 - point.y, point.x)
        case .down: Vec2(1 - point.x, 1 - point.y)
        default: point
        }
    }

    private static func display(_ point: Vec2, _ orientation: CGImagePropertyOrientation) -> Vec2 {
        switch orientation {
        case .right: encoded(point, .left)
        case .left: encoded(point, .right)
        default: encoded(point, orientation)
        }
    }

    private static func read<T>(_ frame: VideoFrame, body: ((Int, Int) -> Double) -> T) -> T? {
        let pixels = frame.pixelBuffer
        guard CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        if CVPixelBufferGetPlaneCount(pixels) > 0 {
            guard let address = CVPixelBufferGetBaseAddressOfPlane(pixels, 0) else { return nil }
            let bytes = address.assumingMemoryBound(to: UInt8.self)
            let stride = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
            switch frame.pixelFormat {
            case PixelFormats.yuv8: return body { x, y in Double(bytes[y * stride + x]) }
            case PixelFormats.yuv10: return body { x, y in Double(bytes[y * stride + x * 2 + 1]) }
            default: return nil
            }
        }
        guard frame.pixelFormat == PixelFormats.bgra8, let address = CVPixelBufferGetBaseAddress(pixels) else { return nil }
        let bytes = address.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(pixels)
        return body { x, y in
            let p = bytes + y * stride + x * 4
            return Double(29 * Int(p[0]) + 150 * Int(p[1]) + 77 * Int(p[2])) / 256
        }
    }
}
