// OWNER: Timeline workstream. Builds the time canvas's frame: the ruler (ticks, work area, composition
// markers, the cache strip), then only the visible rows and the visible time range (layer bars with their
// slip region and markers, keyframes by interpolation, summaries on groups and layers, expression text) —
// or the graph editor — then the zoom bar and the gesture overlays.
import AppKit
import PhasmaCore
import PhasmaEngine

extension TimelinePanelView {
    /// The ruler's bands, in time-canvas coordinates.
    var workAreaBand: CGRect { CGRect(x: 0, y: 0, width: timeWidth, height: Theme.Timeline.workAreaHeight) }
    var cacheStripBand: CGRect {
        CGRect(x: 0, y: Theme.Timeline.rulerHeight - Theme.Timeline.cacheStripHeight - 1, width: timeWidth, height: Theme.Timeline.cacheStripHeight)
    }
    /// Composition markers sit in the ruler's lower half.
    var markerBand: CGRect { CGRect(x: 0, y: Theme.Timeline.rulerHeight - 18, width: timeWidth, height: 13) }
    var zoomBarBand: CGRect { CGRect(x: 0, y: metrics.rowsTop + metrics.rowsHeight, width: timeWidth, height: Theme.Timeline.footerHeight) }
    var rowsBand: CGRect { CGRect(x: 0, y: metrics.rowsTop, width: timeWidth, height: metrics.rowsHeight) }

    func buildTimeArea(_ w: inout SceneWriter) {
        let p = currentPalette
        guard let composition = shownComposition else {
            drawZoomBar(&w, palette: p, composition: nil)
            return
        }
        drawRuler(&w, composition: composition, palette: p)
        w.clip = rowsBand
        if showsGraphEditor {
            buildGraph(&w, composition: composition, palette: p)
        } else {
            drawGrid(&w, composition: composition, palette: p)
            drawnWaveformLayers.removeAll(keepingCapacity: true)
            defer { waveforms.keepOnly(drawnWaveformLayers) }
            for index in metrics.visibleRows {
                let row = rows[index]
                guard composition.layers.indices.contains(row.layerIndex) else { continue }
                let layer = composition.layers[row.layerIndex]
                let rect = metrics.rowRect(index, width: timeWidth)
                switch row.kind {
                case .layer: drawBar(&w, row: row, layer: layer, rect: rect, composition: composition, palette: p)
                case .group:
                    drawSequenceWindow(&w, row: row, layer: layer, rect: rect, palette: p)
                    drawSummary(&w, times: groupKeyTimes(row, layer: layer), rect: rect, faint: row.isExpanded, palette: p)
                case .property where row.path == WaveformRows.picture:
                    drawWaveform(&w, row: row, layer: layer, rect: rect, composition: composition, palette: p)
                case .property: drawKeys(&w, row: row, layer: layer, rect: rect, composition: composition, palette: p)
                case .expression: drawExpressionText(&w, row: row, layer: layer, rect: rect, palette: p)
                }
            }
            // Past the composition's end nothing renders: shade it.
            let end = metrics.x(for: composition.duration)
            if end < timeWidth { w.rect(CGRect(x: max(end, 0), y: rowsBand.minY, width: timeWidth - max(end, 0), height: rowsBand.height), fill: p.shade, alpha: 0.25, layer: .over) }
            if let insertion = overlay.insertionY { w.rect(CGRect(x: 0, y: insertion - 1, width: timeWidth, height: 2), fill: p.accent, layer: .over) }
        }
        w.clip = w.bounds
        drawZoomBar(&w, palette: p, composition: composition)
        drawOverlays(&w, palette: p)
    }

    // MARK: Ruler

