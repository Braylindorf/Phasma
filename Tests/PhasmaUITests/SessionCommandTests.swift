// OWNER: Shell workstream (W8). Headless tests of the session commands: each one's result, its undo and
// redo, its action name, and its validation with the reason it gives.
import Foundation
import simd
import Testing
import PhasmaCore
import PhasmaEngine
@testable import PhasmaUI

@MainActor
func makeSession(layers: Int = 0) throws -> EditorSession {
    let session = EditorSession(services: try EngineServices(), usesAudioDevice: false)
    session.useSettingsStore(UserDefaults(suiteName: "phasma.tests.\(UUID().uuidString)")!)
    session.addComposition(Composition(name: "Main", size: PixelSize(width: 400, height: 200), duration: MediaTime(seconds: 4)))
    for i in 0..<layers {
        let composition = try #require(session.composition)
        session.addLayer(.solid(name: "Solid \(i + 1)", color: .white, size: PixelSize(width: 100, height: 50), in: composition))
    }
    return session
}

private func seconds(_ value: Double) -> MediaTime { MediaTime(seconds: value) }

/// Undo, check, redo, check.
@MainActor
private func roundTrip(_ session: EditorSession, name: String, before: Project, after: Project) {
    #expect(session.undoName == name)
    session.undo()
    #expect(session.project == before)
    session.redo()
    #expect(session.project == after)
}

@MainActor
@Suite struct LayerCommands {
    @Test func newLayersGoAboveTheSelectionWithAfterEffectsNames() throws {
        let session = try makeSession(layers: 2)
        let bottom = try #require(session.composition?.layers.last)
        session.selectLayers([bottom.id])
        let before = session.project
        let id = try #require(session.newNullObject())
        #expect(session.undoName == "New Null Object" && session.selection.layerIDs == [id])
        #expect(session.composition?.layers.map(\.name) == ["Solid 2", "Null 1", "Solid 1"])
        roundTrip(session, name: "New Null Object", before: before, after: session.project)
        #expect(session.newTextLayer("Title") != nil && session.undoName == "New Text Layer")
        #expect(session.newShapeLayer() != nil && session.undoName == "New Shape Layer")
        #expect(session.newAdjustmentLayer() != nil && session.composition?.layers.first?.switches.isAdjustment == true)
        #expect(session.newCamera() != nil && session.composition?.layers.first?.switches.is3D == true)
        let solid = session.newSolid(SolidSettings(name: "Red", size: PixelSize(width: 10, height: 10), color: RGBAColor(red: 1, green: 0, blue: 0)))
        #expect(solid != nil && session.undoName == "New Solid")
    }

    @Test func newLayersNeedAComposition() throws {
        let session = EditorSession(services: try EngineServices(), usesAudioDevice: false)
        #expect(session.problem(for: .newSolid) == CommandReason.noComposition)
        #expect(session.newNullObject() == nil && !session.canUndo)
        #expect(!session.perform(.newNull))
    }

    @Test func deleteDuplicateAndSplit() throws {
        let session = try makeSession(layers: 2)
        session.deselectAll()
        #expect(session.problem(for: .delete) == CommandReason.noLayer)
        let top = try #require(session.composition?.layers.first)
        session.selectLayers([top.id])
        #expect(session.perform(.duplicate))
        #expect(session.undoName == "Duplicate Layer" && session.composition?.layers.count == 3)
        #expect(session.composition?.layers.first?.name == "Solid 3")
        session.goTo(seconds(2))
        session.selectLayers([top.id])
        #expect(session.problem(for: .splitLayer) == nil)
        #expect(session.perform(.splitLayer))
        let halves = try #require(session.composition?.layers.filter { $0.name == "Solid 2" })
        #expect(halves.count == 2 && session.undoName == "Split Layer")
        #expect(halves.map(\.inPoint).sorted() == [.zero, seconds(2)] && halves.map(\.outPoint).sorted() == [seconds(2), seconds(4)])
        // The playhead at the very start: nothing to split.
        session.goTo(.zero)
        #expect(session.problem(for: .splitLayer) == "No selected layer spans the playhead.")
        session.selectLayers([top.id])
        #expect(session.perform(.delete))
        #expect(session.composition?.layer(top.id) == nil && session.undoName == "Delete Layer" && session.selection.isEmpty)
    }

