// OWNER: Timeline workstream (B1). The three gestures the benchmark gate times — an Effect Controls scrub,
// a layer drag in the viewer and a keyframe drag in the timeline — with every panel that follows the
// session listening, asserting what each one does per event, so a budget can't regress silently: how
// many overlay scenes the viewer builds, which timeline canvases are asked to redraw, how many Effect
// Controls cells are evaluated.
import AppKit
import Foundation
import Testing
import PhasmaCore
import PhasmaEngine
@testable import PhasmaUI

@MainActor
@Suite struct GestureCountTests {
    /// The timeline's demo composition with every follower of the session attached: the timeline, the
    /// viewer and the session observer (which feeds Effect Controls). "Title" is selected and has the
    /// diagnostics' control-layout effect.
    @MainActor struct Scene {
        let h: TimelineHarness
        let viewer: CompositionViewerView
        let observer: SessionObserver
        let title: UUID
        let effect: UUID
        var session: EditorSession { h.session }
        var timeline: TimelinePanelView { h.panel }
    }

    func scene() throws -> Scene {
        EffectCatalog.register([DemoProject.probeDescriptor])
        let h = try TimelineHarness()
        let title = h.layer("Title").id
        let instance = DemoProject.probeDescriptor.makeInstance()
        h.session.editComposition("Effect") { $0.updateLayer(title) { $0.effects.append(instance) } }
        let viewer = CompositionViewerView(session: h.session)
        viewer.frame = NSRect(x: 0, y: 0, width: 1000, height: 640)
        viewer.layout()
        let observer = SessionObserver(session: h.session)
        h.session.selectLayers([title])
        viewer.sessionDidChangeForTests()
        observer.refreshAll()
        h.sync()
        return Scene(h: h, viewer: viewer, observer: observer, title: title, effect: instance.id)
    }

    /// Counts across `body`.
    struct Counts {
        var overlayBuilds = 0, overlayRedraws = 0, outlineRequests = 0, timeRequests = 0, cellsEvaluated = 0, sectionRebuilds = 0
        var timelineRowUpdates = 0, timelineFull = 0, submissions = 0
    }

    func count(_ s: Scene, _ body: () -> Void) -> Counts {
        let v = s.viewer.activity, t = s.timeline.activity, o = s.observer.activity
        let submissions = ActivityCounters.snapshot()
        body()
        let v2 = s.viewer.activity, t2 = s.timeline.activity, o2 = s.observer.activity
        return Counts(overlayBuilds: v2.overlayBuilds - v.overlayBuilds, overlayRedraws: v2.overlayRedraws - v.overlayRedraws,
                      outlineRequests: t2.outlineRequests - t.outlineRequests, timeRequests: t2.timeRequests - t.timeRequests,
                      cellsEvaluated: o2.cellsEvaluated - o.cellsEvaluated, sectionRebuilds: o2.sectionRebuilds - o.sectionRebuilds,
                      timelineRowUpdates: t2.rowUpdates - t.rowUpdates, timelineFull: t2.fullRefreshes - t.fullRefreshes,
                      submissions: ActivityCounters.snapshot().since(submissions)[.timelineSubmission])
    }

    @Test func anEffectControlsScrubTouchesOneCellAndNothingElse() throws {
        let s = try scene()
        let path = PropertyPath(["effects", s.effect.uuidString, "amount"])
        #expect(s.observer.effectControls.sections.first?.rows.contains { $0.path == path } == true)
        let base = try #require(s.session.beginInteractiveEdit())
        let time = s.session.currentTime
        let events = 12
        let counts = count(s) {
            for step in 1...events {
                var changed = base
                changed.setValue(.number(Double(step * 3)), of: path, layer: s.title, at: time)
                s.session.previewInteractiveEdit(changed)
            }
        }
        s.session.commitInteractiveEdit("Change Amount")
        // The cell shows the value scrubbed to.
        #expect(s.observer.effectControls.cell(path).value == .number(Double(events * 3)))
        // One cell per event (the scrubbed one); no section rebuilt; no overlay scene (an amount moves no
        // outline); no timeline canvas asked to redraw (Amount isn't revealed there).
        #expect(counts.cellsEvaluated == events)
        #expect(counts.sectionRebuilds == 0)
        #expect(counts.overlayBuilds == 0)
        #expect(counts.outlineRequests == 0 && counts.timeRequests == 0 && counts.timelineFull == 0)
        #expect(counts.submissions == 0)
    }

    @Test func revealedScrubbedPropertiesRedrawTheTimeline() throws {
        let s = try scene()
        let path = PropertyPath(["effects", s.effect.uuidString, "amount"])
        // Reveal the effect's parameters: the row now shows the value, so it must redraw.
        s.timeline.outline.expandedLayers.insert(s.title)
        s.timeline.outline.expandedGroups.insert(GroupKey(layerID: s.title, path: PropertyPath(["effects"])))
        s.timeline.outline.expandedGroups.insert(GroupKey(layerID: s.title, path: PropertyPath(["effects", s.effect.uuidString])))
        s.timeline.outlineDidChange()
        let row = try #require(s.timeline.rows.firstIndex { $0.layerID == s.title && $0.path == path })
        s.timeline.scrollToReveal(row: row)
        let base = try #require(s.session.beginInteractiveEdit())
        let counts = count(s) {
            var changed = base
            changed.setValue(.number(7), of: path, layer: s.title, at: s.session.currentTime)
            s.session.previewInteractiveEdit(changed)
        }
        s.session.cancelInteractiveEdit()
        // The value shown changed (the outline); Amount has no keys, so the time area shows nothing new.
        #expect(counts.outlineRequests == 1 && counts.timeRequests == 0)
        #expect(counts.overlayBuilds == 0)
    }

