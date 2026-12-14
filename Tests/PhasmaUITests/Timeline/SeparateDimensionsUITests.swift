// OWNER: C4 (Separate Dimensions in the interface). Separate Dimensions through the real timeline,
// session and viewer: the context-menu command and its undo, refusal, the X and Y rows (P, U, paste,
// pick whip), the graph editor's Bézier handles on one dimension leaving the other byte-identical, the
// graph's drag identity with static rows in the selection, and the viewer moving one dimension only.
import AppKit
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
@Suite struct SeparateDimensionsUITests {
    // MARK: Helpers

    /// Title moves both ways (so both dimensions have a shape) and its Transform is open.
    private func harness(separated: Bool = false) throws -> TimelineHarness {
        let h = try TimelineHarness()
        let title = h.layer("Title").id
        h.session.editComposition("Move Title") { c in
            c.updateLayer(title) { layer in
                layer.transform.position = TimelineDemo.animated(.vec2(Vec2(760, 640)),
                    [(0.5, .vec2(Vec2(760, 640))), (1.5, .vec2(Vec2(960, 520))), (4, .vec2(Vec2(1160, 560)))], ease: .easyEase, spatial: true)
            }
        }
        if separated { #expect(h.session.setPositionSeparated(true, layers: [title])) }
        h.openTransform("Title")
        h.sync()
        return h
    }

    /// Selects `paths` of Title (and their keys) and shows the graph editor in `mode`.
    private func showGraph(_ h: TimelineHarness, _ paths: [PropertyPath], keys: Bool = true, mode: GraphMode = .auto) {
        let title = h.layer("Title")
        var selection = Selection()
        selection.layerIDs = [title.id]
        selection.properties = Set(paths.map { PropertyAddress(compositionID: h.composition.id, layerID: title.id, path: $0) })
        if keys {
            for path in paths {
                for key in title.property(at: path)?.keyframes ?? [] {
                    selection.keyframes.insert(KeyframeRef(address: PropertyAddress(compositionID: h.composition.id, layerID: title.id, path: path), keyframeID: key.id))
                }
            }
        }
        h.session.selection = selection
        h.panel.graphMode = mode
        h.panel.showsGraphEditor = true
        h.sync()
    }

    /// The context menu's Separate Dimensions item on `path`'s row of Title.
    private func separateItem(_ h: TimelineHarness, _ path: PropertyPath) throws -> NSMenuItem {
        let row = try #require(h.row(of: "Title", path: path))
        let menu = try #require(h.panel.contextMenu(at: h.outlinePoint(x: OutlineColumns.nameX + 60, row: row)))
        return try #require(menu.items.first { $0.title == "Separate Dimensions" })
    }

    private func choose(_ item: NSMenuItem) {
        _ = (item.target as? NSObject)?.perform(item.action, with: item)
    }

    private func paths(_ h: TimelineHarness, of name: String) -> [PropertyPath] {
        let id = h.layer(name).id
        return h.panel.rows.filter { $0.layerID == id && $0.kind == .property }.map(\.path)
    }

    // MARK: The command

    @Test func contextMenuSeparatesAsOneUndoStepAndJoinsAgain() throws {
        let h = try harness()
        let before = h.layer("Title")
        let item = try separateItem(h, .position)
        #expect(item.state == .off && item.action != nil)
        choose(item)
        h.sync()
        #expect(h.session.undoName == "Separate Dimensions")
        #expect(h.layer("Title").isPositionSeparated)
        let shown = paths(h, of: "Title")
        #expect(shown.contains(.xPosition) && shown.contains(.yPosition) && !shown.contains(.position) && !shown.contains(.zPosition))
        // Undo restores Position exactly.
        h.session.undo()
        h.sync()
        #expect(h.layer("Title") == before)
        #expect(paths(h, of: "Title").contains(.position))
        // On an X Position row the item is checked and joins them again.
        h.session.redo()
        h.sync()
        let checked = try separateItem(h, .xPosition)
        #expect(checked.state == .on)
        choose(checked)
        h.sync()
        #expect(h.session.undoName == "Join Dimensions" && !h.layer("Title").isPositionSeparated)
        #expect(paths(h, of: "Title").contains(.position))
    }

    @Test func everySelectedLayerSeparatesInOneStep() throws {
        let h = try harness()
        var selection = Selection()
        selection.layerIDs = [h.layer("Title").id, h.layer("Bar 1").id]
        h.session.selection = selection
        h.sync()
        let steps = h.session.undoName
        choose(try separateItem(h, .position))
        #expect(h.layer("Title").isPositionSeparated && h.layer("Bar 1").isPositionSeparated)
        h.session.undo()
        #expect(!h.layer("Title").isPositionSeparated && !h.layer("Bar 1").isPositionSeparated && h.session.undoName == steps)
        // The keyboard and menu route: the session's command toggles the selection.
        #expect(h.session.selectedPositionsSeparated == false && h.session.separateDimensionsProblem == nil)
        #expect(h.session.toggleSeparateDimensions())
        #expect(h.session.selectedPositionsSeparated == true)
        #expect(h.session.toggleSeparateDimensions())
        #expect(h.session.selectedPositionsSeparated == false && h.session.undoName == "Join Dimensions")
        // Animation ▸ Separate Dimensions: the menu command, checked while separated, and why it's off.
        #expect(h.session.problem(for: .separateDimensions) == nil && !h.session.isChecked(.separateDimensions))
        #expect(h.session.perform(.separateDimensions))
        #expect(h.session.isChecked(.separateDimensions) && h.session.undoName == "Separate Dimensions")
        h.session.selection = Selection()
        #expect(h.session.problem(for: .separateDimensions) != nil)
    }

    @Test func anExpressionInTheWayChangesNothingAndSaysWhy() throws {
        let h = try harness()
        let title = h.layer("Title").id
        h.session.editComposition("Expression") { $0.setExpression(ExpressionSource("wiggle(2, 30)"), on: .position, layer: title) }
        h.sync()
        let project = h.session.project, name = h.session.undoName
        choose(try separateItem(h, .position))
        #expect(h.session.project == project && h.session.undoName == name)
        let message = try #require(h.session.statusMessage)
        #expect(message.contains("Remove Position's expression"))
    }

    @Test func aSelectedPositionRowFollowsTheConversion() throws {
        let h = try harness()
        let title = h.layer("Title").id
        var selection = Selection()
        selection.layerIDs = [title]
        selection.properties = [PropertyAddress(compositionID: h.composition.id, layerID: title, path: .position)]
        h.session.selection = selection
        #expect(h.session.setPositionSeparated(true))
        #expect(Set(h.session.selection.properties.map(\.path)) == [.xPosition, .yPosition])
        #expect(h.session.setPositionSeparated(false))
        #expect(Set(h.session.selection.properties.map(\.path)) == [.position])
    }

    // MARK: Rows

    @Test func pAndUShowTheDimensions() throws {
        let h = try harness(separated: true)
        var selection = Selection()
        selection.layerIDs = [h.layer("Title").id]
        h.session.selection = selection
        h.letter("p")
        #expect(paths(h, of: "Title") == [.xPosition, .yPosition])
        // A P reveal made while joined follows Position when it is separated afterwards.
        _ = h.session.setPositionSeparated(false)
        h.letter("p")
        #expect(paths(h, of: "Title") == [.position])
        _ = h.session.setPositionSeparated(true)
        h.sync()
        #expect(paths(h, of: "Title") == [.xPosition, .yPosition])
        // U: only the dimension that is animated.
        let orbit = h.layer("Orbit").id
        selection.layerIDs = [orbit]
        h.session.selection = selection
        _ = h.session.setPositionSeparated(true)
        h.session.editComposition("Animate X") { $0.setAnimated(true, of: .xPosition, layer: orbit, at: .zero) }
        h.letter("u")
        let shown = paths(h, of: "Orbit")
        #expect(shown.contains(.xPosition) && !shown.contains(.yPosition) && shown.contains(.rotation))
    }

    @Test func pickWhipWritesTheDimension() throws {
        let h = try harness(separated: true)
        let reference = ExpressionReference.write(to: .yPosition, of: h.layer("Title").id, in: h.composition, from: h.layer("Subtitle").id)
        #expect(reference == "thisComp.layer(\"Title\").transform.yPosition")
        #expect(ExpressionReference.write(to: .xPosition, of: h.layer("Title").id, in: h.composition, from: h.layer("Title").id) == "transform.xPosition")
    }

    @Test func keysOfXPasteOntoY() throws {
        let h = try harness(separated: true)
        let title = h.layer("Title")
        let xKeys = title.transform.separatedPosition!.x.keyframes
        // Copy X's keys.
        var selection = Selection()
        selection.layerIDs = [title.id]
        selection.keyframes = Set(xKeys.map { KeyframeRef(address: PropertyAddress(compositionID: h.composition.id, layerID: title.id, path: .xPosition), keyframeID: $0.id) })
        h.session.selection = selection
        h.session.copySelection()
        // Select Y Position and paste at 5 s, through the timeline.
        selection.keyframes = []
        selection.properties = [PropertyAddress(compositionID: h.composition.id, layerID: title.id, path: .yPosition)]
        h.session.selection = selection
        h.session.preview.seek(to: h.seconds(5))
        #expect(h.session.keyframePasteTarget?.path == .yPosition)
        h.panel.paste(nil)
        let y = h.layer("Title").transform.separatedPosition!.y
        #expect(h.session.undoName == "Paste Keyframes")
        #expect(y.keyframes.count == 3 + xKeys.count)
        #expect(y.value(at: h.seconds(5) - title.startTime).number == xKeys[0].value.number)
        // X is as it was.
        #expect(h.layer("Title").transform.separatedPosition!.x.keyframes == xKeys)
    }

    // MARK: The graph editor

    @Test func xAndYShowAsValueCurvesWithHandlesOnOnePixelAxis() throws {
        let h = try harness(separated: true)
        showGraph(h, [.xPosition, .yPosition])
        let content = try #require(h.panel.graphContent())
        #expect(content.items.map(\.path) == [.xPosition, .yPosition])
        #expect(content.items.allSatisfy { !$0.showsSpeed && $0.dimensions == [0] })
        #expect(Set(content.items.map(\.scaleKey)) == [GraphScaleKey(unit: .pixels, speed: false)])
        #expect(h.panel.graphAxes(content: content) { _ in 30 }.count == 1)
        let handles = GraphModel.handles(content.items, geometry: content.geometry, onlyFor: nil)
        #expect(handles.contains { $0.key.path == .xPosition } && handles.contains { $0.key.path == .yPosition })
        // Distinct colours, each its axis's, and names to go with them.
        let palette = TimelinePalette(appearance: NSAppearance(named: .darkAqua)!)
        let x = h.panel.curveColor(content.items[0], dimension: 0, property: 0, count: 2, palette: palette)
        let y = h.panel.curveColor(content.items[1], dimension: 0, property: 1, count: 2, palette: palette)
        #expect(x == palette.graphColor(dimension: 0) && y == palette.graphColor(dimension: 1) && x != y)
        #expect(content.items[0].curveName(dimension: 0) == "X" && content.items[1].curveName(dimension: 0) == "Y")
        // The speed graph shows a dimension's own speed.
        var speed = content.items[0]
        speed.showsSpeed = true
        let t = h.seconds(1)
        #expect(GraphModel.sample(speed, dimension: 0, at: t) == speed.property.velocity(at: t - h.layer("Title").startTime)[0])
        // Joined Position keeps the speed graph in Auto.
        let joined = try harness()
        showGraph(joined, [.position])
        #expect(joined.panel.graphContent()?.items.first?.showsSpeed == true)
    }

    @Test func draggingXsHandleLeavesYByteIdentical() throws {
        let h = try harness(separated: true)
        showGraph(h, [.xPosition, .yPosition])
        let content = try #require(h.panel.graphContent())
        let selected = Set(h.session.selection.keyframes.map { KeyframeLocator(layerID: $0.address.layerID, path: $0.address.path, keyframeID: $0.keyframeID) })
        let handle = try #require(GraphModel.handles(content.items, geometry: content.geometry, onlyFor: selected)
            .first { $0.key.path == .xPosition && $0.keyIndex == 0 && $0.side == .outgoing })
        let before = h.layer("Title").transform.separatedPosition!
        let from = CGPoint(x: h.panel.timeFrame.minX + handle.point.x, y: handle.point.y)
        let to = CGPoint(x: from.x + 25, y: from.y - 30)
        h.drag(from: from, to: to)
        #expect(h.session.undoName == "Change Ease")
        let after = h.layer("Title").transform.separatedPosition!
        #expect(after.y == before.y)
        let key = after.x.keyframes[0], old = before.x.keyframes[0]
        #expect(key.easeOut != old.easeOut)
        // The documented ease: reach is the influence, slope the speed.
        let span = (before.x.keyframes[1].time - old.time).seconds
        let time = (h.panel.metrics.time(atX: to.x - h.panel.timeFrame.minX) - h.layer("Title").startTime).seconds
        let value = content.geometry.value(atY: to.y, content.items[0].scaleKey)
        let reach = time - old.time.seconds
        #expect(abs(key.easeOut[0].influence - reach / span) < 1e-9)
        #expect(abs(key.easeOut[0].speed - (value - old.value.number!) / reach) < 1e-9)
    }