    @Test func lockedLayersAreLeftAloneAndSayWhy() throws {
        let session = try makeSession(layers: 1)
        let layer = try #require(session.composition?.layers.first)
        session.selectLayers([layer.id])
        session.toggleSwitch(.lock)
        #expect(session.undoName == "Lock" && session.composition?.layers.first?.switches.isLocked == true)
        #expect(session.problem(for: .duplicate) == CommandReason.locked)
        #expect(session.problem(for: .layerSwitch, argument: "lock") == nil)
        #expect(session.problem(for: .unlockAllLayers) == nil)
        session.perform(.unlockAllLayers)
        #expect(session.composition?.layers.first?.switches.isLocked == false && session.undoName == "Unlock All Layers")
        #expect(session.problem(for: .unlockAllLayers) == "No layer is locked.")
    }

    @Test func stackingOrder() throws {
        let session = try makeSession(layers: 3) // top: Solid 3, Solid 2, Solid 1
        let names = { session.composition?.layers.map(\.name) ?? [] }
        let middle = try #require(session.composition?.layers[1])
        session.selectLayers([middle.id])
        session.perform(.bringForward)
        #expect(names() == ["Solid 2", "Solid 3", "Solid 1"] && session.undoName == "Bring Layer Forward")
        #expect(session.problem(for: .bringToFront) == "The selected layers are already at the top.")
        session.perform(.sendToBack)
        #expect(names() == ["Solid 3", "Solid 1", "Solid 2"])
        #expect(session.problem(for: .sendBackward) == "The selected layers are already at the bottom.")
        session.perform(.bringToFront)
        #expect(names() == ["Solid 2", "Solid 3", "Solid 1"])
    }

    @Test func switchesTurnOnForAllWhenAnyIsOff() throws {
        let session = try makeSession(layers: 2)
        let layers = try #require(session.composition?.layers)
        session.selectLayers([layers[0].id])
        session.toggleSwitch(.solo)
        session.selectLayers(layers.map(\.id))
        #expect(!session.isChecked(.layerSwitch, argument: "solo"))
        session.perform(.layerSwitch, argument: "solo")
        #expect(session.composition?.layers.allSatisfy(\.switches.isSolo) == true && session.isChecked(.layerSwitch, argument: "solo"))
        session.perform(.layerSwitch, argument: "solo")
        #expect(session.composition?.layers.allSatisfy { !$0.switches.isSolo } == true)
        session.perform(.layerSwitch, argument: "threeD")
        #expect(session.composition?.layers.allSatisfy { $0.switches.is3D && $0.transform.position.base.kind == .vec3 } == true)
        session.perform(.layerSwitch, argument: "threeD")
        #expect(session.composition?.layers.allSatisfy { $0.transform.position.base.kind == .vec2 } == true)
    }

    @Test func parentingKeepsTheChildInPlace() throws {
        let session = try makeSession(layers: 1)
        let child = try #require(session.composition?.layers.first)
        let nullID = try #require(session.newNullObject())
        session.editComposition("Move Null") { comp in
            comp.updateLayer(nullID) { $0.transform.position.base = .vec2(Vec2(300, 150)); $0.transform.rotation.base = .number(90); $0.transform.scale.base = .vec2(Vec2(50, 50)) }
        }
        let composition = try #require(session.composition)
        let before = composition.worldMatrix(of: child.id, at: .zero)
        session.selectLayers([child.id])
        #expect(session.problem(for: .setParent, argument: nullID.uuidString) == nil)
        session.perform(.setParent, argument: nullID.uuidString)
        #expect(session.undoName == "Set Parent" && session.composition?.layer(child.id)?.parentID == nullID)
        let after = try #require(session.composition).worldMatrix(of: child.id, at: .zero)
        for (a, b) in [(Vec2(0, 0), Vec2(0, 0)), (Vec2(100, 50), Vec2(100, 50)), (Vec2(37, 11), Vec2(37, 11))] {
            #expect(simd_distance(before.apply(a), after.apply(b)) < 1e-6)
        }
        session.selectLayers([nullID])
        #expect(session.problem(for: .setParent, argument: child.id.uuidString) == "That would make a parenting loop.")
        #expect(session.problem(for: .setParent, argument: nullID.uuidString) == "A layer can't be its own parent.")
        session.selectLayers([child.id])
        session.perform(.setParent, argument: nil)
        #expect(session.undoName == "Unparent" && session.composition?.layer(child.id)?.parentID == nil)
        let unparented = try #require(session.composition).worldMatrix(of: child.id, at: .zero)
        #expect(simd_distance(before.apply(Vec2(37, 11)), unparented.apply(Vec2(37, 11))) < 1e-6)
    }

