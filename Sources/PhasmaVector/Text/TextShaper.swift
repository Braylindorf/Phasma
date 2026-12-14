import CoreGraphics
import CoreText
import Foundation
import PhasmaCore

struct TextUnit: Sendable {
    let source: Range<Int>
    let shaped: Range<Int>
    let whitespace: Bool
}

struct EditingCluster: Sendable {
    let range: Range<Int>
    let line: Int
    let x0: Double
    let x1: Double
}

struct EditingCaret: Sendable {
    let index: Int
    let x: Double
}

struct TextShaper {
    let document: TextDocument
    private let attributed: NSAttributedString
    private let styles: [StyledRange]
    private let font: CTFont
    private let missingFonts: Set<String>
    private let input: [TextUnit]
    private let attributesText: NSString
    private let originalLength: Int

    private struct StyledRange {
        var range: Range<Int>
        let style: TextStyle
    }

    private struct FontResult {
        let font: CTFont
        let missing: Bool
    }

    private struct RawLine {
        let line: CTLine?
        let shaped: Range<Int>
        let endsParagraph: Bool
    }

    init(_ document: TextDocument) {
        self.document = document
        var missing: Set<String> = []
        var styled: [StyledRange] = []
        var input: [TextUnit] = []
        var pieces = ""
        var source = 0, shaped = 0, runIndex = 0
        let runs = document.runs.sorted { $0.location < $1.location }
        for character in document.text {
            let text = String(character)
            while runIndex < runs.count && Self.end(of: runs[runIndex]) <= source { runIndex += 1 }
            let style = runIndex < runs.count && runs[runIndex].location <= source ? runs[runIndex].style : document.style
            // Uppercasing an extended character can expand it (ß becomes SS). Keep
            // both the shaped and original range so glyphs and carets address the document.
            let transformed = style.allCaps ? text.uppercased() : text
            let length = text.utf16.count, transformedLength = transformed.utf16.count
            let range = shaped..<(shaped + transformedLength)
            if styled.last?.style == style {
                styled[styled.count - 1].range = styled[styled.count - 1].range.lowerBound..<range.upperBound
            } else {
                styled.append(StyledRange(range: range, style: style))
            }
            input.append(TextUnit(source: source..<(source + length), shaped: range, whitespace: character.isWhitespace))
            pieces += transformed
            source += length
            shaped += transformedLength
        }

        var fonts: [TextStyle: FontResult] = [:]
        func getFont(_ style: TextStyle) -> CTFont {
            if let existing = fonts[style] { return existing.font }
            let result = Self.font(for: style)
            fonts[style] = result
            if result.missing { missing.insert(style.fontName) }
            return result.font
        }
        let baseFont = getFont(document.style)
        let attributed = NSMutableAttributedString(string: pieces)
        for span in styled {
            let style = span.style
            let range = NSRange(location: span.range.lowerBound, length: span.range.count)
            attributed.addAttribute(NSAttributedString.Key(kCTFontAttributeName as String), value: getFont(style), range: range)
            attributed.addAttribute(NSAttributedString.Key(kCTLigatureAttributeName as String), value: 1, range: range)
            let tracking = style.tracking * style.fontSize * style.horizontalScale / 100_000
            if tracking.isFinite && tracking != 0 {
                attributed.addAttribute(NSAttributedString.Key(kCTKernAttributeName as String), value: tracking, range: range)
            }
        }
        self.input = input
        self.styles = styled
        self.attributed = attributed
        self.attributesText = pieces as NSString
        self.originalLength = source
        self.missingFonts = missing
        self.font = baseFont
    }

    func layout() -> TextLayout {
        var lineFlushes: [Double]?
        return layout(lineFlushes: &lineFlushes)
    }