    private func drawRuler(_ w: inout SceneWriter, composition: Composition, palette p: TimelinePalette) {
        let height = Theme.Timeline.rulerHeight
        w.rect(CGRect(x: 0, y: 0, width: timeWidth, height: height), fill: p.surface)
        w.hairline(y: height - 1, from: 0, to: timeWidth, color: p.line)
        // Work area: a bar between its ends, the rest of the band darker.
        let band = workAreaBand
        w.rect(band, fill: p.fg, alpha: 0.06)
        let a = metrics.x(for: composition.workArea.start), b = metrics.x(for: composition.workArea.end)
        let bar = CGRect(x: a, y: band.minY + 1, width: max(b - a, 1), height: band.height - 2)
        w.rect(bar, fill: p.workArea, radius: 2)
        w.rect(CGRect(x: a, y: bar.minY, width: 4, height: bar.height), fill: p.accent, radius: 1.5)
        w.rect(CGRect(x: b - 4, y: bar.minY, width: 4, height: bar.height), fill: p.accent, radius: 1.5)
        // Ticks.
        let range = metrics.visibleRange
        let first = max(rate.frameIndex(at: max(range.start, .zero)) - 1, 0)
        let last = min(rate.frameIndex(at: range.end) + 1, composition.frameCount)
        if last >= first {
            let ticks = RulerScale.ticks(frames: first...last, pointsPerSecond: pointsPerSecond, rate: rate)
            let tickBottom = cacheStripBand.minY - 1
            for tick in ticks {
                let x = metrics.x(for: rate.time(ofFrame: tick.frame))
                guard x >= -60, x <= timeWidth + 2 else { continue }
                w.hairline(x: x, from: tickBottom - (tick.isMajor ? 8 : 4), to: tickBottom, color: tick.isMajor ? p.muted : p.lineStrong)
                if tick.isMajor {
                    let label = showsFrames ? "\(tick.frame)" : (tick.label ?? "")
                    w.text(label, style: .small, in: CGRect(x: x + 3, y: band.maxY + 1, width: 90, height: 12), color: p.muted)
                }
            }
        }
        // Past the composition's end.
        let end = metrics.x(for: composition.duration)
        if end < timeWidth { w.rect(CGRect(x: max(end, 0), y: band.maxY, width: timeWidth - max(end, 0), height: height - band.maxY - 1), fill: p.shade, alpha: 0.12) }
        // Composition markers.
        for (i, marker) in composition.markers.enumerated() {
            let x = metrics.x(for: marker.time)
            guard x >= -40, x <= timeWidth + 40 else { continue }
            drawMarker(&w, x: x, band: markerBand, label: marker.comment.isEmpty ? "\(i + 1)" : marker.comment, color: p.label(marker.label), palette: p,
                       duration: marker.duration > .zero ? metrics.width(of: marker.duration) : 0)
        }
        drawCacheStrip(&w, composition: composition, palette: p)
    }

    private func drawMarker(_ w: inout SceneWriter, x: CGFloat, band: CGRect, label: String, color: SIMD4<Float>, palette p: TimelinePalette,
                            duration: CGFloat) {
        if duration > 0 { w.rect(CGRect(x: x, y: band.maxY - 3, width: duration, height: 3), fill: color, alpha: 0.6) }
        // A pin: a stem and a small rounded head (the shape says "marker" without its colour).
        w.rect(CGRect(x: x - 0.5, y: band.minY + 2, width: 1, height: band.height - 2), fill: color)
        let head = CGRect(x: x - 4, y: band.minY, width: 8, height: 7)
        w.rect(head, fill: color, stroke: p.keyStroke, strokeWidth: 0.5, radius: 2)
        w.text(label, style: .small, in: CGRect(x: x + 6, y: band.minY - 1, width: 80, height: 10), color: p.fg)
    }

    private func drawCacheStrip(_ w: inout SceneWriter, composition: Composition, palette p: TimelinePalette) {
        let band = cacheStripBand
        // The states `cacheDidChange` just read, when the strip still covers the same frames at the
        // same place; otherwise the engine's states now.
        let range = cacheStripRange(for: composition)
        let facts: CacheStripFacts
        if let fresh = freshCacheStrip, fresh.first == range.lowerBound, fresh.states.count == range.count,
           fresh.pointsPerSecond == pointsPerSecond, fresh.start == startTime, fresh.width == timeWidth {
            facts = fresh
        } else {
            facts = cacheStripFacts(for: composition)
        }
        freshCacheStrip = nil
        drawnCacheStrip = facts
        let first = facts.first
        let states = facts.states
        guard !states.isEmpty else { return }
        var runStart = 0
        func flush(_ end: Int) {
            guard runStart < end, runStart < states.count else { return }
            let state = states[runStart]
            let x0 = metrics.x(for: rate.time(ofFrame: first + runStart)), x1 = metrics.x(for: rate.time(ofFrame: first + end))
            let r = CGRect(x: x0, y: band.minY, width: max(x1 - x0, 1), height: band.height)
            switch state {
            case .cached: w.rect(r, fill: p.cacheCached)
            case .reduced: w.rect(CGRect(x: r.minX, y: r.midY, width: r.width, height: r.height / 2), fill: p.cacheReduced)
            case .unverified: w.hatched(r, p.cacheUnverified, SIMD4(0, 0, 0, 0), period: 4)
            case .empty: break
            }
        }
        for i in 1..<max(states.count, 1) where states[i] != states[runStart] {
            flush(i)
            runStart = i
        }
        flush(states.count)
    }

