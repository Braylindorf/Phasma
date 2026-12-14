// OWNER: Timeline workstream. What is under a point, computed from the same geometry the canvases draw
// with (`TimelineLayout`, `OutlineColumns`, `ValueFieldLayout`, `GraphModel`), so a click lands on exactly
// what is drawn there.
import CoreGraphics
import Foundation
import PhasmaCore

enum ColumnEdge: Hashable { case name, mode, parent }
enum ZoomPart: Hashable { case start, end, body, track }
enum WorkAreaPart: Hashable { case start, end, body }
enum BarPart: Hashable { case body, start, end, slip }

enum TimelineHit: Equatable {
    case nothing
    case divider
    // The outline
    case columnEdge(ColumnEdge)
    case columnHeader
    case layerSwitch(row: Int, TimelineSwitch)
    case twirl(row: Int)
    case label(row: Int)
    case layerName(row: Int)
    case blendMode(row: Int)
    case preserveTransparency(row: Int)
    case matteMenu(row: Int)
    case matteWhip(row: Int)
    case parentMenu(row: Int)
    case parentWhip(row: Int)
    case timing(row: Int, column: Int)
    case groupControl(row: Int)
    case maskMode(row: Int)
    case maskInvert(row: Int)
    case stopwatch(row: Int)
    /// −1 previous key, 0 add or remove the key at the playhead, 1 next key.
    case navigator(row: Int, step: Int)
    case value(row: Int, ValueField)
    case expressionSwitch(row: Int)
    case expressionWhip(row: Int)
    case outlineRow(row: Int)
    case outlineEmpty
    // The time area
    case workArea(WorkAreaPart)
    case compMarker(UUID)
    case ruler
    case zoomBar(ZoomPart)
    case key(row: Int, KeyframeRef)
    /// A summary key on a layer or group row: every key of that row at `time`.
    case summaryKey(row: Int, time: MediaTime)
    case bar(row: Int, BarPart)
    case layerMarker(row: Int, UUID)
    case expressionText(row: Int)
    case timeRow(row: Int)
    /// A sequence selector's window on its row: its body (Offset) or an end (Duration).
    case sequenceWindow(row: Int, SequenceWindowPart)
    case timeEmpty
    // The graph editor
    case graphHandle(GraphHandle)
    case graphPoint(GraphPoint)
    case graphBox(TimelinePanelView.TransformEdge)
    case graphEmpty

    var row: Int? {
        switch self {
        case .layerSwitch(let r, _), .twirl(let r), .label(let r), .layerName(let r), .blendMode(let r), .preserveTransparency(let r),
             .matteMenu(let r), .matteWhip(let r), .parentMenu(let r), .parentWhip(let r), .timing(let r, _), .groupControl(let r),
             .maskMode(let r), .maskInvert(let r), .stopwatch(let r), .navigator(let r, _), .value(let r, _), .expressionSwitch(let r),
             .expressionWhip(let r), .outlineRow(let r), .key(let r, _), .summaryKey(let r, _), .bar(let r, _), .layerMarker(let r, _),
             .expressionText(let r), .timeRow(let r), .sequenceWindow(let r, _):
            r
        default: nil
        }
    }
}

extension TimelinePanelView {
    /// Where an input-view point (panel x, canvas y) falls: the outline, the divider or the time area,
    /// with the point in that canvas's coordinates.
    enum Region { case outline(CGPoint), divider, time(CGPoint) }

    func region(_ point: CGPoint) -> Region {
        if point.x < outlineFrame.maxX { return .outline(point) }
        if point.x < timeFrame.minX { return .divider }
        return .time(CGPoint(x: point.x - timeFrame.minX, y: point.y))
    }

    /// The hit at an input-view point.
    func hit(_ point: CGPoint) -> TimelineHit {
        switch region(point) {
        case .divider: return .divider
        case .outline(let p): return outlineHit(p)
        case .time(let p): return timeHit(p)
        }
    }

