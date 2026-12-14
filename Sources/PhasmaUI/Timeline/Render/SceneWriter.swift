// OWNER: Timeline workstream. The timeline's colours resolved for one appearance (as premultiplied-ready
// sRGB vectors, adapted from Kinema's `TimelinePalette`), and a small writer that appends shapes and text
// to a `TimelineScene` in point coordinates — the scene builders draw only through it.
import AppKit
import PhasmaCore
import simd

struct TimelinePalette {
    var outlineBackground, outlineLayerRow, timeBackground, layerLane, gridLine: SIMD4<Float>
    var line, lineStrong, surface, fg, muted, accent, onAccent, danger, ok: SIMD4<Float>
    var barText, keyFill, keyStroke, keySummary, workArea, shade: SIMD4<Float>
    var cacheCached, cacheReduced, cacheUnverified, snap, marquee, pickWhip: SIMD4<Float>
    var graph: [SIMD4<Float>]
    var graphSpeed, graphHandle, playhead, waveform: SIMD4<Float>
    var labels: [SIMD4<Float>]
    var isDark: Bool

    init(appearance: NSAppearance) {
        func c(_ color: NSColor) -> SIMD4<Float> { Self.vector(color, appearance) }
        outlineBackground = c(Theme.NS.outlineBackground)
        outlineLayerRow = c(Theme.NS.outlineLayerRow)
        timeBackground = c(Theme.NS.timelineBackground)
        layerLane = c(Theme.NS.layerLane)
        gridLine = c(Theme.NS.gridLine)
        line = c(Theme.NS.line)
        lineStrong = c(Theme.NS.lineStrong)
        surface = c(Theme.NS.surface)
        fg = c(Theme.NS.fg)
        muted = c(Theme.NS.muted)
        accent = c(Theme.NS.accent)
        onAccent = c(Theme.NS.onAccent)
        danger = c(Theme.NS.danger)
        ok = c(Theme.NS.ok)
        barText = c(Theme.NS.barText)
        keyFill = c(Theme.NS.keyFill)
        keyStroke = c(Theme.NS.keyStroke)
        keySummary = c(Theme.NS.keySummary)
        workArea = c(Theme.NS.workArea)
        shade = c(Theme.NS.outsideShade)
        cacheCached = c(Theme.NS.cacheCached)
        cacheReduced = c(Theme.NS.cacheReduced)
        cacheUnverified = c(Theme.NS.cacheUnverified)
        snap = c(Theme.NS.snapLine)
        marquee = c(Theme.NS.marquee)
        pickWhip = c(Theme.NS.pickWhip)
        graph = [c(Theme.NS.graphX), c(Theme.NS.graphY), c(Theme.NS.graphZ), c(Theme.NS.graphW)]
        graphSpeed = c(Theme.NS.graphSpeed)
        graphHandle = c(Theme.NS.graphHandle)
        playhead = c(Theme.NS.playhead)
        waveform = c(Theme.NS.waveform)
        labels = LabelColor.allCases.map { c(Theme.NS.label($0)) }
        isDark = appearance.isDark
    }

    func label(_ label: LabelColor) -> SIMD4<Float> {
        labels[LabelColor.allCases.firstIndex(of: label) ?? 0]
    }

    func graphColor(dimension: Int) -> SIMD4<Float> { graph[min(max(dimension, 0), graph.count - 1)] }

    static func vector(_ color: NSColor, _ appearance: NSAppearance) -> SIMD4<Float> {
        var resolved = SIMD4<Float>(0, 0, 0, 1)
        appearance.performAsCurrentDrawingAppearance {
            if let srgb = color.usingColorSpace(.sRGB) {
                resolved = SIMD4(Float(srgb.redComponent), Float(srgb.greenComponent), Float(srgb.blueComponent), Float(srgb.alphaComponent))
            }
        }
        return resolved
    }
}

extension SIMD4 where Scalar == Float {
    /// Premultiplied, with `alpha` applied.
    func premultiplied(_ alpha: Float = 1) -> SIMD4<Float> {
        let a = w * alpha
        return SIMD4(x * a, y * a, z * a, a)
    }

    /// Mixed toward `other` by `amount` (0 = self).
    func mixed(_ other: SIMD4<Float>, _ amount: Float) -> SIMD4<Float> { self + (other - self) * amount }
}

/// Appends to a scene in points; converts to device pixels with `scale`.
struct SceneWriter {
    enum Layer { case under, over }

    var scene: TimelineScene
    let scale: CGFloat
    let atlas: LabelAtlas
    /// The canvas, in points (the default clip).
    let bounds: CGRect
    var clip: CGRect

    init(scene: TimelineScene, scale: CGFloat, atlas: LabelAtlas, bounds: CGRect) {
        self.scene = scene
        self.scale = scale
        self.atlas = atlas
        self.bounds = bounds
        clip = bounds
    }

    private func px(_ r: CGRect) -> SIMD4<Float> {
        SIMD4(Float(r.minX * scale), Float(r.minY * scale), Float(r.maxX * scale), Float(r.maxY * scale))
    }

