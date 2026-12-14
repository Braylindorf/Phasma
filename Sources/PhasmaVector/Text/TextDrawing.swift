import Foundation
import PhasmaCore

enum TextDrawing {
    static func draw(_ text: SampledText, rasterDensity: Double = 1) -> DrawList {
        let data = TextLayout.cached(text.document)
        let layout = data.layout
        let glyphs = layout.glyphs
        guard !glyphs.isEmpty else { return .empty }
        let (placements, clippedLines) = computePlacements(text, data: data, trackClips: true)

        let outline = TextOutline(text.outline)
        let accents = outline.drawsAccent ? outline.strokes(for: data, opacities: placements.map(\.opacity)) : nil
        var writer = TextGlyphWriter(capacity: glyphs.count)
        if clippedLines.contains(true) {
            let rects = clipRects(layout, clippedLines: clippedLines)
            var start = glyphs.startIndex
            while start < glyphs.endIndex {
                let line = glyphs[start].line
                var end = start + 1
                while end < glyphs.endIndex && glyphs[end].line == line { end += 1 }
                if clippedLines[line] {
                    writer.flushBlur()
                    var lineWriter = TextGlyphWriter(capacity: end - start)
                    for i in start..<end {
                        lineWriter.append(glyphs[i], placements[i], outline: outline, accent: accents?[i], rasterDensity: rasterDensity)
                    }
                    lineWriter.flushBlur()
                    let bounds = lineWriter.list.bounds.intersection(rects[line])
                    if !bounds.isEmpty {
                        writer.list.nodes.append(.clipped(rect: rects[line], children: lineWriter.list.nodes))
                        writer.list.bounds = writer.list.bounds.union(bounds)
                    }
                } else {
                    for i in start..<end {
                        writer.append(glyphs[i], placements[i], outline: outline, accent: accents?[i], rasterDensity: rasterDensity)
                    }
                }
                start = end
            }
        } else {
            for i in glyphs.indices {
                writer.append(glyphs[i], placements[i], outline: outline, accent: accents?[i], rasterDensity: rasterDensity)
            }
        }
        writer.flushBlur()
        return writer.list
    }

