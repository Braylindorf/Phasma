// OWNER: Timeline workstream. Names, numbers and SF Symbols rasterised once with Core Text into one
// alpha-only texture (shelf packing), so a frame draws text as tinted quads and lays out nothing. Adapted
// from Kinema's timeline label atlas. Values that change on every frame (the numbers in value fields, the
// ruler's labels) are drawn character by character from single-character entries, so a scrub rasterises
// nothing new.
import AppKit
import CoreText
import Metal

@MainActor
final class LabelAtlas {
    enum Style: Hashable {
        /// Layer names (11 pt medium).
        case name
        /// Property names and menus (11 pt regular).
        case body
        /// Column headers and group names (11 pt semibold).
        case heading
        /// Numbers: value fields, timecode, ruler labels (11 pt monospaced digits). Drawn per character.
        case data
        /// Small numbers (10 pt monospaced digits): ruler labels, the layer number.
        case small
        /// An SF Symbol at a point size.
        case symbol(CGFloat)

        func font(scale: CGFloat) -> NSFont {
            switch self {
            case .name: NSFont.systemFont(ofSize: 11 * scale, weight: .medium)
            case .body: NSFont.systemFont(ofSize: 11 * scale, weight: .regular)
            case .heading: NSFont.systemFont(ofSize: 11 * scale, weight: .semibold)
            case .data: NSFont.monospacedDigitSystemFont(ofSize: 11 * scale, weight: .regular)
            case .small: NSFont.monospacedDigitSystemFont(ofSize: 10 * scale, weight: .regular)
            case .symbol(let size): NSFont.systemFont(ofSize: size * scale)
            }
        }
    }

    struct Key: Hashable {
        var text: String
        var style: Style
        /// Device pixels per point, ×100 (so the key is exact).
        var scale: Int
        /// Truncation width in device pixels (0 = none).
        var maxWidth: Int
    }

    struct Entry {
        /// Texture coordinates.
        var uv: SIMD4<Float>
        /// Size in device pixels (one pixel of padding on every side).
        var width: Float
        var height: Float
        /// Distance from the entry's top to the text baseline, device pixels.
        var baseline: Float
        /// How far the pen moves after this text, device pixels.
        var advance: Float
    }

    static let width = 2048
    static let height = 2048
    let texture: (any MTLTexture)?
    private var entries: [Key: Entry] = [:]
    private var cursorX = 0
    private var cursorY = 0
    private var rowHeight = 0
    /// Bumps when the atlas is cleared.
    private(set) var generation = 0
    private(set) var rasterizedCount = 0

    init(device: any MTLDevice) {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: Self.width, height: Self.height, mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        texture = device.makeTexture(descriptor: descriptor)
    }

    /// The entry for `text`, rasterising it on first use. `maxWidth` (device pixels) truncates with an
    /// ellipsis. Nil when it can't be drawn.
    func entry(_ text: String, style: Style, scale: CGFloat, maxWidth: CGFloat = 0) -> Entry? {
        let key = Key(text: text, style: style, scale: Int((scale * 100).rounded()), maxWidth: max(Int(maxWidth.rounded(.down)), 0))
        if let entry = entries[key] { return entry }
        return rasterize(key, scale: scale)
    }

    /// The width `text` takes in device pixels (per character for `.data` and `.small`).
    func measure(_ text: String, style: Style, scale: CGFloat) -> CGFloat {
        if style == .data || style == .small {
            var width: CGFloat = 0
            for character in text { width += CGFloat(entry(String(character), style: style, scale: scale)?.advance ?? 0) }
            return width
        }
        return CGFloat(entry(text, style: style, scale: scale)?.advance ?? 0)
    }

    func reset() {
        entries.removeAll(keepingCapacity: true)
        cursorX = 0
        cursorY = 0
        rowHeight = 0
        generation += 1
    }

    private func rasterize(_ key: Key, scale: CGFloat) -> Entry? {
        guard let texture else { return nil }
        let image: Raster?
        if case .symbol(let size) = key.style { image = Self.renderSymbol(key.text, pointSize: size * scale) }
        else { image = Self.renderText(key.text, font: key.style.font(scale: scale), maxWidth: key.maxWidth) }
        guard let image, image.width > 0, image.height > 0, image.width <= Self.width else { return nil }
        if cursorX + image.width > Self.width {
            cursorX = 0
            cursorY += rowHeight + 1
            rowHeight = 0
        }
        if cursorY + image.height > Self.height { reset() }
        let x = cursorX, y = cursorY
        image.bytes.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            texture.replace(region: MTLRegionMake2D(x, y, image.width, image.height), mipmapLevel: 0, withBytes: base, bytesPerRow: image.width)
        }
        cursorX += image.width + 1
        rowHeight = max(rowHeight, image.height)
        let w = Float(Self.width), h = Float(Self.height)
        let entry = Entry(uv: SIMD4(Float(x) / w, Float(y) / h, Float(x + image.width) / w, Float(y + image.height) / h),
                          width: Float(image.width), height: Float(image.height), baseline: Float(image.baseline), advance: Float(image.advance))
        entries[key] = entry
        rasterizedCount += 1
        return entry
    }

    private struct Raster {
        var bytes: [UInt8]
        var width: Int
        var height: Int
        var baseline: Int
        var advance: CGFloat
    }

    private static func renderText(_ text: String, font: NSFont, maxWidth: Int) -> Raster? {
        let attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white])
        var line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        var measured = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
        if maxWidth > 0, measured > CGFloat(maxWidth) {
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: [.font: font]))
            if let truncated = CTLineCreateTruncatedLine(line, Double(maxWidth), .end, ellipsis) {
                line = truncated
                measured = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            }
        }
        // A space measures but draws nothing: give it an empty entry of its width.
        let width = max(Int(ceil(measured)) + 2, 3)
        let height = Int(ceil(ascent + descent)) + 2
        guard height > 2 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height)
        let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.setFillColor(gray: 1, alpha: 1)
            context.setShouldSmoothFonts(false)
            context.textPosition = CGPoint(x: 1, y: ceil(descent) + 1)
            CTLineDraw(line, context)
            return true
        }
        guard ok else { return nil }
        return Raster(bytes: bytes, width: width, height: height, baseline: Int(ceil(ascent)) + 1, advance: measured)
    }

    private static func renderSymbol(_ name: String, pointSize: CGFloat) -> Raster? {
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else { return nil }
        let width = Int(ceil(image.size.width)) + 2
        let height = Int(ceil(image.size.height)) + 2
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            image.draw(in: NSRect(x: 1, y: 1, width: image.size.width, height: image.size.height))
            NSGraphicsContext.restoreGraphicsState()
            return true
        }
        guard drawn else { return nil }
        var alpha = [UInt8](repeating: 0, count: width * height)
        for index in 0..<(width * height) { alpha[index] = rgba[index * 4 + 3] }
        return Raster(bytes: alpha, width: width, height: height, baseline: height - 1, advance: CGFloat(width))
    }
}
