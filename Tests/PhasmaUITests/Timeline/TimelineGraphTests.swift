// OWNER: Timeline workstream. The graph editor: its curves are the evaluator's samples, the value and
// speed graphs agree, and dragging a handle produces the `TemporalEase` the contract documents.
import AppKit
import Foundation
import Testing
import PhasmaCore
@testable import PhasmaUI

@MainActor
@Suite struct TimelineGraphTests {
    private func graphHarness(_ paths: [PropertyPath], mode: GraphMode) throws -> TimelineHarness {
        let h = try TimelineHarness()
        h.openTransform("Title")
        var selection = Selection()
        let title = h.layer("Title")
        selection.layerIDs = [title.id]
        selection.properties = Set(paths.map { PropertyAddress(compositionID: h.composition.id, layerID: title.id, path: $0) })
        for path in paths {
            for key in title.property(at: path)!.keyframes {
                selection.keyframes.insert(KeyframeRef(address: PropertyAddress(compositionID: h.composition.id, layerID: title.id, path: path), keyframeID: key.id))
            }
        }
        h.session.selection = selection
        h.panel.graphMode = mode
        h.panel.showsGraphEditor = true
        h.sync()
        return h
    }

    @Test func curvesAreTheEvaluatorsSamples() throws {
        let h = try graphHarness([.scale, .opacity], mode: .value)
        let content = try #require(h.panel.graphContent())
        #expect(content.items.map(\.path) == [.scale, .opacity])
        let title = h.layer("Title")
        for item in content.items {
            #expect(item.property == title.property(at: item.path))
            for time in GraphModel.sampleTimes(item, layout: h.panel.metrics, step: 2) {
                let expected = title.property(at: item.path)!.value(at: time - title.startTime).components!
                for d in item.dimensions { #expect(GraphModel.sample(item, dimension: d, at: time) == expected[d!]) }
            }
        }
        // And what the panel shows for the playhead equals the session's value.
        h.session.preview.seek(to: h.seconds(1))
        #expect(GraphModel.sample(content.items[1], dimension: 0, at: h.seconds(1)) == h.session.value(of: .opacity, layer: title.id)?.number)
    }

    @Test func valueAndSpeedGraphsAgree() throws {
        let h = try graphHarness([.scale], mode: .value)
        let valueItem = try #require(h.panel.graphContent()?.items.first)
        var speedItem = valueItem
        speedItem.showsSpeed = true
        // The speed graph is the slope of the value graph.
        for seconds in stride(from: 0.6, to: 1.95, by: 0.05) {
            let t = MediaTime(seconds: seconds), dt = MediaTime(seconds: 0.002)
            let slope = (GraphModel.sample(valueItem, dimension: 0, at: t + dt) - GraphModel.sample(valueItem, dimension: 0, at: t - dt)) / (2 * dt.seconds)
            let speed = GraphModel.sample(speedItem, dimension: 0, at: t)
            #expect(abs(slope - speed) <= max(0.02 * abs(speed), 0.05), "at \(seconds) s: slope \(slope), speed \(speed)")
        }
        // A spatial property's speed is the length of its velocity.
        let spatial = try #require(try graphHarness([.position], mode: .auto).panel.graphContent()?.items.first)
        #expect(spatial.showsSpeed && spatial.dimensions == [nil])
        let velocity = spatial.property.velocity(at: MediaTime(seconds: 1))
        #expect(abs(GraphModel.sample(spatial, dimension: nil, at: MediaTime(seconds: 1)) - (velocity[0] * velocity[0] + velocity[1] * velocity[1]).squareRoot()) < 1e-9)
    }

    @Test func handleDragMathIsTheDocumentedEase() {
        let out = GraphModel.easeFromValueHandle(keyTime: 1, keyValue: 10, span: 2, side: .outgoing, time: 1.5, value: 20, previousSpeed: 0)
        #expect(abs(out.influence - 0.25) < 1e-12 && abs(out.speed - 20) < 1e-12)
        let incoming = GraphModel.easeFromValueHandle(keyTime: 3, keyValue: 50, span: 2, side: .incoming, time: 2, value: 30, previousSpeed: 0)
        #expect(abs(incoming.influence - 0.5) < 1e-12 && abs(incoming.speed - 20) < 1e-12)
        // Reach is limited to the segment and never zero.
        #expect(GraphModel.easeFromValueHandle(keyTime: 0, keyValue: 0, span: 1, side: .outgoing, time: 5, value: 1, previousSpeed: 0).influence == 1)
        #expect(GraphModel.easeFromValueHandle(keyTime: 0, keyValue: 0, span: 1, side: .outgoing, time: -1, value: 1, previousSpeed: 7).speed == 7)
        let speed = GraphModel.easeFromSpeedHandle(keyTime: 0, span: 4, side: .outgoing, time: 1, speed: 33)
        #expect(speed.influence == 0.25 && speed.speed == 33)
    }

    @Test func draggingAValueHandleSetsInfluenceAndSpeed() throws {
        let h = try graphHarness([.scale], mode: .value)
        let content = try #require(h.panel.graphContent())
        let selected = Set(h.session.selection.keyframes.map { KeyframeLocator(layerID: $0.address.layerID, path: $0.address.path, keyframeID: $0.keyframeID) })
        let handle = try #require(GraphModel.handles(content.items, geometry: content.geometry, onlyFor: selected)
            .first { $0.keyIndex == 0 && $0.side == .outgoing && $0.dimension == 0 })
        let base = h.layer("Title").transform.scale
        let from = CGPoint(x: h.panel.timeFrame.minX + handle.point.x, y: handle.point.y)
        let to = CGPoint(x: from.x + 20, y: from.y - 30)
        h.drag(from: from, to: to)
        #expect(h.session.undoName == "Change Ease")
        let key = h.layer("Title").transform.scale.keyframes[0]
        let span = (base.keyframes[1].time - base.keyframes[0].time).seconds
        let t = (h.panel.metrics.time(atX: to.x - h.panel.timeFrame.minX) - h.layer("Title").startTime).seconds
        let v = content.geometry.value(atY: to.y, content.items[0].scaleKey)
        let reach = t - base.keyframes[0].time.seconds
        #expect(key.easeOut.count == 2)
        #expect(abs(key.easeOut[0].influence - reach / span) < 1e-9)
        #expect(abs(key.easeOut[0].speed - (v - base.keyframes[0].value.components![0]) / reach) < 1e-9)
        // The y dimension kept its ease; the key's joined incoming side follows the new speed.
        #expect(key.easeOut[1] == base.keyframes[0].easeOut[0])
        #expect(abs(key.easeIn[0].speed - key.easeOut[0].speed) < 1e-12)
        // The curve the renderer evaluates now leaves the key at that speed.
        let velocity = h.layer("Title").transform.scale.velocity(at: base.keyframes[0].time + MediaTime(seconds: 0.0001))
        #expect(abs(velocity[0] - key.easeOut[0].speed) <= max(abs(key.easeOut[0].speed) * 0.02, 0.5))
    }

