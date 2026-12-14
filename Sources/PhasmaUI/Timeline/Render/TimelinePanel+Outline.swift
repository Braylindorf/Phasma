// OWNER: Timeline workstream. Builds the outline canvas's frame: the column headers, then only the visible
// rows (layer rows with their switches and columns, group rows, property rows with stopwatch, navigator
// and value fields, expression rows), then the focus ring and gesture overlays. Every rect comes from
// `TimelineLayout`, `OutlineColumns` and `ValueFieldLayout` — the same geometry hit-testing uses.
import AppKit
import PhasmaCore
import PhasmaEval

extension TimelinePanelView {
    func buildOutline(_ w: inout SceneWriter) {
        let p = currentPalette
        let width = w.bounds.width
        drawColumnHeaders(&w, palette: p, width: width)
        guard let composition = shownComposition else { return }
        let rowsClip = CGRect(x: 0, y: metrics.rowsTop, width: width, height: metrics.rowsHeight)
        w.clip = rowsClip
        drawnPropertyFacts.removeAll(keepingCapacity: true)
        let evaluator = session.preview.evaluator
        let time = currentTime
        for index in metrics.visibleRows {
            let row = rows[index]
            guard composition.layers.indices.contains(row.layerIndex) else { continue }
            let layer = composition.layers[row.layerIndex]
            let rect = metrics.rowRect(index, width: width)
            switch row.kind {
            case .layer: drawLayerRow(&w, row: row, layer: layer, rect: rect, composition: composition, palette: p)
            case .group: drawGroupRow(&w, row: row, layer: layer, rect: rect, palette: p)
            case .property: drawPropertyRow(&w, row: row, layer: layer, rect: rect, composition: composition, evaluator: evaluator, time: time, palette: p)
            case .expression: drawExpressionOutline(&w, row: row, layer: layer, rect: rect, composition: composition, evaluator: evaluator, time: time, palette: p)
            }
        }
        // Below the last row: the empty part of the outline.
        if let insertion = overlay.insertionY {
            w.rect(CGRect(x: 0, y: insertion - 1, width: width, height: 2), fill: p.accent, layer: .over)
        }
        if let focusedRow, showsFocusedRowRing, metrics.visibleRows.contains(focusedRow) {
            let rect = metrics.rowRect(focusedRow, width: width).insetBy(dx: 2, dy: 2)
            w.frame(rect, color: p.fg, width: 2, radius: Theme.radiusSmall, layer: .over)
        }
        w.clip = w.bounds
        if let whip = overlay.pickWhip {
            if let target = whip.targetRow, rows.indices.contains(target) {
                w.clip = rowsClip
                let rect = metrics.rowRect(target, width: width).insetBy(dx: 1, dy: 1)
                w.frame(rect, color: whip.isValid ? p.pickWhip : p.danger, width: 2, radius: Theme.radiusSmall, layer: .over)
                w.clip = w.bounds
            }
            w.line(from: whip.from, to: whip.to, color: whip.isValid ? p.pickWhip : p.danger, width: 1.5, layer: .over)
            w.square(center: whip.to, size: 6, fill: whip.isValid ? p.pickWhip : p.danger, stroke: p.outlineBackground, round: true)
        }
    }

    // MARK: Column headers