    @Test func draggingXsKeyInValueAndEasyEase() throws {
        let h = try harness(separated: true)
        h.session.isSnappingEnabled = false
        showGraph(h, [.xPosition, .yPosition], keys: false)
        let content = try #require(h.panel.graphContent())
        let point = try #require(GraphModel.points(content.items, geometry: content.geometry).first { $0.key.path == .xPosition && $0.keyIndex == 1 })
        let before = h.layer("Title").transform.separatedPosition!
        let from = CGPoint(x: h.panel.timeFrame.minX + point.point.x, y: point.point.y)
        h.click(from)
        h.drag(from: from, to: CGPoint(x: from.x, y: from.y + 40))
        let after = h.layer("Title").transform.separatedPosition!
        let scale = content.items[0].scaleKey
        let change = content.geometry.value(atY: point.point.y + 40, scale) - content.geometry.value(atY: point.point.y, scale)
        #expect(abs(after.x.keyframes[1].value.number! - (before.x.keyframes[1].value.number! + change)) < 1e-9)
        #expect(after.x.keyframes[1].time == before.x.keyframes[1].time)
        #expect(after.y == before.y)
        // F9 on X's keys only: Easy Ease (33.33% and zero speed) on X; Y untouched.
        var selection = h.session.selection
        selection.keyframes = Set(after.x.keyframes.map { KeyframeRef(address: PropertyAddress(compositionID: h.composition.id, layerID: h.layer("Title").id, path: .xPosition), keyframeID: $0.id) })
        h.session.selection = selection
        // Separating an eased straight path left X eased already: make it linear, then F9.
        h.session.applyEase(.linear)
        #expect(h.layer("Title").transform.separatedPosition!.x.keyframes.allSatisfy { $0.interpolationOut == .linear })
        h.key(TimelineHarness.function(NSF9FunctionKey), code: 101)
        let eased = h.layer("Title").transform.separatedPosition!
        #expect(h.session.undoName == "Easy Ease")
        #expect(eased.x.keyframes.allSatisfy { $0.interpolationIn == .bezier && $0.interpolationOut == .bezier && $0.easeOut.allSatisfy { $0.speed == 0 } })
        #expect(eased.y == after.y)
        #expect(eased.x.keyframes.allSatisfy { $0.easeIn.allSatisfy { abs($0.influence - 1.0 / 3) < 1e-6 } })
    }