    private func drawGrid(_ w: inout SceneWriter, composition: Composition, palette p: TimelinePalette) {
        let range = metrics.visibleRange
        let first = max(rate.frameIndex(at: max(range.start, .zero)) - 1, 0)
        let last = min(rate.frameIndex(at: range.end) + 1, composition.frameCount)
        guard last >= first else { return }
        for tick in RulerScale.ticks(frames: first...last, pointsPerSecond: pointsPerSecond, rate: rate) where tick.isMajor {
            w.hairline(x: metrics.x(for: rate.time(ofFrame: tick.frame)), from: rowsBand.minY, to: rowsBand.maxY, color: p.gridLine)
        }
    }

    // MARK: Layer bars

    /// Where a layer's source exists in composition time (footage and nested compositions); nil for
    /// sources with no end (solids, text, shapes, nulls) or with time remapping on.
    func sourceExtent(of layer: Layer) -> TimeRange? {
        guard !layer.isTimeRemapEnabled, layer.stretch > 0 else { return nil }
        let duration: MediaTime
        switch layer.source {
        case .footage(let id):
            guard let asset = shownProject.asset(id), let limit = asset.sourceLimit, limit.duration > .zero else { return nil }
            duration = limit.duration
        case .precomp(let id):
            guard let nested = shownProject.composition(id) else { return nil }
            duration = nested.duration
        default:
            return nil
        }
        return TimeRange(start: layer.startTime, duration: duration.scaled(by: layer.stretch / 100))
    }

    func barRect(for layer: Layer, in row: CGRect) -> CGRect {
        let x0 = metrics.x(for: layer.inPoint), x1 = metrics.x(for: layer.outPoint)
        return CGRect(x: x0, y: row.minY + Theme.Timeline.barInset, width: max(x1 - x0, 2), height: row.height - Theme.Timeline.barInset * 2)
    }

    private func drawBar(_ w: inout SceneWriter, row: TimelineRow, layer: Layer, rect: CGRect, composition: Composition, palette p: TimelinePalette) {
        w.rect(rect, fill: p.layerLane)
        w.hairline(y: rect.maxY - 1, from: 0, to: rect.width, color: p.line)
        let selected = shownSelection.layerIDs.contains(layer.id)
        let color = p.label(layer.label)
        let bar = barRect(for: layer, in: rect)
        let slipping: Bool = if case .slip(let id, _, _)? = gesture { id == layer.id } else { false }
        if selected || slipping, let extent = sourceExtent(of: layer) {
            let x0 = metrics.x(for: extent.start), x1 = metrics.x(for: extent.end)
            let ghost = CGRect(x: x0, y: bar.minY + 2, width: max(x1 - x0, 1), height: bar.height - 4)
            w.hatched(ghost, color, SIMD4(0, 0, 0, 0), period: 6, radius: 2, alpha: 0.45)
        }
        let eyeOff = !layer.switches.isVisible && layer.source.hasPicture
        w.rect(bar, fill: color, radius: Theme.Timeline.barRadius, alpha: eyeOff ? 0.4 : (selected ? 1 : 0.8))
        if layer.switches.isLocked { w.hatched(bar, SIMD4(0, 0, 0, 0), p.shade, period: 6, radius: Theme.Timeline.barRadius, alpha: 0.18) }
        if selected { w.frame(bar.insetBy(dx: -1, dy: -1), color: p.fg, width: 1.5, radius: Theme.Timeline.barRadius + 1) }
        // Dim the part of the bar outside the composition.
        let end = metrics.x(for: composition.duration), start = metrics.x(for: .zero)
        if bar.maxX > end { w.rect(CGRect(x: max(end, bar.minX), y: bar.minY, width: bar.maxX - max(end, bar.minX), height: bar.height), fill: p.shade, alpha: 0.35) }
        if bar.minX < start { w.rect(CGRect(x: bar.minX, y: bar.minY, width: min(start, bar.maxX) - bar.minX, height: bar.height), fill: p.shade, alpha: 0.35) }
        // Layer markers.
        for marker in layer.markers {
            let x = metrics.x(for: layer.startTime + marker.time)
            guard x >= -40, x <= timeWidth + 40 else { continue }
            w.rect(CGRect(x: x - 0.5, y: bar.minY, width: 1, height: bar.height), fill: p.barText, alpha: 0.9, layer: .over)
            w.rect(CGRect(x: x - 3.5, y: bar.minY + 1, width: 7, height: 6), fill: p.label(marker.label), stroke: p.keyStroke, strokeWidth: 0.5, radius: 1.5, layer: .over)
            if !marker.comment.isEmpty {
                w.text(marker.comment, style: .body, in: CGRect(x: x + 5, y: bar.minY, width: 90, height: bar.height), color: p.barText, layer: .over)
            }
        }
        if !row.isExpanded { drawSummary(&w, times: summaries.times(for: layer), rect: rect, faint: false, palette: p, onBar: true) }
    }

