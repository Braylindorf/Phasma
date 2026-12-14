// OWNER: Viewer workstream. The viewer's performance numbers (measure in release):
//   PHASMA_VIEWER_BENCH=1 swift test -c release -Xswiftc -enable-testing --filter ViewerBench
// Without the variable the measurements run once, small, and only check their results.
import AppKit
import Darwin
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
@Suite struct ViewerBenchTests {
    var isBench: Bool { ProcessInfo.processInfo.environment["PHASMA_VIEWER_BENCH"] != nil }

    /// 50 layers (solids, a few with masks, one animated), all overlays on.
    func scene() throws -> (ViewerHarness, [UUID]) {
        let h = try ViewerHarness(size: PixelSize(width: 1920, height: 1080), viewSize: CGSize(width: 1280, height: 752))
        var ids: [UUID] = []
        for i in 0..<50 {
            var layer = h.solid("L\(i)", size: PixelSize(width: 120, height: 80),
                                at: Vec2(Double(80 + (i % 10) * 180), Double(100 + (i / 10) * 200)),
                                color: RGBAColor(red: Double(i % 7) / 7, green: 0.5, blue: 0.6))
            layer.transform.rotation = .number(Double(i * 7 % 40))
            if i % 5 == 0 { layer.masks = [Mask(path: .ellipse(in: Rect(x: 10, y: 10, width: 100, height: 60)))] }
            if i == 0 {
                var position = AnimatedProperty(.vec2(Vec2(80, 100)), isSpatial: true)
                position.keyframes = [Keyframe(time: .zero, value: .vec2(Vec2(80, 100)), spatialOut: Vec3(300, 0, 0)),
                                      Keyframe(time: MediaTime(seconds: 3), value: .vec2(Vec2(1700, 900)), spatialIn: Vec3(0, -300, 0))]
                layer.transform.position = position
            }
            ids.append(h.add(layer))
        }
        let state = h.session.viewerState
        state.showsGrid = true
        state.showsRulers = true
        state.setGuides([ViewerGuide(axis: .vertical, position: 960), ViewerGuide(axis: .horizontal, position: 540)], in: h.composition.id)
        h.view.layout()
        return (h, ids)
    }

    static func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    static func percentile(_ values: [Double], _ p: Double) -> Double {
        let sorted = values.sorted()
        return sorted[min(Int(Double(sorted.count - 1) * p), sorted.count - 1)]
    }

    @Test func dragCostPerMouseMove() throws {
        let (h, ids) = try scene()
        var s = Selection()
        s.layerIDs = [ids[0]]
        h.session.selection = s
        let moves = isBench ? 400 : 20
        // The model edit alone: what the session does with a moved composition.
        let base = try #require(h.session.beginInteractiveEdit())
        var model: [Double] = []
        for i in 0..<moves {
            var moved = base
            moved.setValue(.vec2(Vec2(80 + Double(i), 100)), of: .position, layer: ids[3], at: .zero)
            let t0 = Self.now()
            h.session.previewInteractiveEdit(moved)
            model.append(Double(Self.now() - t0) / 1e6)
        }
        h.session.cancelInteractiveEdit()
        // A real drag through the viewer: the tool's own math, snapping, the same session call and
        // rebuilding the overlay scene.
        h.session.isSnappingEnabled = true
        s.layerIDs = [ids[3]]
        h.session.selection = s
        let start = h.world(ids[3], Vec2(60, 40))
        h.controller.mouseDown(h.event(start))
        var drag: [Double] = []
        for i in 1...moves {
            let e = h.event(start + Vec2(Double(i) * 0.7, Double(i % 13)))
            let t0 = Self.now()
            h.controller.mouseDragged(e)
            drag.append(Double(Self.now() - t0) / 1e6)
        }
        h.controller.mouseUp(h.event(start + Vec2(Double(moves) * 0.7, 0)))
        #expect(h.session.undoName == "Move")
        let m50 = Self.percentile(model, 0.5), d50 = Self.percentile(drag, 0.5), d95 = Self.percentile(drag, 0.95), m95 = Self.percentile(model, 0.95)
        print(String(format: "VIEWER BENCH drag per mouse-move (50 layers, all overlays): total p50 %.3f ms p95 %.3f ms; model edit p50 %.3f ms p95 %.3f ms; viewer's own share p50 %.3f ms",
                     d50, d95, m50, m95, d50 - m50))
    }