    /// The graph's hit indexes only the curves it draws; a drag must edit the property that was hit,
    /// not whatever sits at that index among all the selected rows (a static row before it shifted it).
    @Test func aStaticRowInTheSelectionDoesntRedirectAGraphDrag() throws {
        let h = try TimelineHarness()
        h.session.isSnappingEnabled = false
        h.openTransform("Title")
        let title = h.layer("Title")
        // Anchor Point (static) is listed first in the outline, before Scale and Opacity.
        var selection = Selection()
        selection.layerIDs = [title.id]
        selection.properties = Set([PropertyPath.anchorPoint, .scale, .opacity].map { PropertyAddress(compositionID: h.composition.id, layerID: title.id, path: $0) })
        for path in [PropertyPath.scale] {
            for key in title.property(at: path)!.keyframes {
                selection.keyframes.insert(KeyframeRef(address: PropertyAddress(compositionID: h.composition.id, layerID: title.id, path: path), keyframeID: key.id))
            }
        }
        h.session.selection = selection
        h.panel.graphMode = .value
        h.panel.showsGraphEditor = true
        h.sync()
        let content = try #require(h.panel.graphContent())
        #expect(content.items.first?.path == .anchorPoint && !content.items[0].isGraphable)
        let drawn = content.items.filter(\.isGraphable)
        // A Scale handle.
        let selected = Set(selection.keyframes.map { KeyframeLocator(layerID: $0.address.layerID, path: $0.address.path, keyframeID: $0.keyframeID) })
        let handle = try #require(GraphModel.handles(drawn, geometry: content.geometry, onlyFor: selected).first { $0.keyIndex == 0 && $0.side == .outgoing && $0.dimension == 0 })
        #expect(handle.key.path == .scale)
        let from = CGPoint(x: h.panel.timeFrame.minX + handle.point.x, y: handle.point.y)
        h.drag(from: from, to: CGPoint(x: from.x + 20, y: from.y - 30))
        #expect(h.layer("Title").transform.scale.keyframes[0].easeOut != title.transform.scale.keyframes[0].easeOut)
        #expect(h.layer("Title").transform.anchorPoint == title.transform.anchorPoint)
        #expect(h.layer("Title").transform.opacity == title.transform.opacity)
        // An Opacity key dragged in value: Opacity changes, Scale doesn't.
        let scaled = h.layer("Title").transform.scale
        let opacityContent = try #require(h.panel.graphContent())
        let point = try #require(GraphModel.points(opacityContent.items.filter(\.isGraphable), geometry: opacityContent.geometry)
            .first { $0.key.path == .opacity && $0.keyIndex == 2 })
        let at = CGPoint(x: h.panel.timeFrame.minX + point.point.x, y: point.point.y)
        h.click(at)
        h.drag(from: at, to: CGPoint(x: at.x, y: at.y + 40))
        let scale = opacityContent.items.first { $0.path == .opacity }!.scaleKey
        let change = opacityContent.geometry.value(atY: point.point.y + 40, scale) - opacityContent.geometry.value(atY: point.point.y, scale)
        #expect(abs(h.layer("Title").transform.opacity.keyframes[2].value.number! - (100 + change)) < 1e-9)
        #expect(h.layer("Title").transform.scale == scaled)
        #expect(h.layer("Title").transform.anchorPoint == title.transform.anchorPoint)
    }

    @Test func theSeparatedGraphSnapshotDraws() throws {
        let h = try TimelineHarness(nil)
        h.session.addComposition(TimelineDemo.makeComposition())
        for name in [NSAppearance.Name.darkAqua, .aqua] {
            h.panel.appearance = NSAppearance(named: name)
            h.panel.prepareSnapshot(.graphSeparated)
            let content = try #require(h.panel.graphContent())
            #expect(content.items.map(\.path) == [.xPosition, .yPosition])
            let image = try #require(h.panel.snapshotImage(scale: 2))
            if let dir = ProcessInfo.processInfo.environment["PHASMA_TIMELINE_SNAPSHOTS"] {
                let url = URL(fileURLWithPath: dir).appendingPathComponent("timeline-graphSeparated-test-\(name == .darkAqua ? "dark" : "light").png")
                try TimelineSnapshots.writePNG(image, to: url)
            }
            h.panel.endSnapshot()
        }
    }
}