    static func computePlacements(_ text: SampledText, data: CachedTextLayout, trackClips: Bool) -> (placements: [Placement], clippedLines: [Bool]) {
        let layout = data.layout
        let glyphs = layout.glyphs
        let animators = text.animators.map(TextAnimation.init)
        var placements = glyphs.map { _ in Placement() }

        let canClip = trackClips && text.pathOptions == nil && animators.contains(where: \.clipsLine)
        var clippedLines = canClip ? [Bool](repeating: false, count: layout.lines.count) : []
        if !animators.isEmpty {
            var weights: [Double] = [], unitWeights: [Double] = []
            var amounts = [Double](repeating: 0, count: glyphs.count)
            var words: TextGroups?, lines: TextGroups?
            var groupTransforms: [GlyphAffine] = []
            var groupAmounts: [Double] = []
            for animator in animators {
                data.units.weights(for: animator.selectors, into: &weights, unitWeights: &unitWeights)
                for i in glyphs.indices { amounts[i] = mean(weights, over: data.intervals[i]) }
                let spacing = animator.spacing(glyphs: glyphs, amounts: amounts, lineFlushes: data.lineFlushes)
                let groups: TextGroups?
                switch animator.groupingID {
                case TextAnimatorGrouping.word:
                    if words == nil { words = TextGroups(data, byWord: true) }
                    groups = words
                case TextAnimatorGrouping.line:
                    if lines == nil { lines = TextGroups(data, byWord: false) }
                    groups = lines
                default: groups = nil
                }
                if let groups {
                    groupTransforms.removeAll(keepingCapacity: true)
                    groupAmounts.removeAll(keepingCapacity: true)
                    groupTransforms.reserveCapacity(groups.groups.count)
                    groupAmounts.reserveCapacity(groups.groups.count)
                    for group in groups.groups {
                        let index = group.representative
                        // If selector timing differs within a group, use the mean to move it as
                        // one piece. Appearance still uses each glyph's own combined weight.
                        let amount = mean(weights, over: group.units)
                        let pivot = placements[index].matrix.point(group.pivot)
                        groupAmounts.append(amount)
                        groupTransforms.append(animator.transform(amount, pivot: pivot, em: glyphs[index].style.fontSize))
                    }
                }
                for i in glyphs.indices {
                    let amount = amounts[i]
                    let glyph = glyphs[i]
                    let space = spacing?[i] ?? .zero
                    let group = groups?.membership[i] ?? -1
                    if group >= 0 {
                        placements[i].matrix = groupTransforms[group].composed(with: placements[i].matrix)
                        placements[i].matrix.translation += space
                    } else {
                        placements[i].applyTransform(animator, amount: amount, anchor: data.anchors[i], space: space,
                                                     em: glyph.style.fontSize)
                    }
                    placements[i].applyAppearance(animator, amount: amount, style: glyph.style)
                    if canClip && animator.clipsLine && (amount != 0 || (group >= 0 && groupAmounts[group] != 0)) {
                        clippedLines[glyph.line] = true
                    }
                }
            }
        }

        if let options = text.pathOptions,
           let path = TextPathPlacement(options, layout: layout, justification: text.document.justification) {
            let centers = layout.pathClusterCenters()
            var fractions: [Int: [Range<Int>: Double]] = [:]
            if options.forceAlignment {
                for (line, units) in centers {
                    let sorted = units.sorted { ($0.value.x, $0.key.lowerBound) < ($1.value.x, $1.key.lowerBound) }
                    fractions[line] = Dictionary(uniqueKeysWithValues: sorted.enumerated().map {
                        ($0.element.key, Double($0.offset) / Double(max(sorted.count - 1, 1)))
                    })
                }
            }
            for (i, glyph) in glyphs.enumerated() {
                let line = layout.lines[glyph.line]
                let pivot = centers[glyph.line]?[glyph.range] ?? glyph.origin
                guard let turn = path.transform(pivot: pivot, distanceFromStart: pivot.x - line.minX, line: line,
                                                forcedFraction: fractions[glyph.line]?[glyph.range]) else {
                    placements[i].opacity = 0
                    continue
                }
                placements[i].matrix = GlyphAffine(turn).composed(with: placements[i].matrix)
            }
        }
        return (placements, clippedLines)
    }

    static func contours(_ text: SampledText) -> BezierPath { TextContours.contours(text) }

    static func clipRects(_ layout: TextLayout, clippedLines: [Bool]) -> [Rect] {
        var rects = layout.lines.map { line in
            Rect(x: line.minX, y: line.baseline - line.ascent, width: line.maxX - line.minX, height: line.ascent + line.descent)
        }
        var sizes = [Double](repeating: 0, count: rects.count)
        var ink = [Rect](repeating: .zero, count: rects.count)
        for glyph in layout.glyphs {
            let line = glyph.line
            guard clippedLines[line] || (line > 0 && clippedLines[line - 1]) ||
                (line + 1 < rects.count && clippedLines[line + 1]) else { continue }
            sizes[line] = max(sizes[line], glyph.style.fontSize)
            ink[line] = ink[line].union(glyph.inkBounds)
            if let stroke = glyph.style.strokeColor, stroke.alpha > 0, glyph.style.strokeWidth > 0, !glyph.outline.isEmpty {
                let styled = TextContourGeometry.fullStroke(glyph.outline, width: glyph.style.strokeWidth)
                ink[line] = ink[line].union(styled.bounds)
            }
        }
        for i in rects.indices where clippedLines[i] {
            let expanded = rects[i].union(ink[i]).insetBy(-sizes[i] / 32)
            var top = expanded.minY, bottom = expanded.maxY
            if !ink[i].isEmpty {
                // When the ink itself overlaps, preserving the resting glyph takes precedence.
                if i > 0 && !ink[i - 1].isEmpty {
                    let midpoint = (ink[i - 1].maxY + ink[i].minY) / 2
                    top = max(top, min(midpoint, ink[i].minY))
                }
                if i + 1 < rects.count && !ink[i + 1].isEmpty {
                    let midpoint = (ink[i].maxY + ink[i + 1].minY) / 2
                    bottom = min(bottom, max(midpoint, ink[i].maxY))
                }
            }
            rects[i] = Rect(x: expanded.x, y: top, width: expanded.width, height: bottom - top)
        }
        return rects
    }
}

