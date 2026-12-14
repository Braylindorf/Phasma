// OWNER: Viewer workstream. The composition ↔ view mapping and the viewport.
import AppKit
import Foundation
import Testing
import PhasmaCore
import PhasmaRender
@testable import PhasmaUI

@MainActor
@Suite struct ViewerMappingTests {
    let sizes = [PixelSize(width: 1920, height: 1080), PixelSize(width: 400, height: 200), PixelSize(width: 1, height: 1),
                 PixelSize(width: 3840, height: 2160), PixelSize(width: 720, height: 1280)]
    let zooms: [ViewerZoom] = [.fit, .fitUpTo100, .percent(0.015), .percent(0.125), .percent(1), .percent(4), .percent(32)]
    let pans = [CGPoint.zero, CGPoint(x: 137.25, y: -41.5), CGPoint(x: -4000, y: 2500)]

    @Test func mappingRoundTripsAtEveryZoomPanAndScale() {
        let points = [Vec2(0, 0), Vec2(1, 1), Vec2(-50.5, 1234.75), Vec2(1920, 1080), Vec2(0.333, 0.667)]
        for size in sizes {
            for zoom in zooms {
                for pan in pans {
                    for backing in [1.0, 2.0, 3.0] as [CGFloat] {
                        let m = Viewport(zoom: zoom, pan: pan).mapping(viewSize: CGSize(width: 900, height: 600), compositionSize: size, backingScale: backing)
                        for p in points {
                            let back = m.composition(m.view(p))
                            #expect(abs(back.x - p.x) <= 1e-9 * max(1, abs(p.x)) && abs(back.y - p.y) <= 1e-9 * max(1, abs(p.y)))
                        }
                        let v = CGPoint(x: 451.5, y: 12.25)
                        let there = m.view(m.composition(v))
                        #expect(abs(there.x - v.x) < 1e-9 && abs(there.y - v.y) < 1e-9)
                    }
                }
            }
        }
    }

    @Test func percentZoomIsScreenPixelsPerCompositionPixel() {
        let size = PixelSize(width: 1920, height: 1080)
        for backing in [1.0, 2.0] as [CGFloat] {
            let m = Viewport(zoom: .percent(1)).mapping(viewSize: CGSize(width: 800, height: 600), compositionSize: size, backingScale: backing)
            #expect(m.scale * backing == 1) // 100%: one screen pixel each
            let fit = Viewport(zoom: .fitUpTo100).mapping(viewSize: CGSize(width: 4000, height: 4000), compositionSize: size, backingScale: backing)
            #expect(fit.scale * backing == 1) // never past 100%
        }
        let fit = Viewport(zoom: .fit).mapping(viewSize: CGSize(width: 960, height: 1000), compositionSize: size, backingScale: 2)
        #expect(fit.scale == 0.5 && fit.origin.x == 0) // width-limited, centred vertically
        #expect(abs(fit.origin.y - (1000 - 540) / 2) < 1e-12)
    }

    @Test func zoomingAboutAPointKeepsThatPointStill() {
        let size = PixelSize(width: 1920, height: 1080), view = CGSize(width: 1000, height: 700)
        var viewport = Viewport()
        let anchor = CGPoint(x: 712.5, y: 203.25)
        let before = viewport.mapping(viewSize: view, compositionSize: size, backingScale: 2).composition(anchor)
        for percent in [0.5, 2, 8, 32, 0.05] {
            viewport.zoom(to: percent, about: anchor, viewSize: view, compositionSize: size, backingScale: 2)
            let after = viewport.mapping(viewSize: view, compositionSize: size, backingScale: 2).composition(anchor)
            #expect(near(before, after, 1e-9))
        }
        // Steps follow the menu and stop at the ends.
        #expect(viewport.steppedPercent(1, current: 1) == 2 && viewport.steppedPercent(-1, current: 1) == 0.5)
        #expect(viewport.steppedPercent(1, current: 32) == 32 && viewport.steppedPercent(-1, current: 0.015) == 0.015)
        #expect(viewport.steppedPercent(1, current: 0.42) == 0.5)
    }

    @Test func panningFromFitStartsFromTheFittedSize() {
        var viewport = Viewport()
        let size = PixelSize(width: 400, height: 200), view = CGSize(width: 800, height: 800)
        let fitted = viewport.pictureRect(viewSize: view, compositionSize: size, backingScale: 2)
        viewport.pan(by: CGPoint(x: 10, y: -5), viewSize: view, compositionSize: size, backingScale: 2)
        let moved = viewport.pictureRect(viewSize: view, compositionSize: size, backingScale: 2)
        #expect(abs(moved.width - fitted.width) < 1e-9 && abs(moved.minX - fitted.minX - 10) < 1e-9 && abs(moved.minY - fitted.minY + 5) < 1e-9)
    }

    /// The overlay's mapping comes from where `ViewerView` really draws the picture, so it must agree
    /// with the viewport's own arithmetic (y flipped, pan sign) at every zoom.
    @Test func overlayMappingMatchesTheMetalViewsPicture() throws {
        let h = try ViewerHarness(size: PixelSize(width: 1920, height: 1080))
        for viewport in [Viewport(), Viewport(zoom: .percent(1), pan: CGPoint(x: 40, y: 25)), Viewport(zoom: .percent(4), pan: CGPoint(x: -300, y: 120)),
                         Viewport(zoom: .fitUpTo100)] {
            h.controller.setViewport(viewport)
            let expected = viewport.mapping(viewSize: h.view.overlay.bounds.size, compositionSize: h.composition.size, backingScale: 2)
            let actual = h.controller.mapping
            #expect(abs(actual.scale - expected.scale) < 1e-9)
            #expect(abs(actual.origin.x - expected.origin.x) < 1e-9 && abs(actual.origin.y - expected.origin.y) < 1e-9)
        }
    }

    @Test func zoomToolAndKeysStepAboutTheirPoint() throws {
        let h = try ViewerHarness()
        h.session.tool = .zoom
        let target = Vec2(300, 50)
        let before = h.point(target)
        h.controller.mouseDown(h.event(target))
        h.controller.mouseUp(h.event(target))
        #expect(near(h.controller.mapping.composition(before), target, 1e-9))
        let percent = h.controller.currentPercent()
        // ⌥-click steps out (on release: a drag would draw a rectangle to frame).
        h.controller.mouseDown(PointerEvent(location: before, modifiers: .option))
        h.controller.mouseUp(PointerEvent(location: before, modifiers: .option))
        #expect(h.controller.currentPercent() < percent)
        h.view.zoomTo100(nil)
        #expect(h.controller.currentPercent() == 1)
        h.view.zoomIn(nil)
        #expect(h.controller.currentPercent() == 2)
        h.view.zoomToFit(nil)
        #expect(h.controller.viewport.zoom == .fit)
    }
}