// MARK: - The viewer

@MainActor
@Suite struct SeparateDimensionsViewerTests {
    /// A 100 × 50 solid at (200, 100), Position separated.
    private func setUp() throws -> (ViewerHarness, UUID) {
        let h = try ViewerHarness()
        let id = h.add(h.solid("A", size: PixelSize(width: 100, height: 50), at: Vec2(200, 100)))
        #expect(h.session.setPositionSeparated(true, layers: [id]))
        return (h, id)
    }

    private func position(_ h: ViewerHarness, _ id: UUID) -> Vec2 { h.layer(id).transform.positionValue(at: h.session.currentTime).vec2! }

    @Test func dragMovesOnlyTheDimensionThatChanges() throws {
        let (h, id) = try setUp()
        h.drag(Vec2(210, 105), Vec2(250, 105))
        #expect(position(h, id) == Vec2(240, 100) && h.session.undoName == "Move")
        let separated = try #require(h.layer(id).transform.separatedPosition)
        #expect(separated.x.base == .number(240) && separated.y.base == .number(100))
        #expect(h.layer(id).property(at: .position) == nil)
    }

    @Test func animatedDimensionsGetAKeyOnlyWhereTheValueChanges() throws {
        let (h, id) = try setUp()
        h.session.editComposition("Stopwatch") { c in
            c.setAnimated(true, of: .xPosition, layer: id, at: .zero)
            c.setAnimated(true, of: .yPosition, layer: id, at: .zero)
        }
        h.session.preview.seek(to: MediaTime(seconds: 1))
        h.drag(Vec2(200, 100), Vec2(300, 100))
        let separated = try #require(h.layer(id).transform.separatedPosition)
        #expect(separated.x.keyframes.count == 2 && separated.x.keyframes.last?.value == .number(300))
        #expect(separated.x.keyframes.last?.time == MediaTime(seconds: 1))
        #expect(separated.y.keyframes.count == 1)
        // A nudge down: a key on Y only.
        #expect(h.controller.keyDown(keyCode: 125, characters: "", modifiers: .shift))
        let nudged = try #require(h.layer(id).transform.separatedPosition)
        #expect(h.session.undoName == "Nudge")
        #expect(nudged.y.keyframes.count == 2 && nudged.y.keyframes.last?.value == .number(110))
        #expect(nudged.x == separated.x)
    }