    private func drawColumnHeaders(_ w: inout SceneWriter, palette p: TimelinePalette, width: CGFloat) {
        let height = Theme.Timeline.rulerHeight
        let band = CGRect(x: 0, y: 0, width: width, height: height)
        w.rect(band, fill: p.surface)
        w.hairline(y: height - 1, from: 0, to: width, color: p.line)
        let textRow = CGRect(x: 0, y: height - 22, width: width, height: 20)
        func title(_ text: String, _ range: ClosedRange<CGFloat>, alignment: SceneWriter.Alignment = .leading) {
            w.text(text, style: .body, in: CGRect(x: range.lowerBound + 4, y: textRow.minY, width: range.upperBound - range.lowerBound - 8, height: textRow.height),
                   color: p.muted, alignment: alignment)
        }
        func symbol(_ name: String, _ range: ClosedRange<CGFloat>) {
            w.symbol(name, size: 10, center: CGPoint(x: (range.lowerBound + range.upperBound) / 2, y: textRow.midY), color: p.muted)
        }
        for (i, kind) in [TimelineSwitch.visible, .audible, .solo, .lock].enumerated() { symbol(kind.symbol, OutlineColumns.avCell(i)) }
        symbol("tag", OutlineColumns.labelX...(OutlineColumns.labelX + 16))
        title("#", OutlineColumns.numberX...(OutlineColumns.numberX + OutlineColumns.numberWidth), alignment: .trailing)
        title(showsSourceNames ? "Source Name" : "Layer Name", columns.nameRange)
        w.hairline(x: columns.nameRange.upperBound + 2, from: textRow.minY + 2, to: textRow.maxY - 2, color: p.line)
        for kind in OutlineColumns.switchKinds { if let cell = columns.switchCell(kind) { symbol(kind.symbol, cell) } }
        if let mode = columns.modeRange, let preserve = columns.preserveRange, let matte = columns.matteRange {
            title("Mode", mode)
            title("T", preserve, alignment: .center)
            title("Track Matte", matte)
            w.hairline(x: matte.upperBound + 2, from: textRow.minY + 2, to: textRow.maxY - 2, color: p.line)
        }
        if let parent = columns.parentRange {
            title("Parent & Link", parent)
            w.hairline(x: parent.upperBound + 2, from: textRow.minY + 2, to: textRow.maxY - 2, color: p.line)
        }
        for (range, name) in zip(columns.timingRanges, ["In", "Out", "Duration", "Stretch"]) { title(name, range) }
        if let composition = shownComposition {
            w.text(composition.name, style: .heading, in: CGRect(x: 8, y: 2, width: width - 16, height: 16), color: p.fg)
        }
    }

    // MARK: Layer rows

    private func cellRect(_ range: ClosedRange<CGFloat>, in row: CGRect) -> CGRect {
        CGRect(x: range.lowerBound, y: row.minY, width: range.upperBound - range.lowerBound, height: row.height)
    }