    @Test func aViewerLayerDragBuildsOneOverlayPerEventAndNoTimelineFrame() throws {
        let s = try scene()
        let viewer = s.viewer.controller
        let composition = try #require(s.session.composition)
        let poses = viewer.poses(for: [s.title], in: composition)
        let box = try #require(poses[s.title]).compositionBox
        let origin = viewer.mapping.view(Vec2(box.x + box.width / 2, box.y + box.height / 2))
        viewer.mouseDown(PointerEvent(location: origin))
        let events = 10
        // The first move turns the press into a drag (beginInteractiveEdit); count the moves after it.
        viewer.mouseDragged(PointerEvent(location: CGPoint(x: origin.x + 4, y: origin.y)))
        let counts = count(s) {
            for step in 1...events { viewer.mouseDragged(PointerEvent(location: CGPoint(x: origin.x + 4 + CGFloat(step), y: origin.y))) }
        }
        viewer.mouseUp(PointerEvent(location: CGPoint(x: origin.x + 4 + CGFloat(events), y: origin.y)))
        #expect(s.session.undoName == "Move")
        // One scene per move, and each differs (the box moved).
        #expect(counts.overlayBuilds == events && counts.overlayRedraws == events)
        // The title is collapsed in the timeline: a position change shows nowhere there.
        #expect(counts.outlineRequests == 0 && counts.timeRequests == 0 && counts.timelineFull == 0)
        // Effect Controls shows effects only: nothing to evaluate for a position.
        #expect(counts.cellsEvaluated == 0 && counts.sectionRebuilds == 0)
    }

    @Test func aTimelineKeyDragRebuildsNoOverlayAndOnlyTheCanvasesItShows() throws {
        let s = try scene()
        s.h.openTransform("Title")
        let row = try #require(s.h.row(of: "Title", path: .opacity))
        s.timeline.scrollToReveal(row: row)
        let key = s.h.keyTime("Title", .opacity, 1)
        // The playhead on the first key: moving the second one later changes nothing the outline shows.
        s.session.preview.seek(to: s.h.keyTime("Title", .opacity, 0))
        _ = s.timeline.measureFrame()
        let start = s.h.timePoint(key, row: row)
        let frame = CGFloat(s.timeline.pointsPerSecond / s.h.composition.frameRate.fps)
        s.h.press(start)
        s.h.move(CGPoint(x: start.x + frame * 0.5 + 4, y: start.y))
        let events = 8
        let counts = count(s) {
            for step in 1...events { s.h.move(CGPoint(x: start.x + 4 + frame * CGFloat(step) + 0.25, y: start.y)) }
        }
        s.h.release(CGPoint(x: start.x + 4 + frame * CGFloat(events) + 0.25, y: start.y))
        #expect(s.session.undoName == "Move Keyframe")
        // Opacity moves no outline in the viewer: no scene built.
        #expect(counts.overlayBuilds == 0)
        // Each move redraws what shows the key (the time canvas, plus the readout) and the outline row's
        // value; no full refresh and no row rebuilt.
        #expect(counts.timelineFull == 0 && counts.timelineRowUpdates == 0)
        #expect(counts.timeRequests >= events && counts.timeRequests <= events * 2)
        #expect(counts.outlineRequests == 0)
        #expect(counts.cellsEvaluated == 0)
    }

    @Test func anEditOfAnUnselectedUnrevealedLayerRedrawsNothing() throws {
        let s = try scene()
        let plate = s.h.layer("Background").id
        let counts = count(s) {
            s.session.editComposition("Move") { $0.updateLayer(plate) { $0.transform.position.base = .vec2(Vec2(10, 20)) } }
        }
        #expect(counts.overlayBuilds == 0 && counts.outlineRequests == 0 && counts.timeRequests == 0)
        #expect(counts.cellsEvaluated == 0)
    }

    @Test func movingAParentRedrawsTheSelectedChildsOverlay() throws {
        let s = try scene()
        let orbit = s.h.layer("Orbit").id, rig = s.h.layer("Rig").id
        s.session.selectLayers([orbit])
        s.viewer.sessionDidChangeForTests()
        let before = s.viewer.controller.scene.boxes.first?.corners
        let counts = count(s) {
            s.session.editComposition("Move") { $0.setValue(.vec2(Vec2(300, 200)), of: .position, layer: rig, at: s.session.currentTime) }
        }
        #expect(before != nil && counts.overlayBuilds >= 1)
        #expect(s.viewer.controller.scene.boxes.first?.corners != before)
    }

    @Test func aStatusUpdateThatLeavesTheCacheStripAsDrawnRedrawsNothing() throws {
        let s = try scene()
        var states: [FrameCacheState] = []
        s.timeline.cacheStatesOverride = { range in Array(states.prefix(range.count)) + Array(repeating: .empty, count: max(range.count - states.count, 0)) }
        _ = s.timeline.measureFrame()
        let before = s.timeline.activity.timeRequests
        s.timeline.cacheDidChange()
        s.timeline.cacheDidChange()
        #expect(s.timeline.activity.timeRequests == before)
        // A frame becoming cached is drawn.
        states = [.cached, .cached]
        s.timeline.cacheDidChange()
        #expect(s.timeline.activity.timeRequests == before + 1)
        _ = s.timeline.measureFrame()
        s.timeline.cacheDidChange()
        #expect(s.timeline.activity.timeRequests == before + 1)
    }
}