    @Test func overlayRedrawWithFiftyLayersSelected() throws {
        let (h, ids) = try scene()
        var s = Selection()
        s.layerIDs = Set(ids)
        h.session.selection = s
        let runs = isBench ? 200 : 5
        var build: [Double] = [], draw: [Double] = []
        let size = h.view.overlay.bounds.size
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try #require(CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2), bitsPerComponent: 8, bytesPerRow: 0,
                                         space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.translateBy(x: 0, y: size.height * 2)
        ctx.scaleBy(x: 2, y: -2)
        var scene = h.controller.buildScene()
        #expect(scene.boxes.count == 50 && scene.motionPaths.count == 1 && scene.paths.count == 10)
        for _ in 0..<runs {
            let t0 = Self.now()
            scene = h.controller.buildScene()
            let t1 = Self.now()
            ctx.clear(CGRect(origin: .zero, size: size))
            OverlayRenderer.draw(scene, in: ctx, bounds: CGRect(origin: .zero, size: size))
            ctx.flush()
            let t2 = Self.now()
            build.append(Double(t1 - t0) / 1e6)
            draw.append(Double(t2 - t1) / 1e6)
        }
        // In a window the overlay's layer draws asynchronously: the main thread records, Core
        // Animation rasterises elsewhere. Time what the main thread spends in `display()`.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 752), styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = h.view
        h.view.layout()
        h.controller.refresh()
        var record: [Double] = []
        let layer = try #require(h.view.overlay.layer)
        #expect(layer.drawsAsynchronously)
        for i in 0..<runs {
            var scene = h.controller.scene
            scene.mapping.origin.x += CGFloat(i % 2) // a different picture each time
            h.view.overlay.scene = scene
            let t0 = Self.now()
            layer.setNeedsDisplay()
            layer.displayIfNeeded()
            record.append(Double(Self.now() - t0) / 1e6)
        }
        window.contentView = nil
        print(String(format: "VIEWER BENCH 50 layers selected: scene build p50 %.3f ms p95 %.3f ms; full rasterisation in Core Graphics (2x, 1280x752) p50 %.3f ms p95 %.3f ms; main thread with asynchronous layer drawing p50 %.3f ms p95 %.3f ms",
                     Self.percentile(build, 0.5), Self.percentile(build, 0.95), Self.percentile(draw, 0.5), Self.percentile(draw, 0.95),
                     Self.percentile(record, 0.5), Self.percentile(record, 0.95)))
    }

    /// With a selection showing and nothing moving, the viewer does no work: no timers, no redraws.
    @Test func idleWithASelectionDoesNothing() throws {
        let (h, ids) = try scene()
        var s = Selection()
        s.layerIDs = Set(ids.prefix(5))
        h.session.selection = s
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 752), styleMask: [.borderless], backing: .buffered, defer: true)
        window.contentView = h.view
        // Let the first frame and any observation callbacks settle.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        let sceneBefore = h.controller.scene
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let cpu0 = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
        let seconds = isBench ? 3.0 : 0.3
        let t0 = Self.now()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
        let wall = Double(Self.now() - t0) / 1e9
        getrusage(RUSAGE_SELF, &usage)
        let cpu1 = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
        #expect(h.controller.scene == sceneBefore)
        print(String(format: "VIEWER BENCH idle with a selection: %.2f%% CPU of one core over %.1f s (whole test process)", (cpu1 - cpu0) / wall * 100, wall))
        window.contentView = nil
    }
}