private struct TextGlyphWriter {
    var list = DrawList.empty
    private var blurred: [DrawNode] = []
    private var blurredBounds = Rect.zero
    private var blurredRange: Range<Int>?
    private var radius = Vec2.zero

    init(capacity: Int) { list.nodes.reserveCapacity(capacity) }

    mutating func flushBlur() {
        guard !blurred.isEmpty else { return }
        list.nodes.append(.blurred(radius: radius, children: blurred))
        let x = GaussianSupport.expansion(sigma: radius.x), y = GaussianSupport.expansion(sigma: radius.y)
        list.bounds = list.bounds.union(Rect(x: blurredBounds.x - x, y: blurredBounds.y - y,
                                            width: blurredBounds.width + 2 * x, height: blurredBounds.height + 2 * y))
        blurred = []
        blurredBounds = .zero
    }

    mutating func append(_ glyph: TextLayout.Glyph, _ placement: Placement, outline: TextOutline,
                         accent: TextContourGeometry.Stroke?, rasterDensity: Double) {
        guard placement.opacity > 0, !glyph.outline.isEmpty || glyph.isColorBitmap else { return }
        let fill = placement.fill ?? glyph.style.fillColor
        let stroke = placement.stroke ?? glyph.style.strokeColor
        let width = placement.strokeWidth ?? glyph.style.strokeWidth
        let fillAlpha = unit(fill?.alpha ?? 0) * outline.fillOpacity
        let drawsStroke = (stroke?.alpha ?? 0) > 0 && width > 0
        let drawsFill = fillAlpha > 0
        let drawsAccent = accent.map { !$0.path.isEmpty } ?? false
        let paintCount = (drawsFill ? 1 : 0) + (drawsStroke ? 1 : 0) + (drawsAccent ? 1 : 0)
        // With only one visible paint there is no overlap to isolate. This includes hollow
        // contours and stroked-only glyphs, even when an animator fades them per character.
        if !glyph.isColorBitmap && paintCount <= 1 {
            let part: (DrawFill, Rect)
            if drawsFill, let fill {
                let path = placement.transform(glyph.outline)
                part = (DrawFill(path: path, paint: .solid(fill.opaque), opacity: fillAlpha),
                        fillBounds(glyph, path: path, placement: placement))
            } else if drawsStroke, let stroke {
                let path = placement.transform(glyph.outline.stroked(width: width, join: .round))
                guard !path.isEmpty else { return }
                part = (DrawFill(path: path, paint: .solid(stroke.opaque), opacity: unit(stroke.alpha)), path.bounds)
            } else if drawsAccent, let accent {
                part = accentFill(accent, color: outline.color, placement: placement)
            } else { return }
            let (paint, bounds) = part
            var fill = paint
            fill.opacity *= placement.opacity
            let node = DrawNode.fill(fill)
            if placement.blur == .zero {
                flushBlur()
                list.nodes.append(node)
                list.bounds = list.bounds.union(bounds)
            } else {
                beginBlur(glyph, radius: placement.blur)
                blurred.append(node)
                blurredBounds = blurredBounds.union(bounds)
            }
            return
        }
        let picture = glyphPicture(glyph, placement, outline: outline, accent: accent, rasterDensity: rasterDensity,
                                   fill: fill, fillAlpha: fillAlpha, stroke: drawsStroke ? stroke : nil, strokeWidth: width)
        guard !picture.nodes.isEmpty else { return }
        if placement.blur == .zero {
            flushBlur()
            list.nodes.append(contentsOf: picture.nodes)
            list.bounds = list.bounds.union(picture.bounds)
        } else {
            beginBlur(glyph, radius: placement.blur)
            blurred.append(contentsOf: picture.nodes)
            blurredBounds = blurredBounds.union(picture.bounds)
        }
    }

