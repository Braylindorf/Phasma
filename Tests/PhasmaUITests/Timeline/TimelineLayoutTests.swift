// OWNER: Timeline workstream. The shared geometry and the row model: time ↔ x at every zoom, rows ↔ y with
// expanded groups and tall expression rows, the outline's reveal and search filters, key hit areas, and
// virtualisation (a thousand layers prepare only the visible rows).
import AppKit
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
@Suite struct TimelineLayoutTests {
    @Test func timeAndXRoundTripAtEveryZoom() {
        for rate in [FrameRate.fps23_976, .fps24, .fps25, .fps29_97, .fps30, .fps59_94, .fps60] {
            for pps in [0.5, 3, 37.5, 60, 600, Double(160) * rate.fps] {
                for start in [MediaTime.zero, rate.time(ofFrame: 1234)] {
                    let layout = TimelineLayout(rowHeights: [], rowsHeight: 100, timeWidth: 1000, pointsPerSecond: pps, start: start)
                    for frame in stride(from: rate.frameIndex(at: start), through: rate.frameIndex(at: start) + 400, by: 7) {
                        let time = rate.time(ofFrame: frame)
                        let x = layout.x(for: time)
                        #expect(layout.frameTime(atX: x, rate: rate) == time, "rate \(rate.fps) pps \(pps) frame \(frame)")
                        #expect(abs(layout.x(for: layout.time(atX: x)) - x) < 1e-6)
                    }
                    // Width and duration are inverses.
                    #expect(abs(layout.width(of: layout.duration(ofWidth: 250)) - 250) < 1e-6)
                }
            }
        }
    }

    @Test func zoomKeepsTheTimeUnderTheAnchor() {
        let layout = TimelineLayout(rowHeights: [], rowsHeight: 100, timeWidth: 1000, pointsPerSecond: 60, start: MediaTime(seconds: 3))
        let anchor: CGFloat = 400
        let before = layout.time(atX: anchor)
        let zoomed = layout.zoomed(to: 240, about: anchor)
        #expect(abs(zoomed.x(for: before) - anchor) < 0.01)
    }