    @Test func theMotionPathMarksEveryKeyedTimeAndMovesOnlyExistingKeys() throws {
        let (h, id) = try setUp()
        // X keyed at 0 s and 2 s; Y keyed at 1 s only.
        h.session.editComposition("Keys") { c in
            c.updateLayer(id) { layer in
                layer.transform.separatedPosition!.x = AnimatedProperty(.number(200), keyframes: [
                    Keyframe(time: .zero, value: .number(100)), Keyframe(time: MediaTime(seconds: 2), value: .number(300))])
                layer.transform.separatedPosition!.y = AnimatedProperty(.number(100), keyframes: [Keyframe(time: MediaTime(seconds: 1), value: .number(80))])
            }
        }
        h.view.projectDidChange(h.session.project)
        let path = try #require(h.controller.currentMotionPaths().first { $0.layerID == id })
        #expect(path.keys.map(\.time) == [.zero, MediaTime(seconds: 1), MediaTime(seconds: 2)])
        #expect(path.keys.allSatisfy { $0.inHandle == nil && $0.outHandle == nil })
        #expect(path.keys[1].point == Vec2(200, 80) && path.keys[1].path == .yPosition)
        // Dragging the 1 s marker moves Y's key (X has none there and keeps its curve).
        let base = h.composition
        let before = h.layer(id).transform.separatedPosition!
        let moved = MotionPaths.moveKey(path.keys[1].locator(layerID: id), by: Vec2(15, -10), in: base, parentWorld: .identity)
        let after = try #require(moved.layer(id)?.transform.separatedPosition)
        #expect(after.x == before.x)
        #expect(after.y.keyframes[0].value == .number(70))
        // The 0 s marker moves X's key there.
        let first = MotionPaths.moveKey(path.keys[0].locator(layerID: id), by: Vec2(5, 5), in: base, parentWorld: .identity)
        let shifted = try #require(first.layer(id)?.transform.separatedPosition)
        #expect(shifted.x.keyframes[0].value == .number(105) && shifted.y == before.y)
        // ⌘-click (spatial interpolation) does nothing to a dimension's key.
        #expect(MotionPaths.toggleSpatialInterpolation(path.keys[0].locator(layerID: id), in: base) == base)
    }
}