    @Test func trackMatteUsesTheLayerAboveAndHidesIt() throws {
        let session = try makeSession(layers: 2)
        let layers = try #require(session.composition?.layers)
        session.selectLayers([layers[0].id])
        #expect(session.problem(for: .trackMatte, argument: "alpha") != nil)
        session.selectLayers([layers[1].id])
        session.perform(.trackMatte, argument: "lumaInverted")
        let matte = try #require(session.composition?.layer(layers[1].id)?.matte)
        #expect(matte.layerID == layers[0].id && matte.channel == .luma && matte.isInverted)
        #expect(session.composition?.layer(layers[0].id)?.switches.isVisible == false)
        #expect(session.isChecked(.trackMatte, argument: "lumaInverted"))
    }

    @Test func precomposeReplacesTheSelectionWithOneLayer() throws {
        let session = try makeSession(layers: 3)
        let layers = try #require(session.composition?.layers)
        session.selectLayers([layers[0].id, layers[2].id])
        let before = session.project
        let nested = try #require(session.precompose(name: "Pre-comp 1", movingAllAttributes: true))
        #expect(session.undoName == "Pre-compose")
        #expect(session.composition?.layers.count == 2 && session.composition?.layers.first?.source.compositionID == nested)
        #expect(session.project.composition(nested)?.layers.map(\.id) == [layers[0].id, layers[2].id])
        roundTrip(session, name: "Pre-compose", before: before, after: session.project)
        // One layer, leaving its attributes outside.
        session.selectLayers([layers[1].id])
        session.editComposition("Effect") { $0.updateLayer(layers[1].id) { $0.effects = [EffectInstance(typeID: "channel.invert")] } }
        let single = try #require(session.precompose(name: "Inner", movingAllAttributes: false))
        let outer = try #require(session.composition?.layer(layers[1].id))
        #expect(outer.source.compositionID == single && outer.effects.count == 1)
        #expect(session.project.composition(single)?.layers.first?.effects.isEmpty == true)
        #expect(session.project.composition(single)?.size == PixelSize(width: 100, height: 50))
    }

    @Test func timeCommands() throws {
        let session = try makeSession(layers: 1)
        let layer = try #require(session.composition?.layers.first)
        session.selectLayers([layer.id])
        session.goTo(seconds(1))
        session.perform(.trimInPoint)
        #expect(session.composition?.layer(layer.id)?.inPoint == seconds(1) && session.undoName == "Trim In Point")
        session.goTo(seconds(2))
        session.perform(.moveInPoint)
        #expect(session.composition?.layer(layer.id)?.inPoint == seconds(2) && session.composition?.layer(layer.id)?.startTime == seconds(1))
        session.goTo(seconds(1))
        session.perform(.trimOutPoint)
        // ⌥] at 1 s (before the in point at 2 s) changes nothing.
        #expect(session.composition?.layer(layer.id)?.outPoint == seconds(5))
        session.timeStretch(to: 200, holding: .inPoint)
        let stretched = try #require(session.composition?.layer(layer.id))
        #expect(stretched.stretch == 200 && stretched.outPoint - stretched.inPoint == seconds(6) && session.undoName == "Time Stretch")
        // Core reverses a layer by reversing its keyframes (and, for footage and nested compositions,
        // its source clock through time remapping): the stretch stays as it was.
        session.perform(.reverseLayer)
        #expect(session.composition?.layer(layer.id)?.stretch == 200)
        #expect(session.composition?.layer(layer.id)?.isTimeRemapEnabled == false) // a solid has no source clock
        #expect(session.problem(for: .toggleTimeRemap) == "Time remapping works on footage and nested compositions.")
    }