    private func drawLayerRow(_ w: inout SceneWriter, row: TimelineRow, layer: Layer, rect: CGRect, composition: Composition, palette p: TimelinePalette) {
        let selected = shownSelection.layerIDs.contains(layer.id)
        w.rect(rect, fill: p.outlineLayerRow)
        if selected { w.rect(rect, fill: p.accent, alpha: 0.18) }
        else if overlay.hoverRow == rowIndex(of: row) { w.rect(rect, fill: p.fg, alpha: 0.04) }
        if overlay.dropTargetRow == rowIndex(of: row) {
            w.rect(rect, fill: p.accent, alpha: 0.12)
            w.frame(rect.insetBy(dx: 1, dy: 1), color: p.accent, width: 2)
        }
        w.hairline(y: rect.maxY - 1, from: 0, to: rect.width, color: p.line)
        let dim: Float = layer.switches.isVisible || !layer.source.hasPicture ? 1 : 0.55
        for (i, kind) in [TimelineSwitch.visible, .audible, .solo, .lock].enumerated() {
            drawSwitch(&w, kind: kind, layer: layer, cell: cellRect(OutlineColumns.avCell(i), in: rect), palette: p)
        }
        let twirl = CGPoint(x: OutlineColumns.twirlX + OutlineColumns.cell / 2, y: rect.midY)
        w.symbol(row.isExpanded ? "chevron.down" : "chevron.right", size: 9, center: twirl, color: p.muted)
        let label = CGRect(x: OutlineColumns.labelX + 2, y: rect.midY - 6, width: 12, height: 12)
        w.rect(label, fill: p.label(layer.label), stroke: p.lineStrong, strokeWidth: 0.5, radius: 2)
        w.text("\(row.layerIndex + 1)", style: .small, in: CGRect(x: OutlineColumns.numberX, y: rect.minY, width: OutlineColumns.numberWidth, height: rect.height),
               color: p.muted, alignment: .trailing)
        let nameRect = CGRect(x: OutlineColumns.nameX + 4, y: rect.minY, width: columns.nameWidth - 8, height: rect.height)
        if !fieldEditor.isEditing(row: row, part: .name) {
            let name = showsSourceNames ? sourceName(of: layer) : layer.name
            w.text(name, style: .name, in: nameRect, color: p.fg, alpha: dim)
        }
        for kind in OutlineColumns.switchKinds {
            guard let cell = columns.switchCell(kind) else { continue }
            drawSwitch(&w, kind: kind, layer: layer, cell: cellRect(cell, in: rect), palette: p)
        }
        if let mode = columns.modeRange, let preserve = columns.preserveRange, let matte = columns.matteRange {
            drawMenu(&w, text: layer.blendMode.displayName, cell: cellRect(mode, in: rect), palette: p, emphasized: layer.blendMode != .normal)
            drawCheckbox(&w, on: layer.switches.preservesTransparency, center: CGPoint(x: (preserve.lowerBound + preserve.upperBound) / 2, y: rect.midY), palette: p)
            let matteText: String
            if let trackMatte = layer.matte, let provider = composition.layer(trackMatte.layerID) {
                matteText = "\(trackMatte.channel == .alpha ? "Alpha" : "Luma")\(trackMatte.isInverted ? " Inv." : "") · \(provider.name)"
            } else {
                matteText = "None"
            }
            drawMenu(&w, text: matteText, cell: cellRect(matte, in: rect), palette: p, emphasized: layer.matte != nil, whip: true)
        }
        if let parent = columns.parentRange {
            let parentText = layer.parentID.flatMap { id in composition.layer(id).map { "\(composition.layerIndex(id).map { "\($0 + 1). " } ?? "")\($0.name)" } } ?? "None"
            drawMenu(&w, text: parentText, cell: cellRect(parent, in: rect), palette: p, emphasized: layer.parentID != nil, whip: true)
        }
        let timing = columns.timingRanges
        if timing.count == 4 {
            let texts = [timeText(layer.inPoint), timeText(layer.outPoint - rate.frameDuration), timeText(layer.outPoint - layer.inPoint),
                         "\(ValueFormat.fixed(layer.stretch, 1))%"]
            for (i, (range, text)) in zip(timing, texts).enumerated() {
                let editable = i < 3
                w.text(text, style: .data, in: cellRect(range, in: rect).insetBy(dx: 4, dy: 0), color: editable ? p.accent : p.muted)
            }
        }
    }

    func timeText(_ time: MediaTime) -> String {
        showsFrames ? "\(rate.frameIndex(at: time))" : Timecode.string(for: time, rate: rate)
    }

    func sourceName(of layer: Layer) -> String {
        switch layer.source {
        case .footage(let id): shownProject.asset(id)?.name ?? layer.name
        case .precomp(let id): shownProject.composition(id)?.name ?? layer.name
        default: layer.name
        }
    }

    func rowIndex(of row: TimelineRow) -> Int? {
        // Rows are drawn by index; the hover check only needs the visible range.
        for index in metrics.visibleRows where rows[index].id == row.id { return index }
        return nil
    }

    private func drawSwitch(_ w: inout SceneWriter, kind: TimelineSwitch, layer: Layer, cell: CGRect, palette p: TimelinePalette) {
        guard kind.applies(to: layer) else { return }
        let centre = CGPoint(x: cell.midX, y: cell.midY)
        if kind.isOn(layer) && kind != .effects || (kind == .effects && layer.switches.effectsEnabled) {
            let color: SIMD4<Float> = kind == .solo || kind == .lock ? p.fg : p.fg
            w.symbol(kind.symbol, size: 11, center: centre, color: color)
        } else {
            w.frame(CGRect(x: centre.x - 5.5, y: centre.y - 5.5, width: 11, height: 11), color: p.lineStrong, width: 1, radius: 2, alpha: 0.6)
        }
    }

