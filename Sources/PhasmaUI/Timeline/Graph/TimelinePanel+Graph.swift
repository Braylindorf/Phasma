// OWNER: Timeline workstream. The graph editor in the time area: the selected properties' value or speed
// curves (sampled from `AnimatedProperty.value(at:)` / `velocity(at:)` through `GraphModel`), their keys
// as points, the Bézier handles of selected keys, a transform box around a selection, the value axis for
// each scale and a legend. Hold segments draw as steps; curves outside the keys draw dashed at their held
// value.
import AppKit
import PhasmaCore

/// What the graph shows for one frame, kept while nothing it depends on changes.
struct GraphContent {
    var items: [GraphProperty]
    var geometry: GraphGeometry

    /// The item a key belongs to, by its layer and property path (stable across filtering and
    /// reordering, unlike an index into `items`).
    func item(_ key: KeyframeLocator) -> GraphProperty? {
        items.first { $0.layerID == key.layerID && $0.path == key.path }
    }
}

extension TimelinePanelView {
    var graphPlot: CGRect { rowsBand.insetBy(dx: 0, dy: 14) }

    /// The graph's properties and geometry now (nil with the graph editor off or no composition).
    func graphContent() -> GraphContent? {
        guard showsGraphEditor, let composition = shownComposition else { return nil }
        let items = GraphModel.properties(in: composition, selection: shownSelection, rows: rows, mode: graphMode)
        let key = GraphFitKey(items: items.map { GraphFitKey.Item(property: $0.property, startTime: $0.startTime, speed: $0.showsSpeed, unit: $0.spec.unit) })
        let ranges: [GraphScaleKey: ClosedRange<Double>]
        if let graphRanges {
            ranges = graphRanges
        } else if let cached = graphFitCache, cached.key == key {
            ranges = cached.ranges
        } else {
            ranges = GraphModel.fittedRanges(items, layout: metrics)
            graphFitCache = (key, ranges)
        }
        return GraphContent(items: items, geometry: GraphGeometry(layout: metrics, plot: graphPlot, ranges: ranges))
    }

    func buildGraph(_ w: inout SceneWriter, composition: Composition, palette p: TimelinePalette) {
        guard let content = graphContent() else { return }
        let plot = content.geometry.plot
        let items = content.items.filter(\.isGraphable)
        if items.isEmpty {
            let message = content.items.isEmpty ? "Select a property with keyframes to see its graph." : "These properties have no graph (only numbers do)."
            w.text(message, style: .body, in: CGRect(x: 0, y: rowsBand.midY - 10, width: timeWidth, height: 20), color: p.muted, alignment: .center)
            return
        }
        drawGraphGrid(&w, content: content, composition: composition, palette: p)
        let keySelection = displayedKeySelection
        let selectedLocators = Set(keySelection.map { KeyframeLocator(layerID: $0.address.layerID, path: $0.address.path, keyframeID: $0.keyframeID) })
        // Curves.
        for (p_, item) in items.enumerated() {
            guard let first = item.property.keyframes.first, let last = item.property.keyframes.last else { continue }
            let keyedStart = item.startTime + first.time, keyedEnd = item.startTime + last.time
            let times = GraphModel.sampleTimes(item, layout: metrics, step: 2)
            for dimension in item.dimensions {
                let color = curveColor(item, dimension: dimension, property: p_, count: items.count, palette: p)
                var previous: CGPoint?
                var dashIndex = 0
                for time in times {
                    let point = CGPoint(x: metrics.x(for: time), y: content.geometry.y(GraphModel.sample(item, dimension: dimension, at: time), item.scaleKey))
                    defer { previous = point }
                    guard let from = previous else { continue }
                    let outside = time <= keyedStart || time > keyedEnd
                    if outside {
                        dashIndex += 1
                        if dashIndex % 3 == 0 { continue }
                    }
                    w.line(from: from, to: point, color: color, width: Theme.Timeline.graphCurveWidth, alpha: outside ? 0.55 : 1)
                }
            }
        }
        // Handles of selected keys, then the points.
        let handles = GraphModel.handles(items, geometry: content.geometry, onlyFor: selectedLocators)
        for handle in handles {
            w.line(from: handle.anchor, to: handle.point, color: p.graphHandle, width: 1, alpha: 0.7, layer: .over)
            w.square(center: handle.point, size: Theme.Timeline.graphHandleSize, fill: p.graphHandle, stroke: p.timeBackground, strokeWidth: 1, round: true)
        }
        for point in GraphModel.points(items, geometry: content.geometry) {
            let color = curveColor(items[point.property], dimension: point.dimension, property: point.property, count: items.count, palette: p)
            let selected = selectedLocators.contains(point.key)
            let size = Theme.Timeline.graphPointSize
            if selected { w.square(center: point.point, size: size, fill: p.fg, stroke: color, strokeWidth: 1.5) }
            else { w.square(center: point.point, size: size, fill: p.timeBackground, stroke: color, strokeWidth: 1.5) }
        }
        if let box = graphTransformBox(content: content, selection: selectedLocators) {
            w.frame(box, color: p.fg, width: 1, alpha: 0.6, layer: .over)
            for handle in transformBoxHandles(box) {
                w.square(center: handle.center, size: 7, fill: p.surface, stroke: p.fg, strokeWidth: 1)
            }
        }
        drawCurveLabels(&w, items: items, geometry: content.geometry, palette: p)
        drawGraphLegend(&w, items: items, plot: plot, palette: p)
    }