    // MARK: Keyframes

    func groupKeyTimes(_ row: TimelineRow, layer: Layer) -> [MediaTime] {
        var times = Set<MediaTime>()
        for path in row.descendants {
            guard let property = layer.property(at: path) else { continue }
            for key in property.keyframes { times.insert(layer.startTime + key.time) }
        }
        return times.sorted()
    }

    private func drawSummary(_ w: inout SceneWriter, times: [MediaTime], rect: CGRect, faint: Bool, palette p: TimelinePalette, onBar: Bool = false) {
        var lastX = -CGFloat.infinity
        let size: CGFloat = 7
        for time in times {
            let x = metrics.x(for: time)
            guard x >= -size, x <= timeWidth + size, x - lastX >= 2 else { continue }
            lastX = x
            let fill = onBar ? p.barText : p.keySummary
            w.keyShape(.diamond, center: CGPoint(x: x, y: rect.midY), size: size, fill: fill, stroke: onBar ? p.keyStroke : p.keySummary,
                       strokeWidth: onBar ? 0.75 : 0, layer: .over)
            if faint { w.rect(CGRect(x: x - size / 2, y: rect.midY - size / 2, width: size, height: size), fill: p.timeBackground, alpha: 0.4, layer: .over) }
        }
    }

    private func drawKeys(_ w: inout SceneWriter, row: TimelineRow, layer: Layer, rect: CGRect, composition: Composition, palette p: TimelinePalette) {
        guard let property = layer.property(at: row.path), property.isAnimated else { return }
        if shownSelection.properties.contains(PropertyAddress(compositionID: composition.id, layerID: layer.id, path: row.path)) {
            w.rect(rect, fill: p.accent, alpha: 0.08)
        }
        let selected = displayedKeySelection
        let range = metrics.visibleRange
        let pad = metrics.duration(ofWidth: Theme.Timeline.keySize)
        let startIndex = property.index(atOrAfter: range.start - layer.startTime - pad) ?? property.keyframes.count
        let address = PropertyAddress(compositionID: composition.id, layerID: layer.id, path: row.path)
        let size = Theme.Timeline.keySize
        var index = startIndex
        while index < property.keyframes.count {
            let key = property.keyframes[index]
            let time = layer.startTime + key.time
            if time > range.end + pad { break }
            index += 1
            let centre = CGPoint(x: metrics.x(for: time), y: rect.midY)
            let isSelected = selected.contains(KeyframeRef(address: address, keyframeID: key.id))
            drawKeyIcon(&w, KeyIcon(key), center: centre, size: size, selected: isSelected, enabled: row.isEnabled, palette: p)
        }
    }

    func drawKeyIcon(_ w: inout SceneWriter, _ icon: KeyIcon, center: CGPoint, size: CGFloat, selected: Bool, enabled: Bool, palette p: TimelinePalette) {
        let fill = selected ? p.accent : p.keyFill.mixed(p.timeBackground, enabled ? 0 : 0.5)
        let stroke = selected ? p.keyStroke : p.keyStroke
        if icon.isRoving {
            w.square(center: center, size: 5, fill: fill, stroke: stroke, strokeWidth: 0.75, round: true)
            return
        }
        func draw(_ shape: KeyIconShape, half: CGRect?) {
            switch shape {
            case .diamond: w.keyShape(.diamond, center: center, size: size, fill: fill, stroke: stroke, strokeWidth: 1, half: half)
            case .hourglass: w.keyShape(.hourglass, center: center, size: size - 1, fill: fill, stroke: stroke, strokeWidth: 1, half: half)
            case .square: w.square(center: center, size: size - 3, fill: fill, stroke: stroke, strokeWidth: 1, half: half)
            case .circle: w.square(center: center, size: size - 2, fill: fill, stroke: stroke, strokeWidth: 1, round: true, half: half)
            }
        }
        if icon.left == icon.right {
            draw(icon.left, half: nil)
        } else {
            draw(icon.left, half: CGRect(x: center.x - size, y: center.y - size, width: size, height: size * 2))
            draw(icon.right, half: CGRect(x: center.x, y: center.y - size, width: size, height: size * 2))
        }
    }