    private func drawCheckbox(_ w: inout SceneWriter, on: Bool, center: CGPoint, palette p: TimelinePalette) {
        let box = CGRect(x: center.x - 6, y: center.y - 6, width: 12, height: 12)
        if on {
            w.rect(box, fill: p.accent, radius: 3)
            w.symbol("checkmark", size: 8, center: center, color: p.onAccent)
        } else {
            w.frame(box, color: p.lineStrong, width: 1, radius: 3)
        }
    }

    private func drawMenu(_ w: inout SceneWriter, text: String, cell: CGRect, palette p: TimelinePalette, emphasized: Bool, whip: Bool = false) {
        var x = cell.minX + 2
        if whip {
            w.symbol("link", size: 10, center: CGPoint(x: x + 8, y: cell.midY), color: emphasized ? p.accent : p.muted)
            x += 18
        }
        let box = CGRect(x: x, y: cell.midY - 10, width: cell.maxX - x - 2, height: 20)
        w.rect(box, fill: p.fg, radius: Theme.radiusSmall, alpha: 0.05)
        w.text(text, style: .body, in: CGRect(x: box.minX + 6, y: box.minY, width: box.width - 22, height: box.height), color: emphasized ? p.fg : p.muted)
        w.symbol("chevron.up.chevron.down", size: 7, center: CGPoint(x: box.maxX - 8, y: box.midY), color: p.muted)
    }

    // MARK: Group rows

    private func drawGroupRow(_ w: inout SceneWriter, row: TimelineRow, layer: Layer, rect: CGRect, palette p: TimelinePalette) {
        if isGroupSelected(row) { w.rect(rect, fill: p.accent, alpha: 0.18) }
        let x = OutlineColumns.indentX(row.depth)
        let alpha: Float = row.isEnabled ? 1 : 0.5
        if row.hasChildren {
            w.symbol(row.isExpanded ? "chevron.down" : "chevron.right", size: 9, center: CGPoint(x: x + OutlineColumns.cell / 2, y: rect.midY), color: p.muted)
        }
        w.text(row.name, style: row.depth == 1 ? .heading : .body,
               in: CGRect(x: x + OutlineColumns.cell, y: rect.minY, width: max(columns.valueX - x - OutlineColumns.cell - 4, 8), height: rect.height),
               color: p.fg, alpha: alpha)
        switch groupControl(row, layer: layer) {
        case .effectSwitch(let on)?:
            if let cell = columns.switchCell(.effects) {
                let r = cellRect(cell, in: rect)
                if on { w.symbol("fx", size: 11, center: CGPoint(x: r.midX, y: r.midY), color: p.fg) }
                else { w.frame(CGRect(x: r.midX - 6, y: r.midY - 6, width: 12, height: 12), color: p.lineStrong, width: 1, radius: 2) }
            } else {
                let r = cellRect(OutlineColumns.avCell(0), in: rect)
                w.symbol(on ? "fx" : "circle.slash", size: 10, center: CGPoint(x: r.midX, y: r.midY), color: on ? p.fg : p.muted)
            }
        case .mask(let mode, let inverted)?:
            if let modeRange = columns.modeRange, let preserve = columns.preserveRange {
                drawMenu(&w, text: Self.maskModeName(mode), cell: cellRect(modeRange, in: rect), palette: p, emphasized: mode != .add)
                drawCheckbox(&w, on: inverted, center: CGPoint(x: (preserve.lowerBound + preserve.upperBound) / 2, y: rect.midY), palette: p)
            } else {
                let x = columns.valueX
                drawMenu(&w, text: Self.maskModeName(mode), cell: CGRect(x: x, y: rect.minY, width: columns.modeWidth, height: rect.height), palette: p,
                         emphasized: mode != .add)
            }
        case .enableEye(let on)?:
            let r = cellRect(OutlineColumns.avCell(0), in: rect)
            if on { w.symbol("eye", size: 11, center: CGPoint(x: r.midX, y: r.midY), color: p.fg) }
            else { w.frame(CGRect(x: r.midX - 6, y: r.midY - 6, width: 12, height: 12), color: p.lineStrong, width: 1, radius: 2) }
        case nil:
            break
        }
    }