    private func drawGraphGrid(_ w: inout SceneWriter, content: GraphContent, composition: Composition, palette p: TimelinePalette) {
        let range = metrics.visibleRange
        let first = max(rate.frameIndex(at: max(range.start, .zero)) - 1, 0)
        let last = min(rate.frameIndex(at: range.end) + 1, composition.frameCount)
        if last >= first {
            for tick in RulerScale.ticks(frames: first...last, pointsPerSecond: pointsPerSecond, rate: rate) where tick.isMajor {
                w.hairline(x: metrics.x(for: rate.time(ofFrame: tick.frame)), from: rowsBand.minY, to: rowsBand.maxY, color: p.gridLine)
            }
        }
        // One value axis per scale (unit, and value or speed), side by side from the left edge, each as
        // wide as its widest label: nice steps (1, 2, 5 × 10ⁿ) about 40 points apart.
        let axes = graphAxes(content: content) { w.measure($0, style: .small) }
        for (index, axis) in axes.enumerated() {
            for label in axis.labels {
                if index == 0 { w.hairline(y: label.y, from: 0, to: timeWidth, color: label.isZero ? p.lineStrong : p.gridLine) }
                // A backing only as wide as the label, so curves stay visible beside it.
                w.rect(label.backing, fill: p.timeBackground, radius: 2, alpha: 0.7, layer: .over)
                w.text(label.text, style: .small, in: label.textRect, color: p.muted, layer: .over)
            }
        }
    }

    /// One value axis of the graph: its scale, its column and its labels (time-canvas coordinates).
    struct GraphAxis: Equatable {
        struct Label: Equatable {
            var text: String
            var y: CGFloat
            var isZero: Bool
            /// Where the label's backing and text are drawn.
            var backing: CGRect
            var textRect: CGRect
        }
        var scale: GraphScaleKey
        var x: CGFloat
        var width: CGFloat
        var labels: [Label]
    }

    /// The graph's value axes: one per scale shown (a unit, as value or speed), laid out left to right
    /// in columns as wide as their widest label, so no two labels overlap. `measure` gives a label's width.
    func graphAxes(content: GraphContent, measure: (String) -> CGFloat) -> [GraphAxis] {
        let plot = content.geometry.plot
        let scales = Array(Set(content.items.filter(\.isGraphable).map(\.scaleKey))).sorted { ($0.suffix, $0.speed ? 1 : 0) < ($1.suffix, $1.speed ? 1 : 0) }
        var axes: [GraphAxis] = []
        var x: CGFloat = 0
        let height: CGFloat = 14, padding: CGFloat = 4
        for scale in scales {
            guard let valueRange = content.geometry.ranges[scale] else { continue }
            let step = Self.niceStep(for: (valueRange.upperBound - valueRange.lowerBound) * 40 / Double(max(plot.height, 1)))
            var entries: [(text: String, y: CGFloat, zero: Bool)] = []
            var value = (valueRange.lowerBound / step).rounded(.up) * step
            while value <= valueRange.upperBound, entries.count < 200 {
                entries.append((Self.axisLabel(value, step: step) + scale.suffix, content.geometry.y(value, scale), abs(value) < step * 1e-6))
                value += step
            }
            let width = (entries.map { measure($0.text) }.max() ?? 0) + padding * 2
            let labels = entries.map { entry in
                GraphAxis.Label(text: entry.text, y: entry.y, isZero: entry.zero,
                                backing: CGRect(x: x + 2, y: entry.y - height / 2, width: width - padding, height: height),
                                textRect: CGRect(x: x + padding, y: entry.y - height / 2, width: width - padding, height: height))
            }
            axes.append(GraphAxis(scale: scale, x: x, width: width, labels: labels))
            x += width + 2
        }
        return axes
    }

    private func drawGraphLegend(_ w: inout SceneWriter, items: [GraphProperty], plot: CGRect, palette p: TimelinePalette) {
        var x = timeWidth - Theme.space2
        let y = rowsBand.minY + 4
        for (index, item) in items.enumerated().reversed() {
            let label = "\(item.name)\(item.showsSpeed ? " (speed)" : "")"
            let width = min(w.measure(label, style: .body), 220)
            x -= width + 18
            let box = CGRect(x: x - 4, y: y, width: width + 22, height: 18)
            w.rect(box, fill: p.surface, radius: Theme.radiusSmall, alpha: 0.85, layer: .over)
            let swatch = curveColor(item, dimension: item.dimensions.first ?? nil, property: index, count: items.count, palette: p)
            w.rect(CGRect(x: x, y: y + 6, width: 10, height: 6), fill: swatch, radius: 2, layer: .over)
            w.text(label, style: .body, in: CGRect(x: x + 14, y: y, width: width + 4, height: 18), color: p.fg, layer: .over)
            x -= Theme.space2
        }
    }