    func layout(lineFlushes: inout [Double]?) -> TextLayout {
        var glyphs: [TextLayout.Glyph] = [], lines: [TextLayout.Line] = []
        var carets: [[EditingCaret]] = [], clusters: [EditingCluster] = []
        glyphs.reserveCapacity(input.count)
        clusters.reserveCapacity(input.count)
        var bounds: Rect?
        let box = document.boxSize
        var baseline = 0.0
        var previousLeading = 0.0
        for raw in breakLines() {
            var line = raw.line
            let alignment = document.justification
            if let box, let current = line,
               alignment == .justifyAll || (!raw.endsParagraph && (alignment == .justifyLastLeft
                   || alignment == .justifyLastCenter || alignment == .justifyLastRight)) {
                line = CTLineCreateJustifiedLine(current, 1, box.x) ?? current
            }
            var ascent: CGFloat = 0, descent: CGFloat = 0
            var width = 0.0
            if let line {
                width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
                if box != nil { width -= CTLineGetTrailingWhitespaceWidth(line) }
            }
            let range = sourceRange(raw.shaped)
            let units = input[unitIndex(at: raw.shaped.lowerBound)..<unitIndex(at: raw.shaped.upperBound)]
            let runStyles = stylesOnLine(start: raw.shaped.lowerBound, end: raw.shaped.upperBound)
            let leading = runStyles.reduce(0) { max($0, Self.leading($1)) }
            // Include run baseline shifts in line metrics. A raised (positive)
            // run extends above the baseline, and a lowered one extends below it.
            if let runs = line.flatMap({ CTLineGetGlyphRuns($0) as? [CTRun] }), !runs.isEmpty {
                for run in runs {
                    let span = CTRunGetStringRange(run)
                    let style = style(at: span.location)
                    var a: CGFloat = 0, d: CGFloat = 0
                    _ = CTRunGetTypographicBounds(run, CFRange(location: 0, length: 0), &a, &d, nil)
                    let shift = style.baselineShift.isFinite ? style.baselineShift : 0
                    ascent = max(ascent, a + shift)
                    descent = max(descent, d - shift)
                }
            } else {
                ascent = CTFontGetAscent(font)
                descent = CTFontGetDescent(font)
            }
            if lines.isEmpty {
                baseline = box == nil ? 0 : ascent
            } else {
                baseline += previousLeading
            }
            if let box, (!box.y.isFinite || baseline + descent > box.y + 1e-6) { break }
            let flush: Double = switch alignment {
            case .center: 0.5
            case .right: 1
            case .justifyLastCenter: raw.endsParagraph ? 0.5 : 0
            case .justifyLastRight: raw.endsParagraph ? 1 : 0
            default: 0
            }
            let x = ((box?.x ?? 0) - width) * flush
            let number = lines.count
            lines.append(TextLayout.Line(range: range, baseline: baseline, minX: x, maxX: x + width,
                                         ascent: ascent, descent: descent))
            lineFlushes?.append(flush)
            previousLeading = leading
            let rectangle = Rect(x: x, y: baseline - ascent, width: max(0, width), height: ascent + descent)
            bounds = bounds.map { unionLineBoxes($0, rectangle) } ?? rectangle

            var positions: [Int: Double] = [:]
            if let line {
                let order = extractGlyphs(line, x: x, y: baseline, lineIndex: number, into: &glyphs)
                var visual = 0
                for unit in units {
                    while visual < order.count && order[visual].range.upperBound <= unit.shaped.lowerBound { visual += 1 }
                    let run = visual < order.count ? order[visual] : nil
                    let left = caretX(unit.shaped.lowerBound, line: line, origin: x, inside: run)
                    let right = caretX(unit.shaped.upperBound, line: line, origin: x, inside: run)
                    clusters.append(EditingCluster(range: unit.source, line: number, x0: left, x1: right))
                    positions[unit.source.lowerBound] = left
                    positions[unit.source.upperBound] = right
                }
            }
            if positions.isEmpty { positions[range.lowerBound] = x }
            carets.append(disambiguatedCarets(positions))
        }
        var words: [Range<Int>] = []
        document.text.enumerateSubstrings(in: document.text.startIndex..<document.text.endIndex, options: .byWords) { _, range, _, _ in
            let ns = NSRange(range, in: document.text)
            words.append(ns.location..<(ns.location + ns.length))
        }
        return TextLayout(glyphs: glyphs, lines: lines, bounds: bounds ?? .zero, missingFonts: missingFonts,
                          clusters: clusters, carets: carets, units: input, words: words, length: originalLength)
    }