    private func inCell(_ x: CGFloat, _ range: ClosedRange<CGFloat>?) -> Bool {
        guard let range else { return false }
        return x >= range.lowerBound && x < range.upperBound
    }

    func outlineHit(_ p: CGPoint) -> TimelineHit {
        if p.y < metrics.rowsTop {
            for (edge, x) in [(ColumnEdge.name, columns.nameRange.upperBound + 2), (.mode, columns.matteRange.map { $0.upperBound + 2 }),
                              (.parent, columns.parentRange.map { $0.upperBound + 2 })] {
                if let x, abs(p.x - x) <= 4 { return .columnEdge(edge) }
            }
            return .columnHeader
        }
        guard p.y < metrics.rowsTop + metrics.rowsHeight else { return .nothing }
        guard let index = metrics.row(atY: p.y), let composition = shownComposition else { return .outlineEmpty }
        let row = rows[index]
        guard composition.layers.indices.contains(row.layerIndex) else { return .outlineEmpty }
        let layer = composition.layers[row.layerIndex]
        let x = p.x
        let rect = metrics.rowRect(index, width: outlineFrame.width)
        switch row.kind {
        case .layer:
            for (i, kind) in [TimelineSwitch.visible, .audible, .solo, .lock].enumerated() where inCell(x, OutlineColumns.avCell(i)) {
                return kind.applies(to: layer) ? .layerSwitch(row: index, kind) : .outlineRow(row: index)
            }
            if inCell(x, OutlineColumns.twirlX...(OutlineColumns.twirlX + OutlineColumns.cell)) { return .twirl(row: index) }
            if inCell(x, OutlineColumns.labelX...(OutlineColumns.labelX + 16)) { return .label(row: index) }
            if inCell(x, columns.nameRange) { return .layerName(row: index) }
            for kind in OutlineColumns.switchKinds where inCell(x, columns.switchCell(kind)) {
                return kind.applies(to: layer) ? .layerSwitch(row: index, kind) : .outlineRow(row: index)
            }
            if inCell(x, columns.modeRange) { return .blendMode(row: index) }
            if inCell(x, columns.preserveRange) { return .preserveTransparency(row: index) }
            if let matte = columns.matteRange, inCell(x, matte) { return x < matte.lowerBound + 20 ? .matteWhip(row: index) : .matteMenu(row: index) }
            if let parent = columns.parentRange, inCell(x, parent) { return x < parent.lowerBound + 20 ? .parentWhip(row: index) : .parentMenu(row: index) }
            for (i, range) in columns.timingRanges.enumerated() where inCell(x, range) { return .timing(row: index, column: i) }
            return .outlineRow(row: index)
        case .group:
            let indent = OutlineColumns.indentX(row.depth)
            if row.hasChildren, inCell(x, indent...(indent + OutlineColumns.cell)) { return .twirl(row: index) }
            switch groupControl(row, layer: layer) {
            case .effectSwitch?:
                if let cell = columns.switchCell(.effects) { if inCell(x, cell) { return .groupControl(row: index) } }
                else if inCell(x, OutlineColumns.avCell(0)) { return .groupControl(row: index) }
            case .mask?:
                if let mode = columns.modeRange, let preserve = columns.preserveRange {
                    if inCell(x, mode) { return .maskMode(row: index) }
                    if inCell(x, preserve) { return .maskInvert(row: index) }
                } else if inCell(x, columns.valueX...(columns.valueX + columns.modeWidth)) {
                    return .maskMode(row: index)
                }
            case .enableEye?:
                if inCell(x, OutlineColumns.avCell(0)) { return .groupControl(row: index) }
            case nil: break
            }
            return .outlineRow(row: index)
        case .property:
            guard let spec = row.spec else { return .outlineRow(row: index) }
            if isStoredRow(row.path) {
                // Path Options and text settings: stored values, no stopwatch or navigator.
                guard storedValue(row.path, in: layer) != nil else { return .outlineRow(row: index) }
                for field in ValueFieldLayout.fields(spec: spec, row: rect, columns: columns) where x >= field.rect.minX - 2 && x < field.rect.maxX + 2 {
                    return .value(row: index, field)
                }
                return .outlineRow(row: index)
            }
            guard let property = layer.property(at: row.path) else { return .outlineRow(row: index) }
            if property.isAnimated {
                for (i, step) in [-1, 0, 1].enumerated() where inCell(x, OutlineColumns.avCell(i)) { return .navigator(row: index, step: step) }
            }
            let indent = OutlineColumns.indentX(row.depth)
            if spec.isAnimatable, inCell(x, indent...(indent + OutlineColumns.cell)) { return .stopwatch(row: index) }
            for field in ValueFieldLayout.fields(spec: spec, row: rect, columns: columns) {
                // Fields take the row's full height (AGENTS.md: the row is the hit area).
                if x >= field.rect.minX - 2, x < field.rect.maxX + 2 { return .value(row: index, field) }
            }
            return .outlineRow(row: index)
        case .expression:
            let indent = OutlineColumns.indentX(row.depth)
            if p.y < rect.minY + Theme.Timeline.rowHeight {
                if inCell(x, indent...(indent + OutlineColumns.cell)) { return .expressionSwitch(row: index) }
                if inCell(x, columns.valueX...(columns.valueX + 18)) { return .expressionWhip(row: index) }
            }
            return .outlineRow(row: index)
        }
    }