    @Test func sequenceLayersPutsThemEndToEnd() throws {
        let session = try makeSession(layers: 3)
        session.editComposition("Shorten") { comp in for i in comp.layers.indices { comp.layers[i].outPoint = MediaTime(seconds: 1) } }
        session.selectAllLayers()
        session.sequenceLayers(overlap: .zero)
        let ins = session.composition?.layers.map(\.inPoint)
        #expect(ins == [.zero, seconds(1), seconds(2)] && session.undoName == "Sequence Layers")
        session.selectLayers([try #require(session.composition?.layers.first?.id)])
        #expect(session.problem(for: .sequenceLayers) == "Select two or more layers to sequence.")
    }

    @Test func transformCommands() throws {
        let session = try makeSession(layers: 1)
        let layer = try #require(session.composition?.layers.first)
        session.selectLayers([layer.id])
        session.perform(.fitToComp)
        #expect(session.composition?.layer(layer.id)?.transform.scale.base == .vec2(Vec2(400, 400)) && session.undoName == "Fit to Comp")
        session.perform(.fitToCompWidth)
        #expect(session.composition?.layer(layer.id)?.transform.scale.base == .vec2(Vec2(400, 400)))
        session.perform(.flipHorizontal)
        #expect(session.composition?.layer(layer.id)?.transform.scale.base == .vec2(Vec2(-400, 400)))
        session.perform(.resetTransform)
        #expect(session.composition?.layer(layer.id)?.transform == LayerTransform(anchor: Vec2(50, 25), position: Vec2(200, 100)))
        session.editComposition("Anchor") { $0.updateLayer(layer.id) { $0.transform.anchorPoint.base = .vec2(.zero) } }
        let world = try #require(session.composition).worldMatrix(of: layer.id, at: .zero)
        session.perform(.centerAnchorPoint)
        let centered = try #require(session.composition?.layer(layer.id))
        #expect(centered.transform.anchorPoint.base == .vec2(Vec2(50, 25)))
        #expect(simd_distance(world.apply(Vec2(10, 10)), try #require(session.composition).worldMatrix(of: layer.id, at: .zero).apply(Vec2(10, 10))) < 1e-9)
    }

    @Test func alignAndDistribute() throws {
        let session = try makeSession(layers: 3)
        session.editComposition("Spread") { comp in
            for (i, x) in [60.0, 120.0, 330.0].enumerated() { comp.layers[i].transform.position.base = .vec2(Vec2(x, 40 + Double(i) * 30)) }
        }
        session.selectAllLayers()
        session.align(.left, to: .composition)
        #expect(session.composition?.layers.allSatisfy { $0.transform.position.base.vec2?.x == 50 } == true && session.undoName == "Align Layers")
        session.undo()
        session.distribute(.horizontalCenter)
        let xs = session.composition?.layers.compactMap { $0.transform.position.base.vec2?.x }.sorted()
        #expect(xs == [60, 195, 330] && session.undoName == "Distribute Layers")
        session.selectLayers([try #require(session.composition?.layers.first?.id)])
        #expect(session.problem(for: .showPanel) == nil && session.alignProblem(distribute: true) == "Select three or more layers to distribute.")
    }

    @Test func selectionCommands() throws {
        let session = try makeSession(layers: 3)
        session.perform(.selectAll)
        #expect(session.selection.layerIDs.count == 3)
        let first = try #require(session.composition?.layers.first)
        session.selectLayers([first.id])
        session.perform(.invertSelection)
        #expect(session.selection.layerIDs.count == 2 && !session.selection.layerIDs.contains(first.id))
        session.perform(.selectPreviousLayer)
        #expect(session.selection.layerIDs == [first.id])
        session.perform(.selectPreviousLayer)
        #expect(session.selection.layerIDs == [try #require(session.composition?.layers.last?.id)])
        session.setLabel(.mango)
        session.selectLayers([first.id])
        session.perform(.selectLabelGroup)
        #expect(session.selection.layerIDs.count == 2)
        session.perform(.deselectAll)
        #expect(session.selection.isEmpty && session.problem(for: .deselectAll) == "Nothing is selected.")
    }

    @Test func blendModesCycle() throws {
        let session = try makeSession(layers: 1)
        session.selectAllLayers()
        session.perform(.nextBlendMode)
        #expect(session.composition?.layers.first?.blendMode == .darken && session.undoName == "Blending Mode")
        session.perform(.previousBlendMode)
        session.perform(.previousBlendMode)
        #expect(session.composition?.layers.first?.blendMode == .silhouetteLuma)
        #expect(session.isChecked(.blendMode, argument: "silhouetteLuma"))
    }

    @Test func markers() throws {
        let session = try makeSession(layers: 1)
        session.deselectAll()
        session.goTo(seconds(1))
        session.perform(.addMarker)
        #expect(session.composition?.markers.map(\.time) == [seconds(1)] && session.undoName == "Add Marker")
        let layer = try #require(session.composition?.layers.first)
        session.editComposition("Move") { $0.shiftLayer(layer.id, by: MediaTime(seconds: 0.5)) }
        session.selectLayers([layer.id])
        session.perform(.addMarker)
        #expect(session.composition?.layer(layer.id)?.markers.map(\.time) == [seconds(0.5)])
        session.perform(.removeMarkers)
        #expect(session.composition?.layer(layer.id)?.markers.isEmpty == true && session.problem(for: .removeMarkers) == "The selected layers have no markers.")
    }
}

@MainActor
@Suite struct PropertyCommands {
    @Test func multiLayerRelativeEditsKeepEachLayersOwnValue() throws {
        let session = try makeSession(layers: 2)
        let layers = try #require(session.composition?.layers)
        session.editComposition("Spread") { comp in
            comp.layers[0].transform.position.base = .vec2(Vec2(10, 20))
            comp.layers[1].transform.position.base = .vec2(Vec2(100, 200))
        }
        let base = try #require(session.beginInteractiveEdit())
        for step in 1...4 {
            session.previewInteractiveEdit(session.offsetting(base, path: .position, layers: Set(layers.map(\.id)), by: [Double(step) * 5, 0]))
        }
        session.commitInteractiveEdit("Change Position")
        #expect(session.composition?.layers.map { $0.transform.position.base } == [.vec2(Vec2(30, 20)), .vec2(Vec2(120, 200))])
        #expect(session.undoName == "Change Position")
        // Opacity is clamped to its range.
        session.setValue(.number(140), of: .opacity, layers: Set(layers.map(\.id)))
        #expect(session.composition?.layers.allSatisfy { $0.transform.opacity.base == .number(100) } == true)
        #expect(session.sharedValue(of: .opacity, layers: Set(layers.map(\.id))) == .some(.number(100)))
        #expect(session.sharedValue(of: .position, layers: Set(layers.map(\.id))) == .some(nil))
    }

    @Test func keyframesStopwatchNavigationAndEases() throws {
        let session = try makeSession(layers: 1)
        let layer = try #require(session.composition?.layers.first)
        let compositionID = try #require(session.activeCompositionID)
        let address = PropertyAddress(compositionID: compositionID, layerID: layer.id, path: .opacity)
        #expect(session.problem(for: .addKeyframe) == CommandReason.noProperty)
        var selection = Selection()
        selection.layerIDs = [layer.id]
        selection.properties = [address]
        session.selection = selection
        session.perform(.toggleStopwatch)
        #expect(session.composition?.layer(layer.id)?.transform.opacity.keyframes.count == 1 && session.undoName == "Add Keyframe")
        session.goTo(seconds(2))
        session.perform(.addKeyframe)
        let keys = try #require(session.composition?.layer(layer.id)?.transform.opacity.keyframes)
        #expect(keys.map(\.time) == [.zero, seconds(2)])
        #expect(session.selection.keyframes.count == 1)
        session.perform(.previousKeyframe)
        #expect(session.currentTime == .zero)
        #expect(session.problem(for: .previousKeyframe) == "There's no keyframe before the playhead.")
        session.perform(.nextKeyframe)
        #expect(session.currentTime == seconds(2))
        var withKeys = session.selection
        withKeys.keyframes = Set(keys.map { KeyframeRef(address: address, keyframeID: $0.id) })
        session.selection = withKeys
        session.perform(.easyEase)
        let eased = try #require(session.composition?.layer(layer.id)?.transform.opacity.keyframes)
        #expect(eased.allSatisfy { $0.interpolationIn == .bezier && $0.interpolationOut == .bezier && $0.easeOut == [.easy] })
        #expect(session.undoName == "Easy Ease")
        session.perform(.toggleHoldKeyframe)
        #expect(session.composition?.layer(layer.id)?.transform.opacity.keyframes.allSatisfy { $0.interpolationOut == .hold } == true)
        session.perform(.toggleHoldKeyframe)
        #expect(session.composition?.layer(layer.id)?.transform.opacity.keyframes.allSatisfy { $0.interpolationOut == .linear } == true)
        session.setKeyframeVelocity(incoming: TemporalEase(influence: 0.5, speed: 10), outgoing: nil)
        #expect(session.composition?.layer(layer.id)?.transform.opacity.keyframes.first?.easeIn == [TemporalEase(influence: 0.5, speed: 10)])
        session.perform(.delete)
        #expect(session.composition?.layer(layer.id)?.transform.opacity.keyframes.isEmpty == true && session.undoName == "Delete Keyframes")
    }

    @Test func expressionsAddEnableConvertAndRemove() throws {
        let session = try makeSession(layers: 1)
        let layer = try #require(session.composition?.layers.first)
        let compositionID = try #require(session.activeCompositionID)
        var selection = Selection()
        selection.layerIDs = [layer.id]
        selection.properties = [PropertyAddress(compositionID: compositionID, layerID: layer.id, path: .rotation)]
        session.selection = selection
        #expect(session.problem(for: .toggleExpression) == "The selected properties have no expression.")
        session.setExpression("time * 10")
        #expect(session.undoName == "Add Expression" && session.composition?.layer(layer.id)?.transform.rotation.expression?.text == "time * 10")
        session.perform(.toggleExpression)
        #expect(session.undoName == "Disable Expression" && session.composition?.layer(layer.id)?.transform.rotation.expression?.isEnabled == false)
        #expect(session.problem(for: .convertExpressionToKeyframes) == "The selected properties have no enabled expression.")
        session.perform(.toggleExpression)
        session.perform(.convertExpressionToKeyframes)
        let rotation = try #require(session.composition?.layer(layer.id)?.transform.rotation)
        #expect(rotation.keyframes.count == 120 && rotation.expression?.isEnabled == false)
        #expect(rotation.keyframes[30].value == .number(10))
        session.perform(.removeExpression)
        #expect(session.composition?.layer(layer.id)?.transform.rotation.expression == nil && session.undoName == "Remove Expression")
    }

    @Test func resetPutsTheDefaultBack() throws {
        let session = try makeSession(layers: 1)
        let layer = try #require(session.composition?.layers.first)
        session.editComposition("Move") { $0.updateLayer(layer.id) { $0.transform.position.base = .vec2(Vec2(1, 1)); $0.transform.opacity.base = .number(10) } }
        session.resetProperty(.position, layers: [layer.id])
        session.resetProperty(.opacity, layers: [layer.id])
        #expect(session.composition?.layer(layer.id)?.transform.position.base == .vec2(Vec2(200, 100)))
        #expect(session.composition?.layer(layer.id)?.transform.opacity.base == .number(100) && session.undoName == "Reset Opacity")
    }

    @Test func revealRequestsNameTheRightProperties() throws {
        let session = try makeSession(layers: 1)
        let layer = try #require(session.composition?.layers.first)
        session.perform(.revealPosition)
        let first = try #require(session.extras.revealRequest)
        #expect(first.kind == .position && first.paths == [.position] && first.layerIDs == [layer.id])
        session.editComposition("Animate") { $0.setAnimated(true, of: .rotation, layer: layer.id, at: .zero) }
        session.perform(.revealAnimated)
        #expect(session.extras.revealRequest?.paths == [.rotation] && session.extras.revealRequest?.serial == first.serial + 1)
        session.editComposition("Change") { $0.updateLayer(layer.id) { $0.transform.opacity.base = .number(50) } }
        session.reveal(.modified)
        #expect(session.extras.revealRequest?.paths == [.rotation, .opacity])
    }
}

@MainActor
@Suite struct EffectAndMaskCommands {
    @Test func applyReorderEnableResetRemove() throws {
        let session = try makeSession(layers: 2)
        session.selectAllLayers()
        let created = session.applyEffect("channel.invert")
        #expect(created.count == 2 && session.undoName == "Apply Invert" && session.extras.recentEffectIDs.first == "channel.invert")
        session.applyEffect("generate.fill")
        let layer = try #require(session.composition?.layers.first)
        #expect(layer.effects.map(\.typeID) == ["channel.invert", "generate.fill"])
        session.moveEffect(layer.effects[1].id, of: layer.id, by: -1)
        #expect(session.composition?.layer(layer.id)?.effects.map(\.typeID) == ["generate.fill", "channel.invert"] && session.undoName == "Reorder Effects")
        let fill = layer.effects[1]
        session.setEffectEnabled(fill.id, of: [layer.id], enabled: false)
        #expect(session.composition?.layer(layer.id)?.effects.first?.isEnabled == false && session.undoName == "Effect Off")
        session.editComposition("Change") { $0.updateLayer(layer.id) { $0.effects[0].params["opacity"] = .number(10) } }
        session.resetEffect(fill.id, of: layer.id)
        #expect(session.composition?.layer(layer.id)?.effects.first?.params["opacity"] == .number(100) && session.undoName == "Reset Fill")
        session.applyEffect("channel.invert")
        #expect(session.composition?.layer(layer.id)?.effects.last?.name == "Invert 2")
        session.perform(.applyLastEffect)
        #expect(session.composition?.layer(layer.id)?.effects.count == 4)
        session.perform(.removeAllEffects)
        #expect(session.composition?.layers.allSatisfy(\.effects.isEmpty) == true && session.problem(for: .removeAllEffects) == "The selected layers have no effects.")
        #expect(session.applyEffect("no.such.effect").isEmpty && session.statusMessage == "That effect isn't available.")
    }

    @Test func masks() throws {
        let session = try makeSession(layers: 1)
        let layer = try #require(session.composition?.layers.first)
        session.selectLayers([layer.id])
        #expect(session.problem(for: .invertMask) == "The selected layers have no masks.")
        session.perform(.newEllipseMask)
        let mask = try #require(session.composition?.layer(layer.id)?.masks.first)
        #expect(mask.path.base.path?.bounds == Rect(x: 0, y: 0, width: 100, height: 50) && session.undoName == "New Mask")
        #expect(session.selection.maskIDs == [mask.id])
        session.perform(.invertMask)
        session.perform(.maskMode, argument: "subtract")
        session.perform(.lockMask)
        let changed = try #require(session.composition?.layer(layer.id)?.masks.first)
        #expect(changed.isInverted && changed.mode == .subtract && changed.isLocked)
        session.perform(.deleteMask)
        #expect(session.composition?.layer(layer.id)?.masks.count == 1) // locked masks stay
        session.perform(.lockMask)
        session.perform(.deleteMask)
        #expect(session.composition?.layer(layer.id)?.masks.isEmpty == true && session.undoName == "Delete Mask")
        let null = try #require(session.newNullObject())
        session.selectLayers([null])
        #expect(session.problem(for: .newMask) == "Nulls and cameras have no picture to mask.")
    }

    @Test func animationPresetsSaveAndApply() throws {
        let session = try makeSession(layers: 2)
        let layers = try #require(session.composition?.layers)
        session.editComposition("Animate") { comp in
            comp.updateLayer(layers[0].id) { layer in
                layer.transform.opacity = AnimatedProperty(.number(0), keyframes: [Keyframe(time: MediaTime(seconds: 1), value: .number(0)),
                                                                                   Keyframe(time: MediaTime(seconds: 2), value: .number(100))])
                layer.effects = [EffectInstance(typeID: "channel.invert", name: "Invert")]
            }
        }
        session.selectLayers([layers[0].id])
        let id = try #require(session.saveAnimationPreset(named: "Fade Up"))
        #expect(session.extras.presets.map(\.name) == ["Fade Up"])
        session.selectLayers([layers[1].id])
        session.goTo(MediaTime(seconds: 3))
        session.perform(.applyAnimationPreset, argument: id.uuidString)
        let target = try #require(session.composition?.layer(layers[1].id))
        #expect(target.transform.opacity.keyframes.map(\.time) == [MediaTime(seconds: 3), MediaTime(seconds: 4)])
        #expect(target.effects.map(\.typeID) == ["channel.invert"] && session.undoName == "Apply Animation Preset")
        // Presets persist in the settings store.
        #expect(SessionExtras.loadPresets(from: session.extras.presetStore).map(\.name) == ["Fade Up"])
    }
}

@MainActor
@Suite struct ProjectAndTimeCommands {
    @Test func compositionsSettingsDuplicatesAndTabs() throws {
        let session = try makeSession()
        let first = try #require(session.activeCompositionID)
        var settings = session.defaultCompositionSettings
        #expect(settings.name == "Comp 2" && settings.size == PixelSize(width: 400, height: 200))
        settings.size = PixelSize(width: 2, height: 2)
        #expect(settings.problem == "The size must be between 4 and 30,000 pixels." && session.newComposition(settings) == nil)
        settings.size = .hd1080
        let second = try #require(session.newComposition(settings))
        #expect(session.activeCompositionID == second && session.extras.openCompositionIDs == [first, second])
        var changed = CompositionSettings(try #require(session.composition))
        changed.frameRate = .fps24
        changed.duration = MediaTime(seconds: 2)
        session.applyCompositionSettings(changed, to: second)
        #expect(session.composition?.frameRate == .fps24 && session.composition?.workArea.end == MediaTime(seconds: 2))
        #expect(session.undoName == "Composition Settings")
        let copy = try #require(session.duplicateComposition(second))
        #expect(session.project.composition(copy)?.name == "Comp 3")
        session.closeCompositionTab(second)
        #expect(session.activeCompositionID == first && session.extras.openCompositionIDs == [first])
    }

    @Test func nestedCompositionsLeaveABreadcrumb() throws {
        let session = try makeSession(layers: 1)
        let outer = try #require(session.activeCompositionID)
        session.selectAllLayers()
        let inner = try #require(session.precompose(name: "Inner", movingAllAttributes: true))
        session.selectAllLayers()
        session.perform(.openLayerSource)
        #expect(session.activeCompositionID == inner && session.extras.trail == [outer])
        session.returnToComposition(outer)
        #expect(session.activeCompositionID == outer && session.extras.trail.isEmpty)
    }

    @Test func foldersRenameMoveAndDeleteWithAWarning() throws {
        let session = try makeSession(layers: 0)
        let compositionID = try #require(session.activeCompositionID)
        let folder = session.newFolder(named: "Shots")
        let inner = session.newFolder(named: "Inner", in: folder)
        session.moveItems([compositionID], into: inner)
        #expect(session.project.composition(compositionID)?.folderID == inner && session.undoName == "Move to Folder")
        session.moveItems([folder], into: inner)
        #expect(session.project.folders.first { $0.id == folder }?.parentID == nil) // never into itself
        session.renameItem(folder, to: "  Plates ")
        #expect(session.itemName(folder) == "Plates" && session.undoName == "Rename")
        // A composition used by a layer.
        let host = try #require(session.newComposition(CompositionSettings(name: "Host", size: .hd1080, frameRate: .fps30, duration: MediaTime(seconds: 2))))
        session.addItemsAsLayers([compositionID])
        #expect(session.usageCount(of: compositionID) == 1 && session.usageCount(of: folder) == 1)
        #expect(session.deleteWarning(for: [folder]) == "“Plates” is used by 1 layer, which will be deleted too.")
        session.deleteItems([folder])
        #expect(session.project.composition(compositionID) == nil && session.project.folders.isEmpty)
        #expect(session.project.composition(host)?.layers.isEmpty == true && session.undoName == "Delete")
        session.undo()
        #expect(session.project.composition(compositionID) != nil && session.project.composition(host)?.layers.count == 1)
    }

    @Test func workAreaAndTrim() throws {
        let session = try makeSession(layers: 1)
        session.goTo(MediaTime(seconds: 1))
        session.perform(.setWorkAreaStart)
        session.goTo(MediaTime(seconds: 3))
        session.perform(.setWorkAreaEnd)
        let rate = try #require(session.composition?.frameRate)
        #expect(session.composition?.workArea == TimeRange(start: MediaTime(seconds: 1), end: MediaTime(seconds: 3) + rate.frameDuration))
        #expect(session.undoName == "Set Work Area End")
        session.perform(.trimCompToWorkArea)
        let comp = try #require(session.composition)
        #expect(comp.duration == MediaTime(seconds: 2) + rate.frameDuration && comp.workArea.start == .zero)
        #expect(comp.layers[0].inPoint == .zero && comp.layers[0].startTime == MediaTime(seconds: -1))
        #expect(session.problem(for: .trimCompToWorkArea) == "The work area already covers the whole composition.")
    }

    @Test func goToTimeAndSteps() throws {
        let session = try makeSession()
        #expect(session.time(fromTimecode: "0:00:02:15") == MediaTime(seconds: 2.5))
        #expect(session.time(fromTimecode: "2:15") == MediaTime(seconds: 2.5))
        #expect(session.time(fromTimecode: "45") == MediaTime(seconds: 1.5))
        #expect(session.time(fromTimecode: "nonsense") == nil)
        session.goTo(MediaTime(seconds: 99))
        #expect(session.currentTime == MediaTime(seconds: 4) - FrameRate.fps30.frameDuration)
        session.perform(.goToStart)
        session.perform(.forwardTenFrames)
        session.perform(.previousFrame)
        #expect(session.currentTime == FrameRate.fps30.time(ofFrame: 9))
        session.perform(.backTenFrames)
        #expect(session.currentTime == .zero)
    }

    @Test func playbackChoicesMirrorTheEngine() throws {
        let session = try makeSession(layers: 1)
        session.perform(.toggleLoop)
        #expect(!session.preview.loops && !session.extras.loops && !session.isChecked(.toggleLoop))
        session.perform(.toggleMute)
        #expect(session.preview.isMuted && session.isChecked(.toggleMute))
        session.perform(.previewResolution, argument: "half")
        #expect(session.preview.resolution == .half && session.isChecked(.previewResolution, argument: "half"))
        session.perform(.playPreview)
        #expect(session.preview.isPlaying && session.dynamicTitle(for: .playPreview) == "Stop")
        session.perform(.playPreview)
        #expect(!session.preview.isPlaying)
    }

    @Test func toolsAndQCycling() throws {
        let session = try makeSession()
        session.perform(.selectTool, argument: "rectangle")
        #expect(session.tool == .rectangle)
        session.perform(.selectTool, argument: "rectangle")
        #expect(session.tool == .roundedRectangle && session.isChecked(.selectTool, argument: "rectangle"))
        session.perform(.selectTool, argument: "text")
        #expect(session.tool == .text)
    }

    @Test func importFoldersKeepsTheirStructure() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "phasma-import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let nested = directory.appending(path: "Plates/Day 1")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        _ = try DemoMedia.still(in: nested, size: PixelSize(width: 64, height: 36))
        try Data("not media".utf8).write(to: directory.appending(path: "Plates/readme.txt"))
        let session = try makeSession()
        let assets = await session.importItems([directory.appending(path: "Plates")])
        #expect(assets.count == 1 && session.project.folders.map(\.name).sorted() == ["Day 1", "Plates"])
        let day = try #require(session.project.folders.first { $0.name == "Day 1" })
        #expect(assets[0].folderID == day.id && session.undoName == "Import")
        let none = await session.importItems([directory.appending(path: "Plates/readme.txt")])
        #expect(none.isEmpty && session.statusMessage == "Nothing there can be imported.")
    }
}