    // MARK: Expressions

    /// Where an expression row's text is edited, in time-canvas coordinates.
    func expressionTextRect(_ rect: CGRect) -> CGRect { rect.insetBy(dx: Theme.space2, dy: 3) }

    private func drawExpressionText(_ w: inout SceneWriter, row: TimelineRow, layer: Layer, rect: CGRect, palette p: TimelinePalette) {
        guard let expression = layer.property(at: row.path)?.expression, !fieldEditor.isEditing(row: row, part: .expression) else { return }
        let box = expressionTextRect(rect)
        w.rect(box, fill: p.fg, radius: Theme.radiusSmall, alpha: 0.04)
        let lines = expression.text.split(separator: "\n", omittingEmptySubsequences: false).prefix(8)
        for (i, line) in lines.enumerated() {
            let lineRect = CGRect(x: box.minX + 6, y: box.minY + 2 + CGFloat(i) * Theme.Timeline.expressionLineHeight, width: box.width - 12,
                                  height: Theme.Timeline.expressionLineHeight)
            w.text(String(line), style: .data, in: lineRect, color: expression.isEnabled ? p.fg : p.muted)
        }
    }

    // MARK: Zoom bar and overlays

    /// The zoom bar's thumb: the visible part of the composition.
    func zoomThumb(composition: Composition) -> CGRect {
        let band = zoomBarBand
        let track = band.insetBy(dx: Theme.space2, dy: 7)
        let total = max(composition.duration.seconds, 1e-6)
        let range = metrics.visibleRange
        let a = CGFloat(max(range.start.seconds, 0) / total), b = CGFloat(min(range.end.seconds, total) / total)
        let x0 = track.minX + track.width * a, x1 = track.minX + track.width * min(max(b, a), 1)
        return CGRect(x: x0, y: track.minY, width: max(x1 - x0, 12), height: track.height)
    }

    private func drawZoomBar(_ w: inout SceneWriter, palette p: TimelinePalette, composition: Composition?) {
        let band = zoomBarBand
        w.rect(band, fill: p.surface)
        w.hairline(y: band.minY, from: 0, to: band.width, color: p.line)
        guard let composition else { return }
        let track = band.insetBy(dx: Theme.space2, dy: 7)
        w.rect(track, fill: p.fg, radius: track.height / 2, alpha: 0.06)
        let thumb = zoomThumb(composition: composition)
        w.rect(thumb, fill: p.lineStrong, radius: thumb.height / 2)
        w.rect(CGRect(x: thumb.minX + 2, y: thumb.midY - 3, width: 2, height: 6), fill: p.muted, radius: 1)
        w.rect(CGRect(x: thumb.maxX - 4, y: thumb.midY - 3, width: 2, height: 6), fill: p.muted, radius: 1)
    }

    private func drawOverlays(_ w: inout SceneWriter, palette p: TimelinePalette) {
        if let marquee = overlay.marquee {
            w.clip = rowsBand
            w.rect(marquee, fill: p.marquee, alpha: 0.12, layer: .over)
            w.frame(marquee, color: p.marquee, width: 1, layer: .over)
            w.clip = w.bounds
        }
        if let x = overlay.snapX {
            w.rect(CGRect(x: x - 0.5, y: 0, width: 1, height: rowsBand.maxY), fill: p.snap, layer: .over)
        }
        if let readout = overlay.readout {
            let width = w.measure(readout.text, style: .data) + Theme.space2 * 2
            var box = CGRect(x: readout.point.x + 12, y: readout.point.y - 26, width: width, height: 20)
            box.origin.x = min(max(box.minX, 2), timeWidth - box.width - 2)
            box.origin.y = max(box.minY, metrics.rowsTop + 2)
            w.rect(box, fill: p.surface, stroke: p.lineStrong, strokeWidth: 1, radius: Theme.radiusSmall, layer: .over)
            w.text(readout.text, style: .data, in: box.insetBy(dx: Theme.space2, dy: 0), color: p.fg, layer: .over)
        }
    }
}
