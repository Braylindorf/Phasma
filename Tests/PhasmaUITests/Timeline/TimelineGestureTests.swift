// OWNER: Timeline workstream. Every gesture driven through the input layer with synthetic events against a
// headless session: each drag is exactly one undo step, Escape restores, snapping lands on its target,
// several keys and layers move together, keys scale in time, trims keep one frame, values scrub and type.
import AppKit
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
@Suite struct TimelineGestureTests {
    private func pointsPerFrame(_ h: TimelineHarness) -> CGFloat { CGFloat(h.panel.pointsPerSecond / h.composition.frameRate.fps) }

    @Test func draggingAKeyIsOneUndoStepAndEscapeRestores() throws {
        let h = try TimelineHarness()
        h.openTransform("Title")
        let row = try #require(h.row(of: "Title", path: .opacity))
        let before = h.keyTime("Title", .opacity, 1)
        let undo = h.session.undoName
        let start = h.timePoint(before, row: row)
        h.drag(from: start, to: CGPoint(x: start.x + pointsPerFrame(h) * 10, y: start.y))
        #expect(h.keyTime("Title", .opacity, 1) == before + h.frames(10))
        #expect(h.session.undoName == "Move Keyframe")
        h.session.undo()
        h.sync()
        #expect(h.keyTime("Title", .opacity, 1) == before && h.session.undoName == undo)

        // Escape in the middle of a drag puts everything back and records nothing.
        let project = h.session.project
        h.press(start)
        h.move(CGPoint(x: start.x + 40, y: start.y))
        h.move(CGPoint(x: start.x + 80, y: start.y))
        #expect(h.session.project != project)
        h.panel.cancelGesture()
        #expect(h.session.project == project && h.session.undoName == undo && !h.session.isEditingInteractively)
    }

    @Test func shiftSnapsAKeyToAMarker() throws {
        let h = try TimelineHarness()
        h.openTransform("Title")
        let row = try #require(h.row(of: "Title", path: .opacity))
        let key = h.keyTime("Title", .opacity, 1)
        let marker = h.composition.markers[1].time // "Hit" at 4.5 s
        let start = h.timePoint(key, row: row)
        // Drop three points short of the marker: ⇧ pulls it on.
        let target = CGPoint(x: h.timePoint(marker, row: row).x - 3, y: start.y)
        h.drag(from: start, to: target, flags: .shift)
        #expect(h.keyTime("Title", .opacity, 1) == marker)
        // Without ⇧ it lands where it was dropped (a frame boundary near the marker, not on it).
        h.session.undo(); h.sync()
        h.drag(from: start, to: CGPoint(x: target.x - pointsPerFrame(h) * 2, y: target.y))
        #expect(h.keyTime("Title", .opacity, 1) != marker)
    }

    @Test func keysOnSeveralPropertiesAndLayersMoveTogether() throws {
        let h = try TimelineHarness()
        h.openTransform("Title")
        h.openTransform("Orbit")
        let opacityRow = try #require(h.row(of: "Title", path: .opacity))
        let rotationRow = try #require(h.row(of: "Orbit", path: .rotation))
        let a = h.keyTime("Title", .opacity, 2), b = h.keyTime("Orbit", .rotation, 2)
        h.click(h.timePoint(a, row: opacityRow))
        h.click(h.timePoint(b, row: rotationRow), flags: .shift)
        #expect(h.session.selection.keyframes.count == 2)
        let start = h.timePoint(a, row: opacityRow)
        h.drag(from: start, to: CGPoint(x: start.x - pointsPerFrame(h) * 6, y: start.y))
        #expect(h.keyTime("Title", .opacity, 2) == a - h.frames(6))
        #expect(h.keyTime("Orbit", .rotation, 2) == b - h.frames(6))
        #expect(h.session.undoName == "Move Keyframes")
        // Selections survive the move (ids are kept).
        #expect(h.session.selection.keyframes.count == 2)
    }

