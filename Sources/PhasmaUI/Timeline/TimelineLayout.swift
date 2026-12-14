// OWNER: Timeline workstream. The one geometry every part of the timeline shares: rows ↔ y for the
// outline and the time area together (they scroll as one), time ↔ x for the time area, and the outline's
// columns. A pure value: the Metal canvases, the input layer, hit-testing, accessibility, snapshots and the
// tests all compute from it, so what is drawn is exactly what is hit.
//
// Coordinates: points, origin at the top-left of each canvas, y down. Both canvases have the same top and
// height (the ruler / column headers band, then the rows), so a row's y is the same on both sides.
import CoreGraphics
import Foundation
import PhasmaCore

struct TimelineLayout: Hashable {
    // MARK: Vertical
    /// `rowTops[i]` is row i's top in content coordinates; the last entry is the content's height.
    var rowTops: [CGFloat]
    /// How far the rows are scrolled (content y at the top of the rows viewport).
    var scrollY: CGFloat
    /// The canvas y where the rows viewport starts (under the ruler and column headers).
    var rowsTop: CGFloat
    /// The rows viewport's height.
    var rowsHeight: CGFloat

    // MARK: Horizontal (the time area)
    var timeWidth: CGFloat
    /// Zoom: points per second of composition time.
    var pointsPerSecond: Double
    /// The composition time at x = `leadingInset`.
    var start: MediaTime

    /// Room before time zero so a key on the first frame shows whole.
    static let leadingInset: CGFloat = 8
    static let minPointsPerSecond = 0.5
    static func maxPointsPerSecond(for rate: FrameRate) -> Double { 160 * max(rate.fps, 1) }

    init(rowHeights: [CGFloat], scrollY: CGFloat = 0, rowsTop: CGFloat = Theme.Timeline.rulerHeight, rowsHeight: CGFloat,
         timeWidth: CGFloat, pointsPerSecond: Double, start: MediaTime = .zero) {
        var tops = [CGFloat]()
        tops.reserveCapacity(rowHeights.count + 1)
        var y: CGFloat = 0
        for height in rowHeights {
            tops.append(y)
            y += height
        }
        tops.append(y)
        rowTops = tops
        self.scrollY = scrollY
        self.rowsTop = rowsTop
        self.rowsHeight = rowsHeight
        self.timeWidth = timeWidth
        self.pointsPerSecond = pointsPerSecond
        self.start = start
    }

    var rowCount: Int { rowTops.count - 1 }
    var contentHeight: CGFloat { rowTops[rowTops.count - 1] }
    var maxScrollY: CGFloat { max(contentHeight - rowsHeight, 0) }

    /// Row `index`'s top and bottom in canvas coordinates.
    func rowSpan(_ index: Int) -> (top: CGFloat, bottom: CGFloat) {
        (rowsTop + rowTops[index] - scrollY, rowsTop + rowTops[index + 1] - scrollY)
    }

    /// Row `index` across a canvas `width` wide.
    func rowRect(_ index: Int, width: CGFloat) -> CGRect {
        let span = rowSpan(index)
        return CGRect(x: 0, y: span.top, width: width, height: span.bottom - span.top)
    }

    /// The row under canvas `y`, if any (binary search).
    func row(atY y: CGFloat) -> Int? {
        guard y >= rowsTop, y < rowsTop + rowsHeight else { return nil }
        let content = y - rowsTop + scrollY
        guard content >= 0, content < contentHeight else { return nil }
        var low = 0, high = rowCount
        while low < high - 1 {
            let mid = (low + high) / 2
            if rowTops[mid] <= content { low = mid } else { high = mid }
        }
        return low
    }

    /// The row an insertion at canvas `y` goes before (0…rowCount), for drops and reordering.
    func insertionRow(atY y: CGFloat) -> Int {
        let content = y - rowsTop + scrollY
        guard rowCount > 0 else { return 0 }
        if content <= 0 { return 0 }
        if content >= contentHeight { return rowCount }
        guard let index = row(atY: min(max(y, rowsTop), rowsTop + rowsHeight - 0.5)) else { return rowCount }
        let span = rowSpan(index)
        return y < (span.top + span.bottom) / 2 ? index : index + 1
    }

