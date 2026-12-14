// OWNER: Timeline workstream. The timeline's performance numbers (run in release, on request only — the
// numbers depend on the machine, so nothing here asserts a time):
//   PHASMA_TIMELINE_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter TimelineBenchTests
// A 1,000-layer, 20,000-keyframe composition: CPU time to build and encode a panel frame while scrolling
// and zooming (collapsed, revealed and in the graph editor), main-thread time per mouse event for a
// keyframe drag and a playhead scrub (with the model edit measured separately), and what a playhead move
// redraws.
import AppKit
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
@Suite struct TimelineBenchTests {
    nonisolated private static var enabled: Bool { ProcessInfo.processInfo.environment["PHASMA_TIMELINE_BENCH"] != nil }

    private func stats(_ samples: [Double]) -> String {
        let sorted = samples.sorted()
        func ms(_ v: Double) -> String { String(format: "%.3f ms", v * 1000) }
        return "median \(ms(sorted[sorted.count / 2])), p95 \(ms(sorted[Int(Double(sorted.count - 1) * 0.95)])), max \(ms(sorted.last!)) (n=\(sorted.count))"
    }

    private func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    @Test(.enabled(if: enabled)) func panelFramesAndEvents() throws {
        let composition = TimelineDemo.makeLargeComposition(layers: 1000, keysPerLayer: 20)
        let h = try TimelineHarness(composition, size: CGSize(width: 1920, height: 640))
        var lines: [String] = ["Timeline bench: 1,000 layers, \(composition.layers.reduce(0) { $0 + $1.animatedProperties().reduce(0) { $0 + $1.property.keyframes.count } }) keyframes, 1920×640 pt at 2×"]
        _ = h.panel.measureFrame()

        func frames(_ label: String, steps: Int = 240, _ change: (Int) -> Void) {
            var samples: [Double] = []
            for i in 0..<steps {
                change(i)
                let (outline, time) = h.panel.measureFrame()
                samples.append(outline + time)
            }
            lines.append("\(label): \(stats(samples))")
        }
        frames("Scroll, collapsed (both canvases)") { i in h.panel.scroll(toY: CGFloat(i % 120) * 230) }
        frames("Zoom, collapsed") { i in h.panel.zoom(to: 20 * pow(1.03, Double(i % 120)), aboutX: 300) }
        h.panel.fitTime(h.composition)
        // U on every layer: 3,000 rows.
        h.panel.reveal(.animated, additive: false)
        lines.append("Rows after U on every layer: \(h.panel.rows.count)")
        frames("Scroll, revealed") { i in h.panel.scroll(toY: CGFloat(i % 120) * 700) }
        // The graph editor with two properties of the first layer.
        let first = h.composition.layers[0]
        var selection = Selection()
        selection.layerIDs = [first.id]
        selection.properties = [PropertyAddress(compositionID: h.composition.id, layerID: first.id, path: .position),
                                PropertyAddress(compositionID: h.composition.id, layerID: first.id, path: .opacity)]
        h.session.selection = selection
        h.panel.scroll(toY: 0)
        h.panel.showsGraphEditor = true
        h.panel.graphMode = .value
        h.sync()
        frames("Graph editor, zooming", steps: 120) { i in h.panel.zoom(to: 20 * pow(1.03, Double(i)), aboutX: 300) }
        h.panel.showsGraphEditor = false

        // A keyframe drag: main-thread time per mouse move, and the model's share of it.
        h.panel.fitTime(h.composition)
        guard let row = h.panel.rows.firstIndex(where: { $0.kind == .property && $0.path == .opacity && $0.layerID == first.id }) else { return }
        let key = first.startTime + first.transform.opacity.keyframes[3].time
        let start = h.timePoint(key, row: row)
        h.press(start)
        var drag: [Double] = [], refresh: [Double] = []
        for i in 1...120 {
            let point = CGPoint(x: start.x + CGFloat(i % 40) * 3, y: start.y)
            let t0 = now()
            h.move(point)
            let t1 = now()
            // What the host's projectDidChange costs the panel for the edit (rows, layout, redraw requests).
            h.sync()
            refresh.append(now() - t1)
            drag.append(now() - t0)
        }
        // The refresh's parts, on the dragged project.
        var compare: [Double] = [], rebuild: [Double] = [], layoutTimes: [Double] = []
        let shown = h.session.project
        var copy = shown
        copy.compositions[0].layers[0].name += " "
        for _ in 0..<60 {
            var t0 = now()
            _ = copy == shown
            compare.append(now() - t0)
            t0 = now()
            h.panel.rebuildRows()
            rebuild.append(now() - t0)
            t0 = now()
            h.panel.updateLayout()
            layoutTimes.append(now() - t0)
        }
        h.release(start)
        lines.append("Keyframe drag, per mouse move (panel + session preview edit + panel refresh): \(stats(drag))")
        lines.append("  refresh parts — project comparison \(stats(compare)); rows \(stats(rebuild)); layout \(stats(layoutTimes))")
        lines.append("  of which the panel's refresh after the edit (\(h.panel.rows.count) rows): \(stats(refresh))")
        // The session's own cost for the same edit (the model edit, change set and preview hand-off).
        let base = try #require(h.session.beginInteractiveEdit())
        var model: [Double] = []
        let locator = KeyframeLocator(layerID: first.id, path: .opacity, keyframeID: first.transform.opacity.keyframes[3].id)
        for i in 1...120 {
            let t0 = now()
            var moved = base
            moved.moveKeyframes([locator], by: h.frames(i % 40))
            h.session.previewInteractiveEdit(moved)
            model.append(now() - t0)
        }
        h.session.cancelInteractiveEdit()
        lines.append("  of which the model edit and preview hand-off: \(stats(model))")

        // A playhead scrub: per mouse move.
        h.press(h.rulerPoint(h.seconds(1)))
        var scrub: [Double] = []
        for i in 1...120 {
            let point = h.rulerPoint(h.seconds(1 + Double(i % 50) * 0.1))
            let t0 = now()
            h.panel.inputMouseDragged(to: point, event: h.mouseEvent(.leftMouseDragged, point))
            scrub.append(now() - t0)
        }
        h.release(h.rulerPoint(h.seconds(2)))
        lines.append("Playhead scrub, per mouse move: \(stats(scrub))")
        // What a playhead move redraws: the playhead layers, and the outline only when an animated value shows.
        let timeRequests = h.panel.timeCanvas.requestCount
        for i in 0..<30 { h.session.preview.seek(to: h.frames(i)); h.panel.updatePlayhead() }
        lines.append("Time-canvas redraw requests from 30 playhead moves: \(h.panel.timeCanvas.requestCount - timeRequests)")
        let report = lines.joined(separator: "\n")
        print(report)
        if let path = ProcessInfo.processInfo.environment["PHASMA_TIMELINE_BENCH_OUT"] {
            try report.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
}