    private var clipVector: SIMD4<Float> { px(clip.intersection(bounds).standardized) }

    private mutating func append(_ shape: ShapeInstance, _ layer: Layer) {
        if layer == .under { scene.under.append(shape) } else { scene.over.append(shape) }
    }

    /// A rounded rect: `fill` inside, `stroke` (`strokeWidth` points) along its edge. Colours straight
    /// (not premultiplied); `alpha` multiplies both.
    mutating func rect(_ r: CGRect, fill: SIMD4<Float>, stroke: SIMD4<Float>? = nil, strokeWidth: CGFloat = 0, radius: CGFloat = 0,
                       alpha: Float = 1, layer: Layer = .under) {
        guard r.width > 0, r.height > 0, r.intersects(clip) else { return }
        let radiusPx = min(radius, min(r.width, r.height) / 2) * scale
        append(ShapeInstance(rect: px(r), fill: fill.premultiplied(alpha), stroke: (stroke ?? fill).premultiplied(alpha), clip: clipVector,
                             radius: Float(radiusPx), strokeWidth: Float(strokeWidth * scale), kind: ShapeInstance.Kind.roundedRect.rawValue), layer)
    }

    /// A rectangle's outline only.
    mutating func frame(_ r: CGRect, color: SIMD4<Float>, width: CGFloat = 1, radius: CGFloat = 0, alpha: Float = 1, layer: Layer = .under) {
        rect(r, fill: SIMD4(0, 0, 0, 0), stroke: color, strokeWidth: width, radius: radius, alpha: alpha, layer: layer)
    }

    /// A line `width` points wide with round ends.
    mutating func line(from a: CGPoint, to b: CGPoint, color: SIMD4<Float>, width: CGFloat = 1, alpha: Float = 1, layer: Layer = .under) {
        let half = width * scale / 2
        let box = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        guard box.insetBy(dx: -width, dy: -width).intersects(clip) else { return }
        append(ShapeInstance(rect: px(box), fill: color.premultiplied(alpha), stroke: color.premultiplied(alpha), clip: clipVector,
                             line: SIMD4(Float(a.x * scale), Float(a.y * scale), Float(b.x * scale), Float(b.y * scale)),
                             kind: ShapeInstance.Kind.segment.rawValue, halfWidth: Float(half)), layer)
    }

    /// A pixel-crisp vertical or horizontal hairline (a filled rect one device pixel wide).
    mutating func hairline(x: CGFloat, from y0: CGFloat, to y1: CGFloat, color: SIMD4<Float>, alpha: Float = 1, layer: Layer = .under) {
        let snapped = (x * scale).rounded(.down) / scale
        rect(CGRect(x: snapped, y: y0, width: 1 / scale, height: y1 - y0), fill: color, alpha: alpha, layer: layer)
    }

    mutating func hairline(y: CGFloat, from x0: CGFloat, to x1: CGFloat, color: SIMD4<Float>, alpha: Float = 1, layer: Layer = .under) {
        let snapped = (y * scale).rounded(.down) / scale
        rect(CGRect(x: x0, y: snapped, width: x1 - x0, height: 1 / scale), fill: color, alpha: alpha, layer: layer)
    }

    /// Diagonal stripes of `a` and `b` (period in points).
    mutating func hatched(_ r: CGRect, _ a: SIMD4<Float>, _ b: SIMD4<Float>, period: CGFloat = 6, radius: CGFloat = 0, alpha: Float = 1,
                          layer: Layer = .under) {
        guard r.width > 0, r.height > 0, r.intersects(clip) else { return }
        append(ShapeInstance(rect: px(r), fill: a.premultiplied(alpha), stroke: b.premultiplied(alpha), clip: clipVector,
                             line: SIMD4(Float(period * scale), 0, 0, 0), radius: Float(min(radius, min(r.width, r.height) / 2) * scale),
                             kind: ShapeInstance.Kind.hatched.rawValue), layer)
    }

    /// A key shape centred at `c`, `size` points across, optionally only the part inside `half`.
    mutating func keyShape(_ kind: ShapeInstance.Kind, center c: CGPoint, size: CGFloat, fill: SIMD4<Float>, stroke: SIMD4<Float>,
                           strokeWidth: CGFloat = 1, half: CGRect? = nil, layer: Layer = .over) {
        let r = CGRect(x: c.x - size / 2, y: c.y - size / 2, width: size, height: size)
        guard r.intersects(clip) else { return }
        let saved = clip
        if let half { clip = clip.intersection(half) }
        defer { clip = saved }
        guard !clip.isNull, clip.width > 0 else { return }
        let radius: CGFloat = kind == .roundedRect ? (size / 2) : kind == .hourglass ? size * 0.12 : 0
        append(ShapeInstance(rect: px(r), fill: fill.premultiplied(), stroke: stroke.premultiplied(), clip: clipVector,
                             radius: Float(radius * scale), strokeWidth: Float(strokeWidth * scale), kind: kind.rawValue), layer)
    }