    func timeHit(_ p: CGPoint) -> TimelineHit {
        guard let composition = shownComposition else { return .nothing }
        if p.y < metrics.rowsTop {
            if p.y < workAreaBand.maxY + 1 {
                let a = metrics.x(for: composition.workArea.start), b = metrics.x(for: composition.workArea.end)
                if abs(p.x - a) <= 6 { return .workArea(.start) }
                if abs(p.x - b) <= 6 { return .workArea(.end) }
                if p.x > a && p.x < b { return .workArea(.body) }
                return .ruler
            }
            if p.y >= markerBand.minY - 2 && p.y < markerBand.maxY {
                for marker in composition.markers.reversed() where abs(metrics.x(for: marker.time) - p.x) <= 5 { return .compMarker(marker.id) }
            }
            return .ruler
        }
        if p.y >= zoomBarBand.minY {
            let thumb = zoomThumb(composition: composition)
            guard p.y < zoomBarBand.maxY else { return .nothing }
            if abs(p.x - thumb.minX) <= 5 { return .zoomBar(.start) }
            if abs(p.x - thumb.maxX) <= 5 { return .zoomBar(.end) }
            if p.x > thumb.minX && p.x < thumb.maxX { return .zoomBar(.body) }
            return .zoomBar(.track)
        }
        if showsGraphEditor { return graphHit(p) }
        guard let index = metrics.row(atY: p.y) else { return .timeEmpty }
        let row = rows[index]
        guard composition.layers.indices.contains(row.layerIndex) else { return .timeEmpty }
        let layer = composition.layers[row.layerIndex]
        let rect = metrics.rowRect(index, width: timeWidth)
        let radius = Theme.Timeline.keyHitRadius
        switch row.kind {
        case .property:
            guard let property = layer.property(at: row.path), property.isAnimated else { return .timeRow(row: index) }
            let local = metrics.time(atX: p.x) - layer.startTime
            let reach = metrics.duration(ofWidth: radius)
            // The nearest key within reach.
            var best: (Keyframe, CGFloat)?
            var i = property.index(atOrAfter: local - reach) ?? property.keyframes.count
            while i < property.keyframes.count, property.keyframes[i].time <= local + reach {
                let key = property.keyframes[i]
                let distance = abs(metrics.x(for: layer.startTime + key.time) - p.x)
                if distance <= radius, distance < (best?.1 ?? .infinity) { best = (key, distance) }
                i += 1
            }
            if let (key, _) = best {
                return .key(row: index, KeyframeRef(address: PropertyAddress(compositionID: composition.id, layerID: layer.id, path: row.path), keyframeID: key.id))
            }
            return .timeRow(row: index)
        case .group:
            if let time = nearest(groupKeyTimes(row, layer: layer), to: p.x, radius: radius) { return .summaryKey(row: index, time: time) }
            if let part = sequenceWindowHit(row: index, layer: layer, at: p) { return .sequenceWindow(row: index, part) }
            return .timeRow(row: index)
        case .expression:
            return expressionTextRect(rect).contains(p) ? .expressionText(row: index) : .timeRow(row: index)
        case .layer:
            let bar = barRect(for: layer, in: rect)
            let tolerance = min(Theme.Timeline.edgeTolerance, max(bar.width / 4, 1))
            let onBar = p.y >= bar.minY - 1 && p.y <= bar.maxY + 1
            // A bar's edges come first: a summary key drawn on an edge mustn't take the trim handle.
            if onBar, abs(p.x - bar.minX) <= tolerance { return .bar(row: index, .start) }
            if onBar, abs(p.x - bar.maxX) <= tolerance { return .bar(row: index, .end) }
            if !row.isExpanded, abs(p.y - rect.midY) <= radius, let time = nearest(summaries.times(for: layer), to: p.x, radius: radius) {
                return .summaryKey(row: index, time: time)
            }
            for marker in layer.markers.reversed() where abs(metrics.x(for: layer.startTime + marker.time) - p.x) <= 4 && p.y < bar.minY + 9 && p.y >= bar.minY {
                return .layerMarker(row: index, marker.id)
            }
            if onBar {
                if p.x > bar.minX && p.x < bar.maxX { return .bar(row: index, .body) }
                if shownSelection.layerIDs.contains(layer.id), let extent = sourceExtent(of: layer) {
                    let x0 = metrics.x(for: extent.start), x1 = metrics.x(for: extent.end)
                    if p.x >= x0 && p.x <= x1 { return .bar(row: index, .slip) }
                }
            }
            return .timeRow(row: index)
        }
    }