    /// The rows at least partly inside the viewport: the only ones that prepare geometry.
    var visibleRows: Range<Int> {
        guard rowCount > 0, rowsHeight > 0 else { return 0..<0 }
        let first = row(atY: rowsTop) ?? (scrollY >= contentHeight ? rowCount : 0)
        var last = first
        let bottom = scrollY + rowsHeight
        while last < rowCount && rowTops[last] < bottom { last += 1 }
        return first..<max(first, last)
    }

    // MARK: Time ↔ x

    /// The x of composition time `time`. Exact over the visible range at any zoom.
    func x(for time: MediaTime) -> CGFloat {
        Self.leadingInset + CGFloat(Double(time.ticks - start.ticks) / Double(MediaTime.ticksPerSecond) * pointsPerSecond)
    }

    /// The composition time at `x` (not snapped to a frame).
    func time(atX x: CGFloat) -> MediaTime {
        start + MediaTime(ticks: Int64((Double(x - Self.leadingInset) / pointsPerSecond * Double(MediaTime.ticksPerSecond)).rounded()))
    }

    /// The frame boundary nearest `x`.
    func frameTime(atX x: CGFloat, rate: FrameRate) -> MediaTime { rate.round(time(atX: x)) }

    func width(of duration: MediaTime) -> CGFloat { CGFloat(duration.seconds * pointsPerSecond) }

    func duration(ofWidth width: CGFloat) -> MediaTime {
        MediaTime(ticks: Int64((Double(width) / pointsPerSecond * Double(MediaTime.ticksPerSecond)).rounded()))
    }

    /// The composition time the time area shows, edge to edge.
    var visibleRange: TimeRange { TimeRange(start: time(atX: 0), end: time(atX: timeWidth)) }

    /// A copy zoomed to `pointsPerSecond`, keeping the time under `anchorX` where it was.
    func zoomed(to pointsPerSecond: Double, about anchorX: CGFloat) -> TimelineLayout {
        var result = self
        let anchor = time(atX: anchorX)
        result.pointsPerSecond = pointsPerSecond
        result.start = max(.zero, anchor - result.duration(ofWidth: anchorX - Self.leadingInset))
        return result
    }
}

// MARK: - The outline's columns

/// The outline's column sets (the footer's switches and F4) and their widths.
struct OutlineColumns: Hashable {
    var showsSwitches = true
    var showsModes = true
    var showsParent = true
    var showsTiming = false
    var nameWidth: CGFloat = 188
    var modeWidth: CGFloat = 92
    var parentWidth: CGFloat = 120
    var timingWidth: CGFloat = 76

    static let cell = Theme.Timeline.iconCell
    /// Eye, speaker, solo, lock.
    static let avWidth: CGFloat = cell * 4 + 4
    /// The twirl arrow of a layer row.
    static let twirlX: CGFloat = avWidth
    static let labelX: CGFloat = avWidth + cell
    static let numberX: CGFloat = avWidth + cell + 16
    static let numberWidth: CGFloat = 28
    static let nameX: CGFloat = numberX + numberWidth + 4
    static let switchKinds: [TimelineSwitch] = [.shy, .collapse, .effects, .frameBlend, .motionBlur, .adjustment, .threeD]
    static let nameMinWidth: CGFloat = 96
    static let nameMaxWidth: CGFloat = 480

    var nameRange: ClosedRange<CGFloat> { Self.nameX...(Self.nameX + nameWidth) }

    /// The switches column (six icon cells), if shown.
    var switchesRange: ClosedRange<CGFloat>? {
        guard showsSwitches else { return nil }
        let x = nameRange.upperBound + 4
        return x...(x + Self.cell * CGFloat(Self.switchKinds.count))
    }

    /// Blend mode menu, preserve-transparency (T) and track matte menu.
    var modesRange: ClosedRange<CGFloat>? {
        guard showsModes else { return nil }
        let x = (switchesRange?.upperBound ?? nameRange.upperBound) + 4
        return x...(x + modeWidth * 2 + Self.cell + 8)
    }

    var modeRange: ClosedRange<CGFloat>? { modesRange.map { $0.lowerBound...($0.lowerBound + modeWidth) } }
    var preserveRange: ClosedRange<CGFloat>? { modeRange.map { ($0.upperBound + 4)...($0.upperBound + 4 + Self.cell) } }
    var matteRange: ClosedRange<CGFloat>? { preserveRange.map { ($0.upperBound + 4)...($0.upperBound + 4 + modeWidth) } }