    static func maskModeName(_ mode: MaskMode) -> String {
        switch mode {
        case .none: "None"
        case .add: "Add"
        case .subtract: "Subtract"
        case .intersect: "Intersect"
        case .lighten: "Lighten"
        case .darken: "Darken"
        case .difference: "Difference"
        }
    }

    func isGroupSelected(_ row: TimelineRow) -> Bool {
        let c = row.path.components
        guard c.count == 2, let id = UUID(uuidString: c[1]) else {
            if c.first == "contents", let last = c.last, let id = UUID(uuidString: last) { return shownSelection.shapeItemIDs.contains(id) }
            return false
        }
        switch c[0] {
        case "effects": return shownSelection.effectIDs.contains(id)
        case "masks": return shownSelection.maskIDs.contains(id)
        case "contents": return shownSelection.shapeItemIDs.contains(id)
        default: return false
        }
    }

    /// The control a group row carries: an effect's fx switch, a mask's mode and inversion, a shape
    /// item's or text animator's eye.
    enum GroupControl: Equatable {
        case effectSwitch(Bool)
        case mask(MaskMode, inverted: Bool)
        case enableEye(Bool)
    }

    func groupControl(_ row: TimelineRow, layer: Layer) -> GroupControl? {
        let c = row.path.components
        guard c.count >= 2, let last = c.last, let id = UUID(uuidString: last) else { return nil }
        switch c[0] {
        case "effects" where c.count == 2:
            return layer.effects.first { $0.id == id }.map { .effectSwitch($0.isEnabled) }
        case "masks" where c.count == 2:
            return layer.masks.first { $0.id == id }.map { .mask($0.mode, inverted: $0.isInverted) }
        case "contents":
            guard case .shape(let data) = layer.source, let item = Layer.findShapeItem(id, in: data.contents) else { return nil }
            return .enableEye(item.isEnabled)
        case "text" where c.count == 3:
            guard case .text(let data) = layer.source, let animator = data.animators.first(where: { $0.id == id }) else { return nil }
            return .enableEye(animator.isEnabled)
        default:
            return nil
        }
    }

    // MARK: Property rows

