import PhasmaCore

extension TextLayout {
    /// Caret rectangle at a UTF-16 boundary. Offsets inside a composed character snap to its start.
    public func caretRect(at index: Int) -> Rect {
        guard let lineIndex = visualLineIndex(at: index) else { return .zero }
        let line = lines[lineIndex]
        let target = min(max(index, line.range.lowerBound), line.range.upperBound)
        let x = carets[lineIndex].last { $0.index <= target }?.x ?? line.minX
        return Rect(x: x, y: line.baseline - line.ascent, width: 1, height: line.ascent + line.descent)
    }

    /// Nearest caret in layer coordinates, returned as a UTF-16 offset into the original string.
    public func index(at point: Vec2) -> Int {
        guard !lines.isEmpty else { return 0 }
        var index = 0
        var best = Double.infinity
        for (i, line) in lines.enumerated() {
            let top = line.baseline - line.ascent, bottom = line.baseline + line.descent
            let distance = point.y < top ? top - point.y : max(0, point.y - bottom)
            // Prefer the line whose exact caret top was hit, even with tight leading.
            if point.y == top { index = i; break }
            if distance < best { best = distance; index = i }
        }
        return carets[index].min(by: { abs(point.x - $0.x) < abs(point.x - $1.x) })?.index ?? lines[index].range.lowerBound
    }

    /// A line's visible UTF-16 range at the given caret, excluding its hard terminator.
    public func lineRange(at index: Int) -> Range<Int>? {
        visualLineIndex(at: index).map { lines[$0].range }
    }

    /// The word containing the given UTF-16 index, using the system's word segmentation.
    public func wordRange(at index: Int) -> Range<Int>? {
        words.first { $0.contains(index) }
    }

    /// Visual selection rectangles in layer coordinates. Bidirectional selections can have
    /// several disjoint rectangles on one line.
    public func selectionRects(for range: Range<Int>) -> [Rect] {
        guard !range.isEmpty else { return [] }
        let selected = clusters.filter { $0.range.overlaps(range) }
            .sorted { $0.line == $1.line ? min($0.x0, $0.x1) < min($1.x0, $1.x1) : $0.line < $1.line }
        var rectangles: [Rect] = []
        var previousLine = -1
        for cluster in selected {
            let line = lines[cluster.line]
            let lo = min(cluster.x0, cluster.x1), hi = max(cluster.x0, cluster.x1)
            if previousLine == cluster.line, let previous = rectangles.last, lo <= previous.maxX + 1e-6 {
                rectangles[rectangles.count - 1].width = max(previous.maxX, hi) - previous.minX
            } else {
                rectangles.append(Rect(x: lo, y: line.baseline - line.ascent, width: hi - lo, height: line.ascent + line.descent))
            }
            previousLine = cluster.line
        }
        return rectangles
    }

    /// The visual line for a UTF-16 index, preferring the next line at a soft wrap.
    public func visualLineIndex(at index: Int) -> Int? {
        let clamped = min(max(index, 0), length)
        return lines.lastIndex { $0.range.lowerBound <= clamped } ?? lines.indices.first
    }
}
