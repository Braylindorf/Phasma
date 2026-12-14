// OWNER: Interface workstream (A1). Styling part of a text: the Character panel's changes while text is
// being typed in the viewer apply to the selected range only, splitting and merging style runs.
import PhasmaCore

extension TextDocument {
    /// Applies `body` to the style of every UTF-16 unit in `range`, splitting runs at its ends and
    /// merging neighbours that end up alike. A range covering the whole text (or an empty one) changes
    /// the document's style and every run, as styling the layer does.
    public mutating func restyle(_ range: Range<Int>, _ body: (inout TextStyle) -> Void) {
        let count = text.utf16.count
        let lower = min(max(range.lowerBound, 0), count), upper = min(max(range.upperBound, 0), count)
        if lower >= upper || (lower == 0 && upper == count) {
            body(&style)
            for i in runs.indices { body(&runs[i].style) }
            return
        }
        var cuts: Set<Int> = [0, count, lower, upper]
        for run in runs {
            cuts.insert(min(max(run.location, 0), count))
            cuts.insert(min(max(run.location + run.length, 0), count))
        }
        let edges = cuts.sorted()
        var result: [TextStyleRun] = []
        for (a, b) in zip(edges, edges.dropFirst()) where b > a {
            var segment = runs.first { $0.location <= a && a < $0.location + $0.length }?.style ?? style
            if a >= lower && b <= upper { body(&segment) }
            guard segment != style else { continue }
            if let last = result.last, last.location + last.length == a, last.style == segment {
                result[result.count - 1].length += b - a
            } else {
                result.append(TextStyleRun(location: a, length: b - a, style: segment))
            }
        }
        runs = result
    }
}