    private func drawPropertyRow(_ w: inout SceneWriter, row: TimelineRow, layer: Layer, rect: CGRect, composition: Composition, evaluator: Evaluator,
                                 time: MediaTime, palette p: TimelinePalette) {
        guard let spec = row.spec, let facts = propertyRowFacts(row, layer: layer, composition: composition, evaluator: evaluator, time: time) else { return }
        drawnPropertyFacts[row.id] = facts
        let address = PropertyAddress(compositionID: composition.id, layerID: layer.id, path: row.path)
        if shownSelection.properties.contains(address) { w.rect(rect, fill: p.accent, alpha: 0.18) }
        let alpha: Float = row.isEnabled ? 1 : 0.5
        if facts.isAnimated {
            let left = cellRect(OutlineColumns.avCell(0), in: rect), middle = cellRect(OutlineColumns.avCell(1), in: rect)
            let right = cellRect(OutlineColumns.avCell(2), in: rect)
            let hasPrevious = facts.hasPrevious, hasNext = facts.hasNext
            w.symbol("chevron.left", size: 9, center: CGPoint(x: left.midX, y: left.midY), color: hasPrevious ? p.fg : p.muted, alpha: hasPrevious ? 1 : 0.4)
            w.symbol("chevron.right", size: 9, center: CGPoint(x: right.midX, y: right.midY), color: hasNext ? p.fg : p.muted, alpha: hasNext ? 1 : 0.4)
            let centre = CGPoint(x: middle.midX, y: middle.midY)
            if facts.onKey { w.keyShape(.diamond, center: centre, size: 10, fill: p.fg, stroke: p.fg, layer: .under) }
            else { w.keyShape(.diamond, center: centre, size: 10, fill: SIMD4(0, 0, 0, 0), stroke: p.muted, strokeWidth: 1, layer: .under) }
        }
        let x = OutlineColumns.indentX(row.depth)
        if spec.isAnimatable {
            let animated = facts.isAnimated
            w.symbol(animated ? "stopwatch.fill" : "stopwatch", size: 11, center: CGPoint(x: x + OutlineColumns.cell / 2, y: rect.midY),
                     color: animated ? p.accent : p.muted, alpha: alpha)
        }
        w.text(row.name, style: .body, in: CGRect(x: x + OutlineColumns.cell + 2, y: rect.minY, width: max(columns.valueX - x - OutlineColumns.cell - 8, 8),
                                                  height: rect.height), color: p.fg, alpha: alpha)
        let shown = facts.value
        let error: Bool? = facts.hasError ? true : nil
        let valueColor = error != nil ? p.danger : p.accent
        let key = GroupKey(layerID: layer.id, path: row.path)
        for field in ValueFieldLayout.fields(spec: spec, row: rect, columns: columns) {
            switch field.kind {
            case .number(let dimension):
                guard !fieldEditor.isEditing(row: row, part: .value(dimension)) else { continue }
                let number = shown.components.map { dimension < $0.count ? $0[dimension] : 0 } ?? 0
                let text = ValueFormat.format(number, spec: spec, rate: rate)
                let width = w.text(text, style: .data, in: field.rect.insetBy(dx: 1, dy: 0), color: valueColor, alpha: alpha)
                    .rounded(.up)
                // A dotted underline marks a scrubbable value, as After Effects' hot text.
                var dot = field.rect.minX + 1
                while dot < field.rect.minX + 1 + width {
                    w.rect(CGRect(x: dot, y: field.rect.maxY - 3, width: 1.5, height: 1), fill: valueColor, alpha: 0.6 * alpha)
                    dot += 3
                }
                if dimension + 1 < spec.kind.dimensions {
                    w.text(",", style: .data, in: CGRect(x: field.rect.minX + 1 + width, y: field.rect.minY, width: 6, height: field.rect.height),
                           color: p.muted, alpha: alpha)
                }
            case .link:
                let linked = !unlinkedScales.contains(key)
                w.symbol(linked ? "link" : "personalhotspot.slash", size: 10, center: CGPoint(x: field.rect.midX, y: field.rect.midY),
                         color: linked ? p.accent : p.muted)
            case .color:
                let color = shown.color ?? .black
                let fill = SIMD4<Float>(Float(color.red), Float(color.green), Float(color.blue), 1)
                w.rect(field.rect.insetBy(dx: 0, dy: 2), fill: fill, stroke: p.lineStrong, strokeWidth: 1, radius: 3)
            case .toggle:
                drawCheckbox(&w, on: shown.bool ?? false, center: CGPoint(x: field.rect.midX, y: field.rect.midY), palette: p)
            case .menu:
                drawMenu(&w, text: ValueFormat.summary(shown, spec: spec, layers: composition.layers), cell: field.rect.insetBy(dx: 0, dy: -2),
                         palette: p, emphasized: true)
            case .display:
                w.text(ValueFormat.summary(shown, spec: spec, layers: composition.layers), style: .body, in: field.rect, color: p.muted, alpha: alpha)
            }
        }
        if error != nil, let last = ValueFieldLayout.fields(spec: spec, row: rect, columns: columns).last {
            w.symbol("exclamationmark.triangle.fill", size: 10, center: CGPoint(x: last.rect.maxX + 10, y: rect.midY), color: p.danger)
        }
    }