    @Test func aKeyLandingOnAnotherReplacesIt() throws {
        let h = try TimelineHarness()
        h.openTransform("Title")
        let row = try #require(h.row(of: "Title", path: .opacity))
        let first = h.keyTime("Title", .opacity, 0), second = h.keyTime("Title", .opacity, 1)
        let count = h.layer("Title").transform.opacity.keyframes.count
        let start = h.timePoint(second, row: row)
        h.drag(from: start, to: h.timePoint(first, row: row))
        let keys = h.layer("Title").transform.opacity.keyframes
        #expect(keys.count == count - 1 && keys[0].time == first && keys[0].value == .number(100))
    }

    @Test func optionDraggingTheLastSelectedKeyScalesTheSelection() throws {
        let h = try TimelineHarness()
        h.openTransform("Title")
        let row = try #require(h.row(of: "Title", path: .opacity))
        let times = (0..<4).map { h.keyTime("Title", .opacity, $0) }
        // Select all four (clicking the property name selects its keys).
        h.panel.selectRow(row, flags: [])
        h.sync()
        #expect(h.session.selection.keyframes.count == 4)
        let start = h.timePoint(times[3], row: row)
        // Twice the span: the last key moves out by the whole span.
        let span = times[3] - times[0]
        h.drag(from: start, to: h.timePoint(times[3] + span, row: row), flags: .option)
        let scaled = (0..<4).map { h.keyTime("Title", .opacity, $0) }
        #expect(scaled[0] == times[0])
        for i in 1..<4 {
            let expected = h.composition.frameRate.round(times[0] + (times[i] - times[0]).scaled(by: 2))
            #expect(abs((scaled[i] - expected).ticks) <= h.frames(1).ticks)
        }
        #expect(h.session.undoName == "Scale Keyframes")
    }

    @Test func layersMoveAndTrimKeepingOneFrame() throws {
        let h = try TimelineHarness()
        let row = try #require(h.row(of: "Bar 2"))
        let bar = h.layer("Bar 2")
        let rect = h.panel.barRect(for: bar, in: h.panel.metrics.rowRect(row, width: h.panel.timeWidth))
        let body = CGPoint(x: h.panel.timeFrame.minX + rect.midX, y: rect.midY)
        h.drag(from: body, to: CGPoint(x: body.x + pointsPerFrame(h) * 15, y: body.y))
        let moved = h.layer("Bar 2")
        #expect(moved.inPoint == bar.inPoint + h.frames(15) && moved.outPoint == bar.outPoint + h.frames(15) && moved.startTime == bar.startTime + h.frames(15))
        #expect(h.session.undoName == "Move Layer")
        // Keys move with the layer (they are in layer time).
        #expect(moved.transform.position.keyframes.map(\.time) == bar.transform.position.keyframes.map(\.time))

        // Trimming the in point past the out point stops one frame short.
        let trimmedRect = h.panel.barRect(for: moved, in: h.panel.metrics.rowRect(row, width: h.panel.timeWidth))
        let inEdge = CGPoint(x: h.panel.timeFrame.minX + trimmedRect.minX + 1, y: trimmedRect.midY)
        h.drag(from: inEdge, to: CGPoint(x: h.panel.timeFrame.minX + trimmedRect.maxX + 200, y: trimmedRect.midY))
        let trimmed = h.layer("Bar 2")
        #expect(trimmed.inPoint == trimmed.outPoint - h.frames(1) && trimmed.outPoint == moved.outPoint)
        #expect(h.session.undoName == "Trim In Point")
    }