    private func nearest(_ times: [MediaTime], to x: CGFloat, radius: CGFloat) -> MediaTime? {
        var best: (MediaTime, CGFloat)?
        // Binary search for the first time at or after the left edge of the reach.
        let target = metrics.time(atX: x - radius)
        var low = 0, high = times.count
        while low < high {
            let mid = (low + high) / 2
            if times[mid] < target { low = mid + 1 } else { high = mid }
        }
        var i = low
        while i < times.count {
            let distance = metrics.x(for: times[i]) - x
            if distance > radius { break }
            if abs(distance) <= radius, abs(distance) < (best?.1 ?? .infinity) { best = (times[i], abs(distance)) }
            i += 1
        }
        return best?.0
    }

    func graphHit(_ p: CGPoint) -> TimelineHit {
        guard let content = graphContent() else { return .graphEmpty }
        let items = content.items.filter(\.isGraphable)
        let selected = Set(displayedKeySelection.map { KeyframeLocator(layerID: $0.address.layerID, path: $0.address.path, keyframeID: $0.keyframeID) })
        let radius = Theme.Timeline.keyHitRadius
        func distance(_ a: CGPoint) -> CGFloat { hypot(a.x - p.x, a.y - p.y) }
        // Handles first (they sit on top), then points, then the transform box's handles.
        let handles = GraphModel.handles(items, geometry: content.geometry, onlyFor: selected)
        if let handle = handles.filter({ distance($0.point) <= radius }).min(by: { distance($0.point) < distance($1.point) }) { return .graphHandle(handle) }
        let points = GraphModel.points(items, geometry: content.geometry)
        if let point = points.filter({ distance($0.point) <= radius }).min(by: { distance($0.point) < distance($1.point) }) { return .graphPoint(point) }
        if let box = graphTransformBox(content: content, selection: selected) {
            for handle in transformBoxHandles(box) where distance(handle.center) <= radius { return .graphBox(handle.edge) }
        }
        return .graphEmpty
    }
}