    private mutating func beginBlur(_ glyph: TextLayout.Glyph, radius: Vec2) {
        if blurredRange != glyph.range || self.radius != radius { flushBlur() }
        blurredRange = glyph.range
        self.radius = radius
    }

    private func fillBounds(_ glyph: TextLayout.Glyph, path: BezierPath, placement: Placement) -> Rect {
        placement.matrix.isTranslation ? glyph.inkBounds.translated(by: placement.matrix.translation) : path.bounds
    }

    private func accentFill(_ accent: TextContourGeometry.Stroke, color: RGBAColor,
                            placement: Placement) -> (DrawFill, Rect) {
        let path = placement.transform(accent.path)
        let bounds = placement.matrix.isTranslation && placement.matrix.translation == .zero ? accent.bounds : path.bounds
        return (DrawFill(path: path, paint: .solid(color.opaque), opacity: unit(color.alpha)), bounds)
    }

    private func glyphPicture(_ glyph: TextLayout.Glyph, _ placement: Placement, outline: TextOutline,
                              accent: TextContourGeometry.Stroke?,
                              rasterDensity: Double, fill: RGBAColor?, fillAlpha: Double,
                              stroke: RGBAColor?, strokeWidth: Double) -> DrawList {
        if let colorGlyph = glyph.colorGlyph, outline.fillOpacity > 0, let image = colorGlyph.image(at: rasterDensity) {
            let bitmap = DrawImage(image: image, rect: glyph.inkBounds, transform: placement.matrix.transform,
                                   opacity: placement.opacity * outline.fillOpacity)
            return DrawList(nodes: [.image(bitmap)], bounds: bitmap.transform.boundingBox(of: bitmap.rect))
        }
        guard !glyph.outline.isEmpty else { return .empty }
        var fills: [DrawFill] = []
        var bounds = Rect.zero
        if let fill, fillAlpha > 0 {
            let path = placement.transform(glyph.outline)
            fills.append(DrawFill(path: path, paint: .solid(fill.opaque), opacity: fillAlpha))
            bounds = fillBounds(glyph, path: path, placement: placement)
        }
        if let stroke {
            let path = placement.transform(glyph.outline.stroked(width: strokeWidth, join: .round))
            if !path.isEmpty {
                let paint = DrawFill(path: path, paint: .solid(stroke.opaque), opacity: unit(stroke.alpha))
                if glyph.style.strokeOverFill { fills.append(paint) } else { fills.insert(paint, at: 0) }
                bounds = bounds.union(path.bounds)
            }
        }
        if let accent, !accent.path.isEmpty {
            let part = accentFill(accent, color: outline.color, placement: placement)
            fills.append(part.0)
            bounds = bounds.union(part.1)
        }
        // Both strokes follow this glyph's fill boundary, so visible paints can contribute to
        // the same pixel even with matching ink. Scaling alpha separately would scale the
        // source-over cross term twice. Keep that overlap inside the opacity group.
        if fills.count > 1 && placement.opacity < 1 {
            return DrawList(nodes: [.group(opacity: placement.opacity, blendMode: .normal, children: fills.map(DrawNode.fill))],
                            bounds: bounds)
        }
        let nodes = fills.map { fill in
            var fill = fill
            fill.opacity *= placement.opacity
            return DrawNode.fill(fill)
        }
        return DrawList(nodes: nodes, bounds: bounds)
    }
}