    @Test func slippingMovesTheContentUnderTheBar() throws {
        var main = Composition(name: "Main", duration: MediaTime(seconds: 10))
        let nested = Composition(name: "Nested", duration: MediaTime(seconds: 4))
        var layer = Layer.precomp(nested, at: .zero, in: main)
        layer.inPoint = MediaTime(seconds: 1)
        layer.outPoint = MediaTime(seconds: 3)
        main.layers = [layer]
        let h = try TimelineHarness(nil)
        h.session.addComposition(nested)
        h.session.addComposition(main)
        h.sync()
        h.panel.selectRow(0, flags: [])
        h.sync()
        let rect = h.panel.barRect(for: h.layer(layer.name), in: h.panel.metrics.rowRect(0, width: h.panel.timeWidth))
        // The hatched part before the in point is the source: dragging it slips.
        let ghost = CGPoint(x: h.panel.timeFrame.minX + rect.minX - 10, y: rect.midY)
        #expect(h.panel.hit(ghost) == .bar(row: 0, .slip))
        h.drag(from: ghost, to: CGPoint(x: ghost.x + 2000, y: ghost.y))
        let slipped = h.layer(layer.name)
        // In and out stay; the source can move no later than the in point.
        #expect(slipped.inPoint == layer.inPoint && slipped.outPoint == layer.outPoint && slipped.startTime == layer.inPoint)
        #expect(h.session.undoName == "Slip Layer")
    }

    @Test func thePlayheadScrubsAndSnaps() throws {
        let h = try TimelineHarness()
        h.press(h.rulerPoint(h.seconds(2)))
        #expect(h.session.currentTime == h.seconds(2))
        h.move(h.rulerPoint(h.seconds(3)))
        #expect(h.session.currentTime == h.seconds(3))
        let marker = h.composition.markers[0].time
        h.move(CGPoint(x: h.rulerPoint(marker).x + 4, y: h.rulerPoint(marker).y), flags: .shift)
        #expect(h.session.currentTime == marker)
        h.release(h.rulerPoint(marker))
        #expect(h.session.undoName == "New Composition")
        // The playhead moved; the time area didn't redraw for it (only the playhead layer moved).
        let before = h.panel.timeCanvas.requestCount
        h.session.preview.seek(to: h.seconds(5))
        h.panel.updatePlayhead()
        #expect(h.panel.timeCanvas.requestCount == before)
        #expect(abs((h.panel.playheadX ?? 0) - (h.panel.timeFrame.minX + h.panel.metrics.x(for: h.seconds(5)))) <= 0.5)
    }

    @Test func aMarqueeSelectsTheKeysInside() throws {
        let h = try TimelineHarness()
        h.openTransform("Title")
        let opacity = try #require(h.row(of: "Title", path: .opacity))
        let scale = try #require(h.row(of: "Title", path: .scale))
        let from = h.timePoint(h.seconds(0.2), row: scale)
        let to = h.timePoint(h.seconds(1.3), row: opacity)
        h.drag(from: CGPoint(x: from.x, y: from.y - 10), to: CGPoint(x: to.x, y: to.y + 10))
        let selected = h.session.selection.keyframes
        let title = h.layer("Title")
        // Scale's first key and Opacity's first two (Position's row is above the marquee).
        let expected = Set(title.transform.opacity.keyframes.prefix(2).map(\.id) + title.transform.scale.keyframes.prefix(1).map(\.id))
        #expect(Set(selected.map(\.keyframeID)) == expected)
        #expect(h.panel.liveKeySelection == nil && h.panel.overlay.marquee == nil)
    }

    @Test func theWorkAreaEndsDrag() throws {
        let h = try TimelineHarness()
        let end = h.composition.workArea.end
        let point = CGPoint(x: h.panel.timeFrame.minX + h.panel.metrics.x(for: end), y: 4)
        #expect(h.panel.hit(point) == .workArea(.end))
        h.drag(from: point, to: CGPoint(x: point.x - pointsPerFrame(h) * 30, y: 4))
        #expect(h.composition.workArea.end == end - h.frames(30) && h.session.undoName == "Work Area")
    }