    private func breakLines() -> [RawLine] {
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        var lines: [RawLine] = []
        var paragraph = 0
        func appendParagraph(endingAt end: Int) {
            var start = paragraph
            if start == end {
                lines.append(RawLine(line: nil, shaped: start..<end, endsParagraph: true))
                return
            }
            while start < end {
                var next = end
                if let box = document.boxSize {
                    guard box.x.isFinite && box.x > 0 else { break }
                    let suggested = CTTypesetterSuggestLineBreak(typesetter, start, box.x)
                    next = min(end, start + suggested)
                    let i = unitIndex(at: next)
                    if i < input.count && (next <= start || input[i].shaped.lowerBound < next) {
                        next = min(input[i].shaped.upperBound, end)
                    }
                }
                ActivityCounters.record(.textShaping)
                let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: next - start))
                lines.append(RawLine(line: line, shaped: start..<next, endsParagraph: next == end))
                start = next
            }
        }
        for unit in input where unit.whitespace {
            let c = attributesText.character(at: unit.shaped.lowerBound)
            if CharacterSet.newlines.contains(Unicode.Scalar(c) ?? " ") {
                appendParagraph(endingAt: unit.shaped.lowerBound)
                paragraph = unit.shaped.upperBound
            }
        }
        appendParagraph(endingAt: attributesText.length)
        return lines
    }

    private struct RunSpan {
        let range: Range<Int>
        let minX: Double
        let maxX: Double
        let rtl: Bool
        /// The leading edge of each glyph cluster by its first string index, taken from the glyphs
        /// as drawn, so a caret sits exactly where its glyph starts (kerning included).
        let edges: [Int: Double]
    }

    private func extractGlyphs(_ line: CTLine, x: Double, y: Double, lineIndex: Int,
                               into glyphs: inout [TextLayout.Glyph]) -> [RunSpan] {
        var output: [RunSpan] = []
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let attribute = attributes[kCTFontAttributeName],
                  CFGetTypeID(attribute as CFTypeRef) == CTFontGetTypeID() else { continue }
            let font = attribute as! CTFont // Checked Core Foundation's runtime type above.
            let count = CTRunGetGlyphCount(run)
            let all = CFRange(location: 0, length: count)
            let span = CTRunGetStringRange(run)
            guard count > 0, span.location >= 0 else { continue }
            var fallbackGlyphs: [CGGlyph] = [], fallbackPositions: [CGPoint] = []
            var fallbackAdvances: [CGSize] = [], fallbackIndices: [CFIndex] = []
            let glyphData = CTRunGetGlyphsPtr(run)
            let positionData = CTRunGetPositionsPtr(run)
            let advanceData = CTRunGetAdvancesPtr(run)
            let indexData = CTRunGetStringIndicesPtr(run)
            if glyphData == nil {
                fallbackGlyphs = Array(repeating: 0, count: count)
                CTRunGetGlyphs(run, all, &fallbackGlyphs)
            }
            if positionData == nil {
                fallbackPositions = Array(repeating: .zero, count: count)
                CTRunGetPositions(run, all, &fallbackPositions)
            }
            if advanceData == nil {
                fallbackAdvances = Array(repeating: .zero, count: count)
                CTRunGetAdvances(run, all, &fallbackAdvances)
            }
            if indexData == nil {
                fallbackIndices = Array(repeating: 0, count: count)
                CTRunGetStringIndices(run, all, &fallbackIndices)
            }
            let indices = indexData.map { Array(UnsafeBufferPointer(start: $0, count: count)) } ?? fallbackIndices
            let starts = Set(indices).sorted()
            var ends: [Int: Int] = [:]
            for i in starts.indices { ends[starts[i]] = i + 1 < starts.count ? starts[i + 1] : span.location + span.length }
            var minX = Double.infinity, maxX = -Double.infinity
            let rtl = CTRunGetStatus(run).contains(.rightToLeft)
            var edges: [Int: Double] = [:]
            let fontKey = OutlineKey(font: font)
            for i in 0..<count {
                let index = indices[i]
                guard index >= 0, index < attributesText.length else { continue }
                let style = style(at: index)
                let position = positionData?[i] ?? fallbackPositions[i]
                let advance = Double((advanceData?[i] ?? fallbackAdvances[i]).width)
                let origin = Vec2(x + position.x, y - position.y - (style.baselineShift.isFinite ? style.baselineShift : 0))
                let cached = GlyphOutlines.outline(glyphData?[i] ?? fallbackGlyphs[i], font: font, key: fontKey,
                                                   bold: style.fauxBold, italic: style.fauxItalic)
                let range = sourceRange(index..<max(index + 1, ends[index] ?? index + 1))
                var glyph = TextLayout.Glyph(outline: cached.path.translated(by: origin), range: range, style: style,
                                             line: lineIndex, origin: origin, advance: advance)
                glyph.isColorBitmap = cached.color
                glyph.inkBounds = cached.bounds.translated(by: origin)
                if cached.color {
                    let id = glyphData?[i] ?? fallbackGlyphs[i]
                    glyph.colorGlyph = ColorGlyph(glyph: id, font: font, key: fontKey.contentKey(id, bold: false, italic: false),
                                                  bounds: cached.bounds)
                }
                glyphs.append(glyph)
                let edge = rtl ? origin.x + advance : origin.x
                edges[index] = edges[index].map { rtl ? max($0, edge) : min($0, edge) } ?? edge
                minX = min(minX, origin.x, origin.x + advance)
                maxX = max(maxX, origin.x, origin.x + advance)
            }
            if minX.isFinite {
                output.append(RunSpan(range: span.location..<(span.location + span.length), minX: minX,
                                      maxX: maxX, rtl: rtl, edges: edges))
            }
        }
        return output.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private func caretX(_ index: Int, line: CTLine, origin: Double, inside run: RunSpan?) -> Double {
        if let run {
            if index == run.range.lowerBound { return run.rtl ? run.maxX : run.minX }
            if index == run.range.upperBound { return run.rtl ? run.minX : run.maxX }
            if let edge = run.edges[index] { return edge }
        }
        return origin + CTLineGetOffsetForStringIndex(line, index, nil)
    }

    private func disambiguatedCarets(_ positions: [Int: Double]) -> [EditingCaret] {
        var used: [Double: Int] = [:]
        return positions.sorted(by: { $0.key < $1.key }).map { index, x in
            let duplicate = used[x, default: 0]
            used[x] = duplicate + 1
            // At a BiDi boundary multiple logical positions can share one visual edge.
            // A subpixel affinity makes each addressable without changing glyph layout.
            return EditingCaret(index: index, x: x + Double(duplicate) * 0.0001)
        }
    }

    private func unitIndex(at position: Int) -> Int {
        var lo = 0, hi = input.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if input[mid].shaped.upperBound <= position { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private func sourceRange(_ range: Range<Int>) -> Range<Int> {
        let i = unitIndex(at: range.lowerBound)
        guard i < input.count else { return originalLength..<originalLength }
        let start = input[i].source.lowerBound
        if range.isEmpty { return start..<start }
        let last = min(unitIndex(at: range.upperBound - 1), input.count - 1)
        return start..<input[last].source.upperBound
    }

    private func style(at index: Int) -> TextStyle {
        let i = styleIndex(at: index)
        return i < styles.count ? styles[i].style : document.style
    }

    private func stylesOnLine(start: Int, end: Int) -> [TextStyle] {
        let i = styleIndex(at: start)
        let j = max(i, styleIndex(at: max(end - 1, start)))
        return i < styles.count ? styles[i...min(j, styles.count - 1)].map(\.style) : [document.style]
    }

    private func styleIndex(at index: Int) -> Int {
        var lo = 0, hi = styles.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if styles[mid].range.upperBound <= index { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private static func font(for style: TextStyle) -> FontResult {
        let size = style.fontSize.isFinite ? min(max(style.fontSize, 0.5), 100_000) : 72
        let requested = CTFontCreateWithName(style.fontName as CFString, size, nil)
        let postScript = CTFontCopyPostScriptName(requested) as String
        let family = CTFontCopyFamilyName(requested) as String
        let available = postScript.caseInsensitiveCompare(style.fontName) == .orderedSame
            || family.caseInsensitiveCompare(style.fontName) == .orderedSame
        let font = available ? requested : CTFontCreateUIFontForLanguage(.system, size, nil) ?? requested
        let sx = style.horizontalScale.isFinite ? style.horizontalScale / 100 : 1
        let sy = style.verticalScale.isFinite ? style.verticalScale / 100 : 1
        if sx == 1 && sy == 1 { return FontResult(font: font, missing: !available) }
        var transform = CGAffineTransform(scaleX: sx, y: sy)
        return FontResult(font: CTFontCreateCopyWithAttributes(font, size, &transform, nil), missing: !available)
    }

    private static func leading(_ style: TextStyle) -> Double {
        if let fixed = style.leading, fixed.isFinite { return max(fixed, 0.001) }
        return style.fontSize.isFinite ? max(style.fontSize * 1.2, 0.001) : 86.4
    }

    private static func end(of run: TextStyleRun) -> Int {
        let (value, overflow) = run.location.addingReportingOverflow(max(run.length, 0))
        return overflow ? Int.max : value
    }
}

struct OutlineKey {
    private let fontKey: ContentHasher

    init(font: CTFont) {
        var hash = ContentHasher()
        hash.combine(CTFontCopyPostScriptName(font) as String)
        hash.combine(CTFontGetSize(font))
        let m = CTFontGetMatrix(font)
        for value in [m.a, m.b, m.c, m.d, m.tx, m.ty] { hash.combine(value) }
        fontKey = hash
    }

    func contentKey(_ glyph: CGGlyph, bold: Bool, italic: Bool) -> ContentKey {
        var hash = fontKey
        hash.combine(Int(glyph))
        hash.combine(bold)
        hash.combine(italic)
        return hash.finalize()
    }
}

private enum GlyphOutlines {
    struct Outline: Sendable {
        let path: BezierPath
        let color: Bool
        let bounds: Rect
    }

    static let cache = TextCache<Outline>(maximum: 8 * 1024 * 1024)

    static func outline(_ glyph: CGGlyph, font: CTFont, key: OutlineKey, bold: Bool, italic: Bool) -> Outline {
        let key = key.contentKey(glyph, bold: bold, italic: italic)
        if let outline = cache.value(for: key) { return outline }
        let hasColorTables = CTFontGetSymbolicTraits(font).rawValue & (1 << 13) != 0
        var transform = CGAffineTransform(a: 1, b: 0, c: italic ? 0.22 : 0, d: -1, tx: 0, ty: 0)
        var path = CTFontCreatePathForGlyph(font, glyph, &transform).map(BezierPath.init(cgPath:)) ?? .empty
        if bold && !path.isEmpty { path = path.emboldened(by: CTFontGetSize(font) * 0.018) }
        let color = path.isEmpty && hasColorTables
        var bounds = path.bounds
        if color {
            var id = glyph
            let rect = CTFontGetBoundingRectsForGlyphs(font, .horizontal, &id, nil, 1)
            if rect.width > 0, rect.height > 0, !rect.isInfinite {
                bounds = Rect(x: rect.minX, y: -rect.maxY, width: rect.width, height: rect.height)
            }
        }
        let result = Outline(path: path, color: color, bounds: bounds)
        cache.store(result, for: key, bytes: 256 + path.vertexCount * MemoryLayout<PathVertex>.stride + path.contours.count * 64)
        return result
    }
}

extension Rect {
    func translated(by delta: Vec2) -> Rect { Rect(x: x + delta.x, y: y + delta.y, width: width, height: height) }
}

private func unionLineBoxes(_ a: Rect, _ b: Rect) -> Rect {
    let x = min(a.minX, b.minX), y = min(a.minY, b.minY)
    return Rect(x: x, y: y, width: max(a.maxX, b.maxX) - x, height: max(a.maxY, b.maxY) - y)
}