    /// Everything a property row shows that depends on the document: its value at the playhead (with
    /// its expression), whether the expression fails, and the keyframe navigator.
    struct PropertyRowFacts: Equatable {
        var value: PropertyValue
        var hasError: Bool
        var isAnimated: Bool
        var hasPrevious: Bool
        var hasNext: Bool
        var onKey: Bool
    }

    func propertyRowFacts(_ row: TimelineRow, layer: Layer, composition: Composition, evaluator: Evaluator, time: MediaTime) -> PropertyRowFacts? {
        if isStoredRow(row.path) {
            return storedValue(row.path, in: layer).map {
                PropertyRowFacts(value: $0, hasError: false, isAnimated: false, hasPrevious: false, hasNext: false, onKey: false)
            }
        }
        guard let property = layer.property(at: row.path) else { return nil }
        let address = PropertyAddress(compositionID: composition.id, layerID: layer.id, path: row.path)
        let layerTime = layer.layerTime(at: time)
        let value = evaluator.value(of: address, at: time) ?? property.value(at: layerTime)
        let hasError = property.hasExpression && evaluator.expressionError(for: address, at: time) != nil
        guard property.isAnimated else {
            return PropertyRowFacts(value: value, hasError: hasError, isAnimated: false, hasPrevious: false, hasNext: false, onKey: false)
        }
        let hasPrevious = property.keyframes.first.map { $0.time < layerTime } ?? false
        let hasNext = property.keyframes.last.map { $0.time > layerTime } ?? false
        let onKey = property.keyframe(at: rate.floor(time) - layer.startTime) != nil || property.keyframe(at: layerTime) != nil
        return PropertyRowFacts(value: value, hasError: hasError, isAnimated: true, hasPrevious: hasPrevious, hasNext: hasNext, onKey: onKey)
    }

    // MARK: Expression rows (outline side; the text is drawn in the time area, as After Effects does)

    private func drawExpressionOutline(_ w: inout SceneWriter, row: TimelineRow, layer: Layer, rect: CGRect, composition: Composition,
                                       evaluator: Evaluator, time: MediaTime, palette p: TimelinePalette) {
        guard let expression = layer.property(at: row.path)?.expression else { return }
        let x = OutlineColumns.indentX(row.depth)
        let line = CGRect(x: 0, y: rect.minY, width: rect.width, height: Theme.Timeline.rowHeight)
        w.symbol("equal", size: 11, center: CGPoint(x: x + OutlineColumns.cell / 2, y: line.midY), color: expression.isEnabled ? p.accent : p.muted)
        w.text("Expression: \(row.spec?.name ?? row.name)", style: .body,
               in: CGRect(x: x + OutlineColumns.cell + 2, y: line.minY, width: max(columns.valueX - x - OutlineColumns.cell - 8, 8), height: line.height),
               color: expression.isEnabled ? p.fg : p.muted)
        w.symbol("link", size: 10, center: CGPoint(x: columns.valueX + 8, y: line.midY), color: p.muted)
        let address = PropertyAddress(compositionID: composition.id, layerID: layer.id, path: row.path)
        if expression.isEnabled, let error = evaluator.expressionError(for: address, at: time) {
            w.symbol("exclamationmark.triangle.fill", size: 10, center: CGPoint(x: columns.valueX + 28, y: line.midY), color: p.danger)
            w.text(error.message, style: .body, in: CGRect(x: columns.valueX + 40, y: line.minY, width: max(rect.width - columns.valueX - 48, 8), height: line.height),
                   color: p.danger)
        }
    }
}

extension Layer {
    /// The shape item with `id` anywhere in `items`.
    static func findShapeItem(_ id: UUID, in items: [ShapeItem]) -> ShapeItem? {
        for item in items {
            if item.id == id { return item }
            if let found = findShapeItem(id, in: item.items) { return found }
        }
        return nil
    }
}