private func mean(_ weights: [Double], over range: Range<Int>) -> Double {
    if range.count == 1 { return weights[range.lowerBound] }
    return range.isEmpty ? 0 : weights[range].reduce(0, +) / Double(range.count)
}

private struct TextAnimation {
    let selectors: [SampledTextAnimator.Selector]
    let anchor: Vec2
    let anchorEm: Vec2
    let position: Vec2
    let positionEm: Vec2
    let groupingID: String
    let clipsLine: Bool
    let scale: Vec2
    let skew: Double
    let axis: Double
    let rotation: Double
    let opacity: Double
    let fill: RGBAColor?
    let stroke: RGBAColor?
    let strokeWidth: Double?
    let tracking: Double
    let lineSpacing: Vec2
    let blur: Vec2
    let hasLinearTransform: Bool

    init(_ animator: SampledTextAnimator) {
        let values = animator.values
        selectors = animator.selectors
        anchor = values["anchorPoint"]?.vec2 ?? .zero
        anchorEm = values["anchorPointEm"]?.vec2 ?? .zero
        position = values["position"]?.vec2 ?? .zero
        positionEm = values["positionEm"]?.vec2 ?? .zero
        groupingID = animator.groupingID
        clipsLine = animator.clipID == TextAnimatorClip.originalLine
        scale = (values["scale"]?.vec2 ?? Vec2(repeating: 100)) / 100 - Vec2(repeating: 1)
        skew = values["skew"]?.number ?? 0
        axis = values["skewAxis"]?.number ?? 0
        rotation = values["rotation"]?.number ?? 0
        opacity = (values["opacity"]?.number ?? 100) / 100 - 1
        fill = values["fillColor"]?.color
        stroke = values["strokeColor"]?.color
        strokeWidth = values["strokeWidth"]?.number
        tracking = (values["tracking"]?.number ?? 0) / 1000
        lineSpacing = values["lineSpacing"]?.vec2 ?? .zero
        blur = values["blur"]?.vec2 ?? .zero
        hasLinearTransform = scale != .zero || skew != 0 || rotation != 0
    }

    func transform(_ amount: Double, pivot: Vec2, em: Double, space: Vec2 = .zero) -> GlyphAffine {
        let travel = positionEm == .zero ? position : position + positionEm * em
        if hasLinearTransform && amount != 0 {
            let anchor = pivot + (self.anchor + anchorEm * em) * amount
            return GlyphAffine(vectorTransform(anchor: anchor, position: anchor + travel * amount + space,
                                               scale: Vec2(repeating: 1) + scale * amount,
                                               skew: skew * amount, axis: axis, rotation: rotation * amount))
        }
        var affine = GlyphAffine()
        affine.translation = amount == 0 ? space : travel * amount + space
        return affine
    }

    func spacing(glyphs: [TextLayout.Glyph], amounts: [Double], lineFlushes: [Double]) -> [Vec2]? {
        guard tracking != 0 || lineSpacing != .zero else { return nil }
        let lineCount = lineFlushes.count
        var lineAmounts = [Double](repeating: 0, count: lineCount)
        var counts = [Int](repeating: 0, count: lineCount)
        var lineGrowth = [Double](repeating: 0, count: lineCount)
        var accumulated = [Vec2](repeating: .zero, count: glyphs.count)
        var gaps = 0.0, previousLine = -1
        var previous: Range<Int>?
        var nextGap = 0.0
        for i in glyphs.indices {
            let glyph = glyphs[i]
            if glyph.line != previousLine {
                gaps = 0
                nextGap = 0
                previousLine = glyph.line
                previous = nil
            }
            if glyph.range != previous {
                gaps += nextGap
                let weighted = amounts[i]
                nextGap = tracking * weighted * glyph.style.fontSize
                lineAmounts[glyph.line] += weighted
                counts[glyph.line] += 1
                previous = glyph.range
            }
            accumulated[i].x = gaps
            if !glyph.outline.isEmpty || glyph.isColorBitmap { lineGrowth[glyph.line] = gaps }
        }
        var offsets = [Vec2](repeating: .zero, count: lineCount)
        var offset = Vec2.zero
        for line in 0..<lineCount {
            let flush = lineFlushes[line]
            // Preserve the visual alignment of each shaped line as its internal gaps change.
            // Horizontal line spacing indents left-aligned lines; a center/right edge stays fixed.
            offsets[line] = Vec2(flush == 0 ? offset.x : -flush * lineGrowth[line], offset.y)
            if counts[line] > 0 { offset += lineSpacing * (lineAmounts[line] / Double(counts[line])) }
        }
        for i in glyphs.indices { accumulated[i] += offsets[glyphs[i].line] }
        return accumulated
    }
}

