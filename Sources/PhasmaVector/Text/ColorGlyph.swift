import CoreGraphics
import CoreText
import PhasmaCore

/// Core Text fonts are immutable and can be used concurrently. The cached images are immutable too.
struct ColorGlyph: @unchecked Sendable {
    let glyph: CGGlyph
    let font: CTFont
    let key: ContentKey
    let bounds: Rect

    private static let cache = TextCache<Bitmap>(maximum: 8 * 1024 * 1024)

    private struct Bitmap: @unchecked Sendable {
        let image: CGImage
    }

    func image(at density: Double) -> CGImage? {
        guard !bounds.isEmpty else { return nil }
        // Bound a single glyph's allocation even for extreme document sizes or export scales.
        let scale = min(density.isFinite && density > 0 ? density : 1, 1024 / max(bounds.width, bounds.height))
        var hasher = ContentHasher()
        hasher.combine(key)
        hasher.combine(scale)
        let bitmapKey = hasher.finalize()
        if let bitmap = Self.cache.value(for: bitmapKey) { return bitmap.image }
        let width = max(1, Int(ceil(bounds.width * scale)))
        let height = max(1, Int(ceil(bounds.height * scale)))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: Double(width) / bounds.width, y: Double(height) / bounds.height)
        var glyph = glyph
        var origin = CGPoint(x: -bounds.minX, y: bounds.maxY)
        CTFontDrawGlyphs(font, &glyph, &origin, 1, context)
        guard let image = context.makeImage() else { return nil }
        Self.cache.store(Bitmap(image: image), for: bitmapKey, bytes: image.bytesPerRow * image.height)
        return image
    }
}