    @Test func rowsAndYAgreeWithMixedHeights() {
        let heights: [CGFloat] = [28, 28, 44, 28, 140, 28, 28]
        var layout = TimelineLayout(rowHeights: heights, rowsTop: 40, rowsHeight: 200, timeWidth: 500, pointsPerSecond: 60)
        #expect(layout.contentHeight == heights.reduce(0, +))
        for scroll in [CGFloat(0), 13, 100, layout.maxScrollY] {
            layout.scrollY = scroll
            for index in heights.indices {
                let span = layout.rowSpan(index)
                let mid = (span.top + span.bottom) / 2
                if mid >= 40 && mid < 240 { #expect(layout.row(atY: mid) == index) }
                #expect(span.bottom - span.top == heights[index])
            }
            // Visible rows cover exactly the viewport.
            let visible = layout.visibleRows
            #expect(layout.rowSpan(visible.lowerBound).top <= 40)
            #expect(layout.rowSpan(visible.upperBound - 1).bottom >= min(240, layout.rowsTop + layout.contentHeight - scroll))
        }
        layout.scrollY = 0
        #expect(layout.row(atY: 39) == nil && layout.row(atY: 240) == nil)
        #expect(layout.insertionRow(atY: 41) == 0 && layout.insertionRow(atY: 40 + 27) == 1)
        #expect(layout.insertionRow(atY: 40 + layout.contentHeight + 50) == heights.count)
        #expect(TimelineLayout(rowHeights: [], rowsHeight: 100, timeWidth: 10, pointsPerSecond: 1).visibleRows.isEmpty)
    }

    @Test func twirlsRevealsAndSearchBuildTheRows() throws {
        let h = try TimelineHarness()
        let layerCount = h.composition.layers.count
        // Shy "Bar 4" shows until the composition hides shy layers.
        #expect(h.panel.rows.count == layerCount)
        h.session.editComposition("Hide Shy") { $0.hidesShyLayers = true }
        h.sync()
        #expect(h.panel.rows.count == layerCount - 1 && !h.panel.rows.contains { $0.name == "Bar 4" })

        // Twirling a layer shows its top-level groups; a group shows its properties.
        h.panel.toggleTwirl(row: h.row(of: "Title")!, recursive: false)
        let titleRows = h.panel.rows.filter { $0.layerID == h.layer("Title").id }
        #expect(titleRows.map(\.name) == ["Title", "Text", "Transform"])
        h.openTransform("Title")
        #expect(h.row(of: "Title", path: .position) != nil && h.row(of: "Title", path: .opacity) != nil)

        // P on the selected layer: only Position, directly under the layer.
        h.panel.outline = OutlineState()
        h.panel.outlineDidChange()
        h.panel.selectRow(h.row(of: "Orbit")!, flags: [])
        h.letter("p")
        var orbit = h.panel.rows.filter { $0.layerID == h.layer("Orbit").id }
        #expect(orbit.map(\.name) == ["Orbit", "Position"] && orbit[1].depth == 1)
        // ⇧R adds rotation; pressing R alone again on a layer showing only rotation closes it.
        h.letter("r", flags: .shift)
        orbit = h.panel.rows.filter { $0.layerID == h.layer("Orbit").id }
        #expect(Set(orbit.dropFirst().map(\.path)) == [.position, .rotation])
        h.letter("r")
        h.letter("r")
        #expect(h.panel.rows.filter { $0.layerID == h.layer("Orbit").id }.count == 1)

        // U: animated properties, with their groups.
        h.letter("u")
        orbit = h.panel.rows.filter { $0.layerID == h.layer("Orbit").id }
        #expect(orbit.map(\.name) == ["Orbit", "Transform", "Rotation"])

        // Search shows matching properties under every layer, and hides layers with no match.
        h.panel.setSearch("opac")
        let matches = h.panel.rows.filter { $0.kind == .property }
        #expect(!matches.isEmpty && matches.allSatisfy { $0.name == "Opacity" || $0.name == "Mask Opacity" })
        h.panel.setSearch("Background")
        #expect(h.panel.rows.filter { $0.kind == .layer }.map(\.name) == ["Background"])
        h.panel.setSearch("")
    }

    @Test func expressionRowsAreAsTallAsTheirText() throws {
        let h = try TimelineHarness()
        h.openTransform("Spinner")
        let index = try #require(h.panel.rows.firstIndex { $0.kind == .expression && $0.layerID == h.layer("Spinner").id })
        #expect(h.panel.rows[index].height == Theme.Timeline.rowHeight)
        #expect(TimelineRowBuilder.expressionHeight("a\nb\nc\nd") == 4 * Theme.Timeline.expressionLineHeight + Theme.space2)
        #expect(TimelineRowBuilder.expressionHeight(String(repeating: "x\n", count: 40)) == 8 * Theme.Timeline.expressionLineHeight + Theme.space2)
    }

    @Test func keyHitAreasMatchTheDrawnIcons() throws {
        let h = try TimelineHarness()
        h.openTransform("Title")
        let row = try #require(h.row(of: "Title", path: .opacity))
        let time = h.keyTime("Title", .opacity, 1)
        let centre = h.timePoint(time, row: row)
        guard case .key(let hitRow, let ref) = h.panel.hit(centre) else { Issue.record("no key at its centre"); return }
        #expect(hitRow == row && ref.keyframeID == h.layer("Title").transform.opacity.keyframes[1].id)
        let edge = CGPoint(x: centre.x + Theme.Timeline.keyHitRadius - 0.5, y: centre.y)
        if case .key = h.panel.hit(edge) {} else { Issue.record("the edge of the hit area missed") }
        let outside = CGPoint(x: centre.x + Theme.Timeline.keyHitRadius + 1.5, y: centre.y)
        if case .key = h.panel.hit(outside) { Issue.record("a key was hit outside its area") }
        // The layer bar's edges and body.
        let titleRow = try #require(h.row(of: "Title"))
        let bar = h.panel.barRect(for: h.layer("Title"), in: h.panel.metrics.rowRect(titleRow, width: h.panel.timeWidth))
        #expect(h.panel.hit(CGPoint(x: h.panel.timeFrame.minX + bar.maxX - 1, y: bar.midY)) == .bar(row: titleRow, .end))
        #expect(h.panel.hit(CGPoint(x: h.panel.timeFrame.minX + bar.midX + 37, y: bar.midY)) == .bar(row: titleRow, .body))
    }

    @Test func aThousandLayersPrepareOnlyTheVisibleRows() throws {
        let small = try TimelineHarness(TimelineDemo.makeLargeComposition(layers: 30, keysPerLayer: 20))
        let large = try TimelineHarness(TimelineDemo.makeLargeComposition(layers: 1000, keysPerLayer: 20))
        #expect(large.panel.rows.count == 1000)
        let visible = large.panel.metrics.visibleRows
        #expect(visible.count <= Int(large.panel.metrics.rowsHeight / Theme.Timeline.rowHeight) + 2)
        _ = small.panel.measureFrame()
        _ = large.panel.measureFrame()
        // The same viewport draws about the same number of instances, whatever the composition's size.
        let smallCount = small.panel.outlineCanvas.lastSceneInstanceCount + small.panel.timeCanvas.lastSceneInstanceCount
        let largeCount = large.panel.outlineCanvas.lastSceneInstanceCount + large.panel.timeCanvas.lastSceneInstanceCount
        #expect(largeCount < smallCount * 2 + 200)
        // Scrolled to the end, the last layer's row is visible and nothing else beyond the viewport is.
        large.panel.scroll(toY: .greatestFiniteMagnitude)
        #expect(large.panel.metrics.visibleRows.upperBound == 1000)
        #expect(large.panel.metrics.visibleRows.count == visible.count || large.panel.metrics.visibleRows.count == visible.count + 1)
    }

    @Test func shaderStructsMatchTheirMetalLayout() {
        #expect(MemoryLayout<ShapeInstance>.stride == 96)
        #expect(MemoryLayout<SpriteInstance>.stride == 64)
        #expect(MemoryLayout<TimelineUniforms>.stride == 16)
    }

    @Test func keyIconsFollowInterpolation() {
        var key = Keyframe(time: .zero, value: .number(0))
        #expect(KeyIcon(key) == KeyIcon(left: .diamond, right: .diamond, isRoving: false))
        key.interpolationOut = .hold
        #expect(KeyIcon(key).right == .square && KeyIcon(key).left == .diamond)
        key.interpolationIn = .bezier
        key.interpolationOut = .bezier
        key.easeIn = [TemporalEase(influence: 1.0 / 6.0, speed: 5)]
        key.easeOut = [TemporalEase(influence: 1.0 / 6.0, speed: 5)]
        #expect(KeyIcon(key).left == .hourglass && KeyIcon(key).right == .hourglass)
        // The circle is for handles Auto Bézier chose: the model says so.
        key.isAutoBezier = true
        #expect(KeyIcon(key).left == .circle && KeyIcon(key).right == .circle)
        key.isAutoBezier = false
        key.easeOut = [TemporalEase(influence: 0.4, speed: 5)]
        #expect(KeyIcon(key).left == .hourglass)
    }
}

extension KeyIcon {
    init(left: KeyIconShape, right: KeyIconShape, isRoving: Bool) {
        self.init(Keyframe(time: .zero, value: .number(0)))
        self.left = left
        self.right = right
        self.isRoving = isRoving
    }
}