    @Test func draggingASpeedHandleSetsItsHeightAsSpeed() throws {
        let h = try graphHarness([.position], mode: .auto)
        let content = try #require(h.panel.graphContent())
        let item = content.items[0]
        let handle = try #require(GraphModel.handles(content.items, geometry: content.geometry, onlyFor: nil).first { $0.keyIndex == 1 && $0.side == .incoming })
        let from = CGPoint(x: h.panel.timeFrame.minX + handle.point.x, y: handle.point.y)
        let to = CGPoint(x: from.x - 10, y: from.y - 25)
        h.drag(from: from, to: to, flags: .option)
        let key = h.layer("Title").transform.position.keyframes[1]
        #expect(key.easeIn.count == 1)
        #expect(abs(key.easeIn[0].speed - content.geometry.value(atY: to.y, item.scaleKey)) < 1e-9)
        // ⌥ broke the key: its outgoing side kept its speed.
        #expect(key.easeOut[0].speed != key.easeIn[0].speed)
    }

    @Test func draggingAGraphPointChangesTimeAndValue() throws {
        let h = try graphHarness([.opacity], mode: .value)
        h.session.isSnappingEnabled = false
        let content = try #require(h.panel.graphContent())
        let point = try #require(GraphModel.points(content.items, geometry: content.geometry).first { $0.keyIndex == 1 })
        // Select just this key.
        let from = CGPoint(x: h.panel.timeFrame.minX + point.point.x, y: point.point.y)
        h.click(from)
        let fps = h.composition.frameRate.fps
        let to = CGPoint(x: from.x + CGFloat(h.panel.pointsPerSecond / fps) * 4, y: from.y + 40)
        h.drag(from: from, to: to)
        let before = h.panel.graphRanges
        #expect(before != nil) // ranges hold still while and after dragging
        let key = h.layer("Title").transform.opacity.keyframes[1]
        let expected = 100 + (content.geometry.value(atY: point.point.y + 40, content.items[0].scaleKey) - content.geometry.value(atY: point.point.y, content.items[0].scaleKey))
        #expect(key.time == h.seconds(1.2) + h.frames(4))
        #expect(abs(key.value.number! - expected) < 1e-9)
        // Fit releases the held ranges.
        h.panel.fitGraph(selectionOnly: false)
        #expect(h.panel.graphRanges == nil)
    }