    @Test func valuesScrubTypeAndApplyToEverySelectedLayer() throws {
        let h = try TimelineHarness()
        h.openTransform("Bar 1")
        h.openTransform("Bar 2")
        h.session.preview.seek(to: h.seconds(5))
        let row = try #require(h.row(of: "Bar 1", path: .rotation))
        let field = ValueFieldLayout.fields(spec: h.panel.rows[row].spec!, row: h.panel.metrics.rowRect(row, width: h.panel.outlineFrame.width),
                                            columns: h.panel.columns)[0].rect
        let start = CGPoint(x: field.midX, y: field.midY)
        // Scrub: one degree per point; ⇧ ten; ⌘ a tenth.
        h.drag(from: start, to: CGPoint(x: start.x + 25, y: start.y))
        #expect(h.layer("Bar 1").transform.rotation.base == .number(25) && h.session.undoName == "Change Rotation")
        h.drag(from: start, to: CGPoint(x: start.x + 10, y: start.y), flags: .shift)
        #expect(h.layer("Bar 1").transform.rotation.base == .number(125))
        h.drag(from: start, to: CGPoint(x: start.x + 10, y: start.y), flags: .command)
        #expect(h.layer("Bar 1").transform.rotation.base == .number(126))

        // A click without a drag opens the field; typing sets the value.
        h.click(start)
        #expect(h.panel.fieldEditor.isActive)
        h.panel.fieldEditor.cancel()
        h.panel.applyTypedValue("1x+30", row: h.panel.rows[row], dimension: 0)
        #expect(h.layer("Bar 1").transform.rotation.base == .number(390))
        h.panel.applyTypedValue("nonsense", row: h.panel.rows[row], dimension: 0)
        #expect(h.layer("Bar 1").transform.rotation.base == .number(390) && h.session.statusMessage?.contains("isn't a number") == true)

        // Opacity clamps to 0…100 and an animated property gets a key at the playhead.
        let opacity = try #require(h.row(of: "Bar 1", path: .opacity))
        h.panel.applyTypedValue("150", row: h.panel.rows[opacity], dimension: 0)
        #expect(h.layer("Bar 1").transform.opacity.base == .number(100))

        // With two layers selected, a scrub changes both by the same amount.
        h.panel.selectRow(try #require(h.row(of: "Bar 1")), flags: [])
        h.panel.selectRow(try #require(h.row(of: "Bar 2")), flags: .command)
        h.sync()
        let rotation1 = h.layer("Bar 1").transform.rotation.base.number!, rotation2 = h.layer("Bar 2").transform.rotation.base.number!
        h.drag(from: start, to: CGPoint(x: start.x - 5, y: start.y))
        #expect(h.layer("Bar 1").transform.rotation.base.number == rotation1 - 5 && h.layer("Bar 2").transform.rotation.base.number == rotation2 - 5)
    }

    @Test func linkedScaleKeepsProportionsAndPositionKeysAtThePlayhead() throws {
        let h = try TimelineHarness()
        h.openTransform("Orbit")
        let row = try #require(h.row(of: "Orbit", path: .scale))
        let fields = ValueFieldLayout.fields(spec: h.panel.rows[row].spec!, row: h.panel.metrics.rowRect(row, width: h.panel.outlineFrame.width), columns: h.panel.columns)
        #expect(fields.first?.kind == .link)
        let x = try #require(fields.first { $0.kind == .number(dimension: 0) }).rect
        h.session.editComposition("Squash") { $0.updateLayer(h.layer("Orbit").id) { $0.transform.scale = .vec2(100, 50) } }
        h.sync()
        h.drag(from: CGPoint(x: x.midX, y: x.midY), to: CGPoint(x: x.midX + 100, y: x.midY))
        #expect(h.layer("Orbit").transform.scale.base == .vec2(Vec2(200, 100)))
        // Unlinked, only the dragged dimension changes.
        h.click(CGPoint(x: fields[0].rect.midX, y: fields[0].rect.midY))
        h.drag(from: CGPoint(x: x.midX, y: x.midY), to: CGPoint(x: x.midX - 50, y: x.midY))
        #expect(h.layer("Orbit").transform.scale.base == .vec2(Vec2(150, 100)))

        // On an animated property a typed value lands as a key at the playhead.
        let position = try #require(h.row(of: "Title", path: nil))
        _ = position
        h.openTransform("Title")
        let titlePosition = try #require(h.row(of: "Title", path: .position))
        h.session.preview.seek(to: h.seconds(3))
        let count = h.layer("Title").transform.position.keyframes.count
        h.panel.applyTypedValue("700", row: h.panel.rows[titlePosition], dimension: 1)
        let keys = h.layer("Title").transform.position.keyframes
        #expect(keys.count == count + 1 && keys.first { $0.time == h.seconds(3) }?.value.vec2?.y == 700)
    }

    @Test func layersReorderByDraggingTheirRows() throws {
        let h = try TimelineHarness()
        let names = h.composition.layers.map(\.name)
        let from = h.outlinePoint(x: OutlineColumns.nameX + 30, row: try #require(h.row(of: "Title")))
        let below = h.panel.metrics.rowSpan(try #require(h.row(of: "Rig")))
        h.drag(from: from, to: CGPoint(x: from.x, y: below.bottom - 2))
        #expect(h.composition.layers.map(\.name) == Array(names[1...3]) + ["Title"] + Array(names[4...]))
        #expect(h.session.undoName == "Move Layer")
    }

    @Test func pickWhipsParentAndRefuseLoops() throws {
        let h = try TimelineHarness()
        let spinner = try #require(h.row(of: "Spinner"))
        let rig = try #require(h.row(of: "Rig"))
        let whipX = try #require(h.panel.columns.parentRange).lowerBound + 8
        h.drag(from: h.outlinePoint(x: whipX, row: spinner), to: h.outlinePoint(x: 300, row: rig))
        #expect(h.layer("Spinner").parentID == h.layer("Rig").id && h.session.undoName == "Parent")
        // Orbit is Rig's child: Rig can't take Orbit as its parent.
        let undo = h.session.undoName
        h.drag(from: h.outlinePoint(x: whipX, row: rig), to: h.outlinePoint(x: 300, row: try #require(h.row(of: "Orbit"))))
        #expect(h.layer("Rig").parentID == nil && h.session.undoName == undo && h.session.statusMessage?.isEmpty == false)
    }

    @Test func switchesStopwatchAndNavigator() throws {
        let h = try TimelineHarness()
        let row = try #require(h.row(of: "Bar 1"))
        h.click(h.outlinePoint(x: OutlineColumns.avCell(0).lowerBound + 10, row: row))
        #expect(!h.layer("Bar 1").switches.isVisible && h.session.undoName == "Turn Off Video")
        // Dragging down the column sets the same switch on every layer it crosses, as one step.
        let bar2 = try #require(h.row(of: "Bar 2")), bar3 = try #require(h.row(of: "Bar 3"))
        h.drag(from: h.outlinePoint(x: OutlineColumns.avCell(0).lowerBound + 10, row: bar2), to: h.outlinePoint(x: OutlineColumns.avCell(0).lowerBound + 10, row: bar3))
        #expect(!h.layer("Bar 2").switches.isVisible && !h.layer("Bar 3").switches.isVisible)
        h.session.undo(); h.sync()
        #expect(h.layer("Bar 2").switches.isVisible && h.layer("Bar 3").switches.isVisible && !h.layer("Bar 1").switches.isVisible)

        h.openTransform("Bar 1")
        let rotation = try #require(h.row(of: "Bar 1", path: .rotation))
        h.session.preview.seek(to: h.seconds(2))
        h.click(h.outlinePoint(x: OutlineColumns.indentX(2) + 10, row: rotation))
        #expect(h.layer("Bar 1").transform.rotation.keyframes.map(\.time) == [h.seconds(2) - h.layer("Bar 1").startTime])
        h.session.preview.seek(to: h.seconds(3))
        h.click(h.outlinePoint(x: OutlineColumns.avCell(1).lowerBound + 10, row: rotation))
        #expect(h.layer("Bar 1").transform.rotation.keyframes.count == 2 && h.session.undoName == "Add Keyframe")
        h.click(h.outlinePoint(x: OutlineColumns.avCell(0).lowerBound + 10, row: rotation))
        #expect(h.session.currentTime == h.seconds(2))
        h.click(h.outlinePoint(x: OutlineColumns.avCell(1).lowerBound + 10, row: rotation))
        #expect(h.layer("Bar 1").transform.rotation.keyframes.count == 1 && h.session.undoName == "Remove Keyframe")
    }

    @Test func locksRefuseEdits() throws {
        let h = try TimelineHarness()
        let row = try #require(h.row(of: "Background"))
        let layer = h.layer("Background")
        let rect = h.panel.barRect(for: layer, in: h.panel.metrics.rowRect(row, width: h.panel.timeWidth))
        let body = CGPoint(x: h.panel.timeFrame.minX + rect.midX, y: rect.midY)
        h.drag(from: body, to: CGPoint(x: body.x + 80, y: body.y))
        #expect(h.layer("Background") == layer && h.session.statusMessage?.contains("locked") == true)
    }
}

@MainActor
@Suite struct TimelineEngineFollowingTests {
    @Test func effectsReorderByDraggingTheirRows() throws {
        var c = Composition(name: "FX", duration: MediaTime(seconds: 4))
        var solid = Layer.solid(name: "S", color: .white, in: c)
        solid.effects = [EffectInstance(typeID: "generate.fill", name: "Fill"), EffectInstance(typeID: "channel.invert", name: "Invert")]
        c.layers = [solid]
        let h = try TimelineHarness(c)
        h.panel.outline.expandedLayers = [solid.id]
        h.panel.outline.expandedGroups = [GroupKey(layerID: solid.id, path: PropertyPath(["effects"]))]
        h.panel.outlineDidChange()
        let fill = try #require(h.panel.rows.firstIndex { $0.name == "Fill" })
        let invert = try #require(h.panel.rows.firstIndex { $0.name == "Invert" })
        let from = h.outlinePoint(x: 260, row: fill)
        let below = h.panel.metrics.rowSpan(invert)
        h.drag(from: from, to: CGPoint(x: from.x, y: below.bottom - 3))
        #expect(h.layer("S").effects.map(\.name) == ["Invert", "Fill"] && h.session.undoName == "Reorder Effects")
    }

    @Test func theCacheStripRedrawsWhenTheEngineSaysSo() async throws {
        let h = try TimelineHarness()
        let before = h.panel.timeCanvas.requestCount
        // Playing and pausing changes the preview's status: the strip (the time canvas) is asked to redraw.
        h.session.preview.play()
        h.session.preview.pause()
        let deadline = Date().addingTimeInterval(10)
        while h.panel.timeCanvas.requestCount == before && Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(h.panel.timeCanvas.requestCount > before)
        // The strip asks the engine for exactly the visible frames.
        #expect(h.session.preview.cacheStates(in: 0..<h.composition.frameCount).count == h.composition.frameCount)
    }

    @Test func nothingIsScheduledWhileIdle() throws {
        let h = try TimelineHarness()
        _ = h.panel.measureFrame()
        #expect(h.panel.isIdle)
        h.press(h.rulerPoint(h.seconds(1)))
        #expect(!h.panel.isIdle)
        h.release(h.rulerPoint(h.seconds(1)))
        #expect(h.panel.isIdle)
    }

    @Test func commandClickingTheRulerShowsFrames() throws {
        let h = try TimelineHarness()
        h.click(h.rulerPoint(h.seconds(2)), flags: .command)
        #expect(h.panel.showsFrames && h.panel.timeText(h.seconds(2)) == "60")
    }
}