    /// The parent pick whip and menu.
    var parentRange: ClosedRange<CGFloat>? {
        guard showsParent else { return nil }
        let x = (modesRange?.upperBound ?? switchesRange?.upperBound ?? nameRange.upperBound) + 4
        return x...(x + parentWidth)
    }

    /// In, Out, Duration and Stretch.
    var timingRanges: [ClosedRange<CGFloat>] {
        guard showsTiming else { return [] }
        var x = (parentRange?.upperBound ?? modesRange?.upperBound ?? switchesRange?.upperBound ?? nameRange.upperBound) + 4
        return (0..<4).map { _ in
            defer { x += timingWidth }
            return x...(x + timingWidth - 4)
        }
    }

    /// The outline's natural width: every shown column.
    var contentWidth: CGFloat {
        (timingRanges.last?.upperBound ?? parentRange?.upperBound ?? modesRange?.upperBound ?? switchesRange?.upperBound
            ?? nameRange.upperBound) + Theme.space2
    }

    /// The x of a property row's stopwatch or a group row's twirl at `depth`.
    static func indentX(_ depth: Int) -> CGFloat { twirlX + CGFloat(depth) * Theme.Timeline.indent }

    /// Where a property row's value fields start: after the name column (After Effects puts values under
    /// the switches), or after the property's name when that is wider.
    var valueX: CGFloat { nameRange.upperBound + 4 }

    /// The eye, speaker, solo and lock cells, and the property navigator's three cells.
    static func avCell(_ index: Int) -> ClosedRange<CGFloat> {
        let x = 2 + CGFloat(index) * cell
        return x...(x + cell)
    }

    func switchCell(_ kind: TimelineSwitch) -> ClosedRange<CGFloat>? {
        guard let range = switchesRange, let index = Self.switchKinds.firstIndex(of: kind) else { return nil }
        let x = range.lowerBound + CGFloat(index) * Self.cell
        return x...(x + Self.cell)
    }
}

/// The layer switches the outline shows as icon cells.
enum TimelineSwitch: Hashable, CaseIterable {
    case visible, audible, solo, lock
    case shy, collapse, effects, frameBlend, motionBlur, adjustment, threeD

    var name: String {
        switch self {
        case .visible: "Video"
        case .audible: "Audio"
        case .solo: "Solo"
        case .lock: "Lock"
        case .shy: "Shy"
        case .collapse: "Collapse Transformations"
        case .effects: "Effects"
        case .frameBlend: "Frame Blending"
        case .motionBlur: "Motion Blur"
        case .adjustment: "Adjustment Layer"
        case .threeD: "3D Layer"
        }
    }

    /// SF Symbol for the switch when on.
    var symbol: String {
        switch self {
        case .visible: "eye"
        case .audible: "speaker.wave.2"
        case .solo: "circle.fill"
        case .lock: "lock.fill"
        case .shy: "eye.slash"
        case .collapse: "sun.max"
        case .effects: "fx"
        case .frameBlend: "square.stack"
        case .motionBlur: "circle.dotted.circle"
        case .adjustment: "circle.lefthalf.filled"
        case .threeD: "cube"
        }
    }

    func isOn(_ layer: Layer) -> Bool {
        switch self {
        case .visible: layer.switches.isVisible
        case .audible: layer.switches.isAudible
        case .solo: layer.switches.isSolo
        case .lock: layer.switches.isLocked
        case .shy: layer.switches.isShy
        case .collapse: layer.switches.collapsesTransformations
        case .effects: layer.switches.effectsEnabled
        case .frameBlend: layer.switches.blendsFrames
        case .motionBlur: layer.switches.hasMotionBlur
        case .adjustment: layer.switches.isAdjustment
        case .threeD: layer.switches.is3D
        }
    }

    /// False when the switch means nothing for the layer (no sound, no effects…): drawn empty, not hit.
    func applies(to layer: Layer) -> Bool {
        switch self {
        case .audible: layer.hasAudioProperties
        case .effects: !layer.effects.isEmpty
        // Frame blending mixes a footage layer's neighbouring source frames (`LayerSwitches.blendsFrames`).
        case .frameBlend: layer.source.assetID != nil
        case .visible, .collapse, .adjustment, .threeD, .motionBlur: layer.source.camera == nil || self == .visible
        default: true
        }
    }
}