    /// With snapping on, a key dragged in the graph lands on the playhead when it comes within reach.
    @Test func graphKeysSnapToThePlayhead() throws {
        let h = try graphHarness([.opacity], mode: .value)
        h.session.isSnappingEnabled = true
        let playhead = h.seconds(2.5)
        h.session.preview.seek(to: playhead)
        h.sync()
        let content = try #require(h.panel.graphContent())
        let point = try #require(GraphModel.points(content.items, geometry: content.geometry).first { $0.keyIndex == 1 })
        let from = CGPoint(x: h.panel.timeFrame.minX + point.point.x, y: point.point.y)
        h.click(from)
        // To 2 points short of the playhead (well within the snap reach), straight across.
        let to = CGPoint(x: h.panel.timeFrame.minX + h.panel.metrics.x(for: playhead) - 2, y: from.y)
        h.drag(from: from, to: to)
        let key = h.layer("Title").transform.opacity.keyframes[1]
        #expect(h.layer("Title").startTime + key.time == playhead)
    }

    @Test func eachUnitHasOneAxisAndNoLabelsCollide() throws {
        // Position's speed (px/s, a spatial property in Auto) and opacity (%) shown together.
        let h = try graphHarness([.position, .opacity], mode: .auto)
        let content = try #require(h.panel.graphContent())
        #expect(Set(content.items.map(\.scaleKey)).count == 2)
        let atlas = try #require(h.panel.timeCanvas.renderer?.labels)
        let axes = h.panel.graphAxes(content: content) { atlas.measure($0, style: .small, scale: 2) / 2 }
        #expect(axes.count == 2 && Set(axes.map(\.scale)).count == 2)
        #expect(axes.map(\.scale).contains(GraphScaleKey(unit: .pixels, speed: true)) && axes.map(\.scale).contains(GraphScaleKey(unit: .percent, speed: false)))
        let labels = axes.flatMap(\.labels)
        #expect(axes.allSatisfy { $0.labels.count >= 2 })
        for (i, a) in labels.enumerated() {
            // Each label fits its text.
            #expect(a.textRect.width >= atlas.measure(a.text, style: .small, scale: 2) / 2)
            for b in labels[(i + 1)...] { #expect(!a.backing.intersects(b.backing), "\(a.text) overlaps \(b.text)") }
        }
        // Two properties with the same unit (scale and opacity, both %) share one axis.
        let shared = try graphHarness([.scale, .opacity], mode: .value)
        let sharedContent = try #require(shared.panel.graphContent())
        #expect(sharedContent.items.filter(\.isGraphable).count == 2)
        #expect(shared.panel.graphAxes(content: sharedContent) { _ in 30 }.count == 1)
        if let dir = ProcessInfo.processInfo.environment["PHASMA_TIMELINE_SNAPSHOTS"], let image = h.panel.snapshotImage() {
            let rep = NSBitmapImageRep(cgImage: image)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir).appendingPathComponent("graph-two-units.png"))
        }
    }

    // MARK: Which curves show

    /// The owner's report: a property row with no keys stays selected, keys of another property are
    /// picked in the layer bars, and the graph said "These properties have no graph" instead of showing
    /// (and letting you edit) the picked keys' curve.
    @Test func keysPickedInTheLayerBarsBringTheirCurves() throws {
        let h = try TimelineHarness()
        h.openTransform("Title")
        let title = h.layer("Title")
        #expect(!title.transform.rotation.isAnimated)
        // Select Rotation's row (no keys), as X Position was in the report.
        let rotation = try #require(h.row(of: "Title", path: .rotation))
        h.panel.selectRow(rotation, flags: [])
        h.sync()
        // Click Opacity's second key.
        let opacity = try #require(h.row(of: "Title", path: .opacity))
        h.click(h.timePoint(h.keyTime("Title", .opacity, 1), row: opacity))
        let opacityAddress = PropertyAddress(compositionID: h.composition.id, layerID: title.id, path: .opacity)
        #expect(h.session.selection.keyframes.map(\.address) == [opacityAddress])
        #expect(h.session.selection.properties == [opacityAddress])

        h.panel.graphMode = .value
        h.panel.showsGraphEditor = true
        h.sync()
        let content = try #require(h.panel.graphContent())
        #expect(content.items.filter(\.isGraphable).map(\.path) == [.opacity])
        // The selected key's handles are there to drag.
        let selected = Set(h.session.selection.keyframes.map { KeyframeLocator(layerID: $0.address.layerID, path: $0.address.path, keyframeID: $0.keyframeID) })
        #expect(!GraphModel.handles(content.items, geometry: content.geometry, onlyFor: selected).isEmpty || title.transform.opacity.keyframes[1].interpolationIn != .bezier)
        #expect(GraphModel.points(content.items, geometry: content.geometry).contains { selected.contains($0.key) })

        // Deselecting the key (a click on an empty part of the graph) keeps the curve.
        h.click(CGPoint(x: h.panel.timeFrame.minX + 4, y: h.panel.graphPlot.minY + 4))
        #expect(h.session.selection.keyframes.isEmpty)
        #expect(h.panel.graphContent()?.items.map(\.path) == [.opacity])
    }

    /// A selection made some other way (a paste, a command) with a stale keyless row still graphs the keys.
    @Test func selectedKeysAlwaysGraphEvenBesideAStaleRow() throws {
        let h = try TimelineHarness()
        h.openTransform("Title")
        let title = h.layer("Title")
        var selection = Selection()
        selection.layerIDs = [title.id]
        selection.properties = [PropertyAddress(compositionID: h.composition.id, layerID: title.id, path: .rotation)]
        let opacity = PropertyAddress(compositionID: h.composition.id, layerID: title.id, path: .opacity)
        selection.keyframes = Set(title.transform.opacity.keyframes.prefix(2).map { KeyframeRef(address: opacity, keyframeID: $0.id) })
        h.session.selection = selection
        h.panel.showsGraphEditor = true
        h.sync()
        let content = try #require(h.panel.graphContent())
        #expect(content.items.map(\.path) == [.rotation, .opacity])
        #expect(content.items.filter(\.isGraphable).map(\.path) == [.opacity])
    }

    /// With only a layer selected the graph shows its open animated properties; picking one key there
    /// keeps every curve (it doesn't shrink to the key's property).
    @Test func pickingAKeyInALayersGraphKeepsEveryCurve() throws {
        let h = try TimelineHarness()
        h.openTransform("Title")
        let title = h.layer("Title")
        var selection = Selection()
        selection.layerIDs = [title.id]
        h.session.selection = selection
        h.panel.graphMode = .value
        h.panel.showsGraphEditor = true
        h.sync()
        let before = try #require(h.panel.graphContent())
        #expect(before.items.count > 1)
        let point = try #require(GraphModel.points(before.items, geometry: before.geometry).first { $0.key.path == .opacity && $0.keyIndex == 1 })
        h.click(CGPoint(x: h.panel.timeFrame.minX + point.point.x, y: point.point.y))
        #expect(h.session.selection.keyframes.count == 1)
        #expect(h.panel.graphContent()?.items.map(\.path) == before.items.map(\.path))
    }
}