    /// X, Y, Z (and W) in After Effects' red, green and blue; with several properties each starts one
    /// colour further on, so two properties' x curves never share a colour. X, Y and Z Position
    /// (separated) always take their axis's colour, as their dimensions would joined.
    func curveColor(_ item: GraphProperty, dimension: Int?, property: Int, count: Int, palette p: TimelinePalette) -> SIMD4<Float> {
        let all = p.graph + [p.graphSpeed]
        if let axis = item.positionDimension { return p.graphColor(dimension: axis) }
        guard count > 1 else { return dimension.map { p.graphColor(dimension: $0) } ?? p.graphSpeed }
        return all[((dimension ?? 0) + property * 2) % all.count]
    }

    /// With more than one curve, each is named at its right end (X, Y, Opacity…) in its colour, so a
    /// curve reads by its label as well as its colour. Labels that would overlap stack downwards.
    private func drawCurveLabels(_ w: inout SceneWriter, items: [GraphProperty], geometry: GraphGeometry, palette p: TimelinePalette) {
        let curves = items.enumerated().flatMap { index, item in item.dimensions.map { (index, item, $0) } }
        guard curves.count > 1 else { return }
        let layers = Set(items.map(\.layerID))
        // Axis letters alone where they can't be mistaken: one property, or Position's dimensions alone.
        let short = items.count == 1 || items.allSatisfy { $0.positionDimension != nil }
        let visible = metrics.visibleRange
        let height: CGFloat = 14, padding: CGFloat = 3
        var placed: [CGRect] = []
        for (index, item, dimension) in curves {
            guard let last = item.property.keyframes.last, let first = item.property.keyframes.first else { continue }
            let end = min(item.startTime + last.time, visible.end)
            guard end >= max(item.startTime + first.time, visible.start) else { continue }
            let name = item.curveName(dimension: dimension, short: short)
            let text = layers.count > 1 ? "\(layerName(item.layerID)) \(name)" : name
            let width = w.measure(text, style: .small) + padding * 2
            let anchor = CGPoint(x: metrics.x(for: end), y: geometry.y(GraphModel.sample(item, dimension: dimension, at: end), item.scaleKey))
            var rect = CGRect(x: min(anchor.x + 8, timeWidth - width - 4), y: anchor.y - height / 2, width: width, height: height)
            rect.origin.y = min(max(rect.minY, geometry.plot.minY), geometry.plot.maxY - height)
            while placed.contains(where: { $0.intersects(rect) }) { rect.origin.y += height + 1 }
            placed.append(rect)
            let color = curveColor(item, dimension: dimension, property: index, count: items.count, palette: p)
            w.rect(rect, fill: p.timeBackground, radius: 3, alpha: 0.85, layer: .over)
            w.text(text, style: .small, in: rect.insetBy(dx: padding, dy: 0), color: color, layer: .over)
        }
    }

    private func layerName(_ id: UUID) -> String { shownComposition?.layer(id)?.name ?? "" }

    static func niceStep(for raw: Double) -> Double {
        guard raw.isFinite, raw > 0 else { return 1 }
        let power = pow(10, floor(log10(raw)))
        let fraction = raw / power
        let nice: Double = fraction <= 1 ? 1 : fraction <= 2 ? 2 : fraction <= 5 ? 5 : 10
        return nice * power
    }

    static func axisLabel(_ value: Double, step: Double) -> String {
        let digits = max(0, min(4, Int(-floor(log10(step)))))
        return ValueFormat.fixed(value, digits)
    }

    // MARK: Transform box

    /// The box around the selected keys' points (two or more at different times).
    func graphTransformBox(content: GraphContent, selection: Set<KeyframeLocator>) -> CGRect? {
        let points = GraphModel.points(content.items.filter(\.isGraphable), geometry: content.geometry).filter { selection.contains($0.key) }
        guard points.count >= 2 else { return nil }
        var box = CGRect.null
        for point in points { box = box.union(CGRect(origin: point.point, size: .zero)) }
        guard box.width >= 1 || box.height >= 1 else { return nil }
        return box.insetBy(dx: -6, dy: -6)
    }

    enum TransformEdge: Hashable { case left, right, top, bottom }

    func transformBoxHandles(_ box: CGRect) -> [(edge: TransformEdge, center: CGPoint)] {
        [(.left, CGPoint(x: box.minX, y: box.midY)), (.right, CGPoint(x: box.maxX, y: box.midY)),
         (.top, CGPoint(x: box.midX, y: box.minY)), (.bottom, CGPoint(x: box.midX, y: box.maxY))]
    }
}

/// What the fitted value ranges depend on.
struct GraphFitKey: Equatable {
    struct Item: Equatable {
        var property: AnimatedProperty
        var startTime: MediaTime
        var speed: Bool
        var unit: PropertyUnit
    }
    var items: [Item]
}