    /// A square of side `size` (hold keys, graph points), optionally rounded to a circle.
    mutating func square(center c: CGPoint, size: CGFloat, fill: SIMD4<Float>, stroke: SIMD4<Float>, strokeWidth: CGFloat = 1,
                         round: Bool = false, half: CGRect? = nil, layer: Layer = .over) {
        let r = CGRect(x: c.x - size / 2, y: c.y - size / 2, width: size, height: size)
        guard r.intersects(clip) else { return }
        let saved = clip
        if let half { clip = clip.intersection(half) }
        defer { clip = saved }
        guard !clip.isNull, clip.width > 0 else { return }
        append(ShapeInstance(rect: px(r), fill: fill.premultiplied(), stroke: stroke.premultiplied(), clip: clipVector,
                             radius: Float((round ? size / 2 : 1) * scale), strokeWidth: Float(strokeWidth * scale),
                             kind: ShapeInstance.Kind.roundedRect.rawValue), layer)
    }

    // MARK: Text

    enum Alignment { case leading, center, trailing }

    /// Draws `text` with its baseline vertically centred on `rect`'s middle, aligned in `rect`, truncated
    /// with an ellipsis to `rect`'s width. Returns the drawn width in points.
    @discardableResult
    mutating func text(_ text: String, style: LabelAtlas.Style, in rect: CGRect, color: SIMD4<Float>, alignment: Alignment = .leading,
                       alpha: Float = 1, layer: Layer = .under) -> CGFloat {
        guard !text.isEmpty, rect.width > 2, rect.intersects(clip) else { return 0 }
        if style == .data || style == .small { return characters(text, style: style, in: rect, color: color, alignment: alignment, alpha: alpha, layer: layer) }
        guard let entry = atlas.entry(text, style: style, scale: scale, maxWidth: rect.width * scale) else { return 0 }
        let width = CGFloat(entry.width) / scale, height = CGFloat(entry.height) / scale
        let x: CGFloat
        switch alignment {
        case .leading: x = rect.minX - 1 / scale
        case .center: x = rect.midX - width / 2
        case .trailing: x = rect.maxX - width + 1 / scale
        }
        let y = ((rect.midY - height / 2) * scale).rounded() / scale
        sprite(entry, at: CGPoint(x: (x * scale).rounded() / scale, y: y), color: color, alpha: alpha, layer: layer)
        return CGFloat(entry.advance) / scale
    }

    /// Per-character text (numbers that change often): each character's entry is made once.
    private mutating func characters(_ text: String, style: LabelAtlas.Style, in rect: CGRect, color: SIMD4<Float>, alignment: Alignment,
                                     alpha: Float, layer: Layer) -> CGFloat {
        let total = atlas.measure(text, style: style, scale: scale) / scale
        var x: CGFloat
        switch alignment {
        case .leading: x = rect.minX
        case .center: x = rect.midX - total / 2
        case .trailing: x = rect.maxX - total
        }
        x = (x * scale).rounded() / scale
        let saved = clip
        clip = clip.intersection(rect.insetBy(dx: -1, dy: -2))
        defer { clip = saved }
        guard !clip.isNull else { return 0 }
        for character in text {
            guard let entry = atlas.entry(String(character), style: style, scale: scale) else { continue }
            let height = CGFloat(entry.height) / scale
            let y = ((rect.midY - height / 2) * scale).rounded() / scale
            if character != " " { sprite(entry, at: CGPoint(x: x - 1 / scale, y: y), color: color, alpha: alpha, layer: layer) }
            x += CGFloat(entry.advance) / scale
        }
        return total
    }

    /// An SF Symbol centred at `c`.
    mutating func symbol(_ name: String, size: CGFloat = 11, center c: CGPoint, color: SIMD4<Float>, alpha: Float = 1, layer: Layer = .under) {
        guard let entry = atlas.entry(name, style: .symbol(size), scale: scale) else { return }
        let width = CGFloat(entry.width) / scale, height = CGFloat(entry.height) / scale
        sprite(entry, at: CGPoint(x: ((c.x - width / 2) * scale).rounded() / scale, y: ((c.y - height / 2) * scale).rounded() / scale),
               color: color, alpha: alpha, layer: layer)
    }

    private mutating func sprite(_ entry: LabelAtlas.Entry, at origin: CGPoint, color: SIMD4<Float>, alpha: Float, layer: Layer) {
        let x = Float(origin.x * scale), y = Float(origin.y * scale)
        let instance = SpriteInstance(rect: SIMD4(x, y, x + entry.width, y + entry.height), uv: entry.uv, color: color.premultiplied(alpha), clip: clipVector)
        if layer == .under { scene.underText.append(instance) } else { scene.overText.append(instance) }
    }

    /// Text width in points (for layout decisions while building).
    func measure(_ text: String, style: LabelAtlas.Style) -> CGFloat { atlas.measure(text, style: style, scale: scale) / scale }
}