struct Placement {
    var matrix = GlyphAffine()
    var opacity = 1.0
    var blur = Vec2.zero
    var fill: RGBAColor?
    var stroke: RGBAColor?
    var strokeWidth: Double?

    fileprivate mutating func applyTransform(_ animator: TextAnimation, amount: Double, anchor: Vec2, space: Vec2, em: Double) {
        if amount == 0 { matrix.translation += space; return }
        let pivot = animator.hasLinearTransform ? matrix.point(anchor) : .zero
        matrix = animator.transform(amount, pivot: pivot, em: em, space: space).composed(with: matrix)
    }

    fileprivate mutating func applyAppearance(_ animator: TextAnimation, amount: Double, style: TextStyle) {
        if amount == 0 { return }
        opacity *= unit(1 + animator.opacity * amount)
        let radius = animator.blur * amount
        blur += Vec2(radius.x.isFinite ? max(0, radius.x) : 0, radius.y.isFinite ? max(0, radius.y) : 0)
        if let target = animator.fill { fill = interpolateColor(fill ?? style.fillColor ?? .clear, target, amount) }
        if let target = animator.stroke { stroke = interpolateColor(stroke ?? style.strokeColor ?? .clear, target, amount) }
        if let target = animator.strokeWidth {
            let source = strokeWidth ?? style.strokeWidth
            strokeWidth = max(0, source + (target - source) * amount)
        }
    }

    func transform(_ outline: BezierPath) -> BezierPath {
        if matrix.isTranslation { return outline.translated(by: matrix.translation) }
        return outline.mappedVertices {
            PathVertex(matrix.point($0.point), inTangent: matrix.vector($0.inTangent), outTangent: matrix.vector($0.outTangent))
        }
    }
}

struct GlyphAffine {
    var x = Vec2(1, 0)
    var y = Vec2(0, 1)
    var translation = Vec2.zero

    init() {}

    init(_ matrix: Matrix4) {
        let m = matrix.affine2D
        x = Vec2(m.a, m.b)
        y = Vec2(m.c, m.d)
        translation = Vec2(m.tx, m.ty)
    }

    var transform: Matrix4 {
        Matrix4(SIMD4(x.x, x.y, 0, 0), SIMD4(y.x, y.y, 0, 0), SIMD4(0, 0, 1, 0),
                SIMD4(translation.x, translation.y, 0, 1))
    }

    var isTranslation: Bool { x == Vec2(1, 0) && y == Vec2(0, 1) }

    func vector(_ p: Vec2) -> Vec2 { x * p.x + y * p.y }
    func point(_ p: Vec2) -> Vec2 { vector(p) + translation }

    func composed(with previous: GlyphAffine) -> GlyphAffine {
        if isTranslation {
            var result = previous
            result.translation += translation
            return result
        }
        var result = self
        result.x = vector(previous.x)
        result.y = vector(previous.y)
        result.translation = point(previous.translation)
        return result
    }
}

private func interpolateColor(_ a: RGBAColor, _ b: RGBAColor, _ amount: Double) -> RGBAColor {
    var mixed = a.mixed(with: b, amount)
    mixed.alpha = unit(mixed.alpha)
    return mixed
}
