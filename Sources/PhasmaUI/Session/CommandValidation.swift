// OWNER: Shell workstream (W8). Whether each command can run now and, if not, why — one sentence, the
// same wherever the command is reached (menu, toolbar, panel button, key) — and running the commands
// that need nothing but the session. Commands that open a dialog or a file panel are run by the
// workspace (`WorkspaceActions`), which asks here first.
import AppKit
import PhasmaCore
import PhasmaEngine

extension EditorSession {
    /// Why `command` (with `argument`, a menu item's represented string) can't run now, or nil.
    public func problem(for command: Command, argument: String? = nil) -> String? {
        let noComp = composition == nil ? CommandReason.noComposition : nil
        switch command {
        case .showAbout, .showSettings, .showShortcuts, .newProject, .openProject, .importFile, .importMultiple, .importImageSequence,
             .newFolder, .newComposition, .purgeMemory, .workspace, .resetWorkspace, .showPanel, .maximizePanel, .selectTool,
             .toggleSnapping, .toggleCacheBeforePlayback, .togglePreviewRange, .toggleLoop, .toggleMute, .showEffectControls:
            return nil
        case .saveProject, .saveProjectAs:
            return nil
        case .incrementAndSave:
            return fileURL == nil ? "Save the project once first." : nil
        case .revertProject:
            if fileURL == nil { return "The project has never been saved." }
            return hasUnsavedChanges ? nil : "There are no changes since the last save."
        case .newCompFromSelection:
            return newCompositionFromSelectionProblem
        case .importSVGAsShapes: return importAsShapeLayersProblem
        case .createProxy: return createProxyProblem
        case .attachProxy: return attachProxyProblem
        case .detachProxy: return detachProxyProblem
        case .toggleUseProxies, .showTracker: return nil
        case .createTextOnPath: return textOnPathProblem
        case .removeTextFromPath: return removeTextFromPathProblem
        case .trackMotion: return trackMotionProblem
        case .replaceFootage, .interpretFootage:
            return selectedAssets.count == 1 ? (command == .interpretFootage && selectedAssets[0].info.video == nil ? "Sound files have no picture to interpret." : nil)
                : "Select one footage item in the Project panel first."
        case .relinkFootage:
            return project.assets.contains(where: isMissing) ? nil : "No footage is missing."
        case .revealInFinder:
            if !selectedAssets.isEmpty { return nil }
            return revealSourceProblem == nil && leadLayer?.source.assetID != nil ? nil : "Select footage in the Project panel or a footage layer first."
        case .undoEdit:
            return canUndo ? nil : "There is nothing to undo."
        case .redoEdit:
            return canRedo ? nil : "There is nothing to redo."
        case .cut:
            return copyProblem ?? deleteProblem
        case .copy:
            return copyProblem
        case .paste:
            return pasteProblem
        case .pasteAttributes:
            return pasteAttributesProblem
        case .delete:
            if !selectedItemIDs.isEmpty && selection.isEmpty { return nil }
            return deleteProblem
        case .duplicate:
            if !selectedItemIDs.isEmpty && selection.isEmpty { return nil }
            return selectedEffects.isEmpty && selectedMasks.isEmpty ? layerProblem : nil
        case .splitLayer:
            return splitProblem
        case .selectAll:
            return noComp ?? (composition?.layers.isEmpty == true ? CommandReason.emptyComposition : nil)
        case .deselectAll:
            return selection.isEmpty && selectedItemIDs.isEmpty ? "Nothing is selected." : nil
        case .invertSelection:
            return noComp ?? (composition?.layers.isEmpty == true ? CommandReason.emptyComposition : nil)
        case .compositionSettings, .addToRenderQueue, .setWorkAreaStart, .setWorkAreaEnd, .addMarker, .saveFrameAs, .takeSnapshot,
             .playPreview, .cacheAndPlay, .goToTime, .nextFrame, .previousFrame, .forwardTenFrames, .backTenFrames, .goToStart, .goToEnd,
             .goToWorkAreaStart, .goToWorkAreaEnd, .newSolid, .newText, .newShapeLayer, .newNull, .newAdjustmentLayer, .newCamera,
             .unlockAllLayers, .zoomIn, .zoomOut, .zoomToFit, .zoomTo100, .previewResolution, .toggleSafeMargins, .toggleGrid,
             .toggleRuleOfThirds, .toggleTransparencyGrid, .toggleLayerControls, .toggleCenterCross, .toggleRulers, .toggleGuides,
             .lockGuides, .togglePaths, .toggleGraphEditor, .toggleSwitchesModes, .zoomTimeIn, .zoomTimeOut, .toggleTimeFit, .exportLottie:
            if command == .addToRenderQueue, noComp != nil, !selectedCompositions.isEmpty { return nil }
            if command == .unlockAllLayers, noComp == nil, composition?.layers.contains(where: \.switches.isLocked) == false { return "No layer is locked." }
            return noComp
        case .removeMarkers:
            if let noComp { return noComp }
            if editableLayers.isEmpty { return composition?.markers.isEmpty == true ? "The composition has no markers." : nil }
            return editableLayers.allSatisfy { $0.markers.isEmpty } ? "The selected layers have no markers." : nil
        case .addToComposition:
            if let noComp { return noComp }
            return selectedAssets.isEmpty && selectedCompositions.isEmpty ? "Select footage or a composition in the Project panel first." : nil
        case .trimCompToWorkArea:
            return trimToWorkAreaProblem
        case .showSnapshot:
            return extras.snapshot == nil ? "Take a snapshot first (⇧F5)." : nil
        case .clearGuides:
            if let noComp { return noComp }
            return composition?.guides.isEmpty == true ? "There are no guides." : nil
        case .layerSettings, .renameLayer:
            if let problem = layerProblem { return problem }
            return selectedLayers.count == 1 ? nil : "Select one layer."
        case .openLayerSource:
            if let problem = layerProblem, problem != CommandReason.locked { return problem }
            return leadLayer?.source.compositionID == nil ? "Select a nested composition layer first." : nil
        case .revealLayerSource:
            return revealSourceProblem
        case .newMask, .newEllipseMask:
            return newMaskProblem
        case .invertMask, .lockMask, .deleteMask, .maskMode:
            return maskProblem
        case .layerSwitch:
            guard let which = argument.flatMap(LayerSwitch.init(rawValue:)) else { return layerProblem }
            return switchProblem(which)
        case .resetTransform, .centerAnchorPoint, .fitToComp, .fitToCompWidth, .fitToCompHeight, .flipHorizontal, .flipVertical,
             .moveInPoint, .moveOutPoint, .trimInPoint, .trimOutPoint, .blendMode, .nextBlendMode, .previousBlendMode, .label,
             .precompose, .applyLastEffect, .removeAllEffects, .applyAnimationPreset, .timeStretch, .reverseLayer:
            if let problem = layerProblem { return problem }
            switch command {
            case .applyLastEffect: return extras.recentEffectIDs.first.flatMap(EffectCatalog.descriptor(for:)) == nil ? "Apply an effect first." : nil
            case .removeAllEffects: return editableLayers.allSatisfy(\.effects.isEmpty) ? "The selected layers have no effects." : nil
            case .applyAnimationPreset:
                return argument.flatMap(UUID.init(uuidString:)).map { id in extras.presets.contains { $0.id == id } ? nil : "That preset is gone." }
                    ?? (extras.presets.isEmpty ? "Save an animation preset first." : nil)
            case .centerAnchorPoint, .fitToComp, .fitToCompWidth, .fitToCompHeight:
                return editableLayers.allSatisfy { $0.source.camera != nil } ? "Cameras have no content to fit." : nil
            default: return nil
            }
        case .toggleTimeRemap, .freezeFrame:
            return timeProblem
        case .trackMatte:
            return trackMatteProblem(argument.flatMap(MatteKind.init(rawValue:)) ?? .alpha)
        case .setParent:
            let parent = argument.flatMap(UUID.init(uuidString:))
            return parentProblem(parent)
        case .bringToFront: return arrangeProblem(.front)
        case .bringForward: return arrangeProblem(.forward)
        case .sendBackward: return arrangeProblem(.backward)
        case .sendToBack: return arrangeProblem(.back)
        case .selectLabelGroup:
            return argument == nil && selectedLayers.isEmpty ? CommandReason.noLayer : noComp
        case .selectNextLayer, .selectPreviousLayer:
            return noComp ?? (composition?.layers.isEmpty == true ? CommandReason.emptyComposition : nil)
        case .applyEffect:
            return applyEffectProblem(argument)
        case .saveAnimationPreset:
            if let problem = layerProblem, problem != CommandReason.locked { return problem }
            guard let lead = leadLayer else { return CommandReason.noLayer }
            return lead.animatedProperties().isEmpty && lead.effects.isEmpty && selectedPropertyAddresses.isEmpty && !lead.hasTextAnimation
                ? "“\(lead.name)” has no animation or effects to save." : nil
        case .addKeyframe, .toggleStopwatch, .resetProperty, .addExpression:
            return propertyProblem
        case .separateDimensions:
            return separateDimensionsProblem
        case .addSequenceSelector, .addWigglySelector: return addTextSelectorProblem
        case .addTextOutline: return addTextOutlineProblem
        case .removeTextOutline: return removeTextOutlineProblem
        case .convertSequenceTiming: return convertTimingProblem
        case .toggleExpression, .removeExpression:
            return expressionProblem
        case .convertExpressionToKeyframes:
            if let problem = propertyProblem { return problem }
            return selectedPropertyAddresses.contains { composition?.property($0.path, of: $0.layerID)?.hasExpression == true } ? nil
                : "The selected properties have no enabled expression."
        case .toggleHoldKeyframe, .keyframeInterpolation, .keyframeVelocity, .easyEase, .easyEaseIn, .easyEaseOut, .linearKeyframes:
            return keyframeProblem
        case .timeReverseKeyframes:
            if let problem = keyframeProblem { return problem }
            return selectedKeyframeLocators.count < 2 ? "Select two or more keyframes to reverse." : nil
        case .sequenceLayers:
            if let problem = layerProblem { return problem }
            return editableLayers.count < 2 ? "Select two or more layers to sequence." : nil
        case .revealPosition, .revealScale, .revealRotation, .revealOpacity, .revealAnchorPoint, .revealAnimated, .revealModified,
             .revealEffects, .revealMasks, .revealAudioLevels, .revealMaskFeather:
            return noComp ?? (composition?.layers.isEmpty == true ? CommandReason.emptyComposition : nil)
        case .previousKeyframe:
            return keyframeNavigationProblem(next: false)
        case .nextKeyframe:
            return keyframeNavigationProblem(next: true)
        }
    }

    /// Runs a command that needs nothing but the session. Returns false for commands that need the
    /// workspace (a dialog, a file panel, a panel) — those are `WorkspaceActions`' — and for commands
    /// that can't run now (see `problem(for:)`).
    @discardableResult
    public func perform(_ command: Command, argument: String? = nil) -> Bool {
        guard problem(for: command, argument: argument) == nil else { return false }
        switch command {
        case .undoEdit: undo()
        case .redoEdit: redo()
        case .cut: cutSelection()
        case .copy: copySelection()
        case .paste: paste()
        case .delete:
            if !selectedItemIDs.isEmpty && selection.isEmpty { deleteItems(selectedItemIDs) } else { deleteSelection() }
        case .selectAll: selectAllLayers()
        case .duplicate:
            if !selectedItemIDs.isEmpty && selection.isEmpty { duplicateItems(selectedItemIDs) } else { duplicateSelection() }
        case .splitLayer: splitLayers()
        case .deselectAll:
            deselectAll()
            selectedItemIDs = []
        case .invertSelection: invertLayerSelection()
        case .purgeMemory:
            preview.purgeCache()
            extras.readCacheSize()
            statusMessage = "Purged the preview cache."
        case .newFolder: newFolder()
        case .newCompFromSelection: newCompositionFromSelection()
        case .createProxy: createProxies()
        case .detachProxy: detachProxies()
        case .toggleUseProxies: setUsesProxies(!usesProxies)
        case .createTextOnPath: createTextOnPath()
        case .removeTextFromPath: removeTextFromPath()
        case .trackMotion: startTracking()
        case .addToComposition: addItemsAsLayers(selectedAssets.map(\.id) + selectedCompositions.map(\.id))
        case .trimCompToWorkArea: trimCompositionToWorkArea()
        case .setWorkAreaStart: setWorkAreaStart()
        case .setWorkAreaEnd: setWorkAreaEnd()
        case .addMarker: addMarker()
        case .removeMarkers: removeAllMarkers()
        case .showSnapshot: toggleShowSnapshot()
        case .playPreview: togglePlayback()
        case .cacheAndPlay: cacheAndPlay()
        case .toggleLoop: setLooping(!extras.loops)
        case .toggleMute: setMuted(!extras.isMuted)
        case .toggleCacheBeforePlayback: extras.cachesBeforePlayback.toggle()
        case .togglePreviewRange: extras.previewRange = extras.previewRange == .workArea ? .wholeComposition : .workArea
        case .nextFrame: step(frames: 1)
        case .previousFrame: step(frames: -1)
        case .forwardTenFrames: step(frames: 10)
        case .backTenFrames: step(frames: -10)
        case .goToStart: goToStart()
        case .goToEnd: goToEnd()
        case .goToWorkAreaStart: goToWorkAreaStart()
        case .goToWorkAreaEnd: goToWorkAreaEnd()
        case .newText: newTextLayer()
        case .newShapeLayer: newShapeLayer()
        case .newNull: newNullObject()
        case .newAdjustmentLayer: newAdjustmentLayer()
        case .newCamera: newCamera()
        case .openLayerSource: openSelectedLayerSource()
        case .revealLayerSource: revealLayerSourceInProject()
        case .newMask: newMask(.rectangle)
        case .newEllipseMask: newMask(.ellipse)
        case .invertMask: toggleMaskInverted()
        case .lockMask: toggleMaskLocked()
        case .deleteMask: removeSelectedMasks()
        case .maskMode:
            guard let mode = argument.flatMap(MaskMode.init(rawValue:)) else { return false }
            setMaskMode(mode)
        case .layerSwitch:
            guard let which = argument.flatMap(LayerSwitch.init(rawValue:)) else { return false }
            toggleSwitch(which)
        case .unlockAllLayers: unlockAllLayers()
        case .resetTransform: resetTransform()
        case .centerAnchorPoint: centerAnchorPoint()
        case .fitToComp: fitToComposition(.both)
        case .fitToCompWidth: fitToComposition(.width)
        case .fitToCompHeight: fitToComposition(.height)
        case .flipHorizontal: flip(horizontal: true)
        case .flipVertical: flip(horizontal: false)
        case .toggleTimeRemap: toggleTimeRemap()
        case .reverseLayer: reverseLayers()
        case .freezeFrame: freezeFrame()
        case .moveInPoint: moveEdge(toPlayhead: .in, trimming: false)
        case .moveOutPoint: moveEdge(toPlayhead: .out, trimming: false)
        case .trimInPoint: moveEdge(toPlayhead: .in, trimming: true)
        case .trimOutPoint: moveEdge(toPlayhead: .out, trimming: true)
        case .blendMode:
            guard let mode = argument.flatMap(BlendMode.init(rawValue:)) else { return false }
            setBlendMode(mode)
        case .nextBlendMode: cycleBlendMode(by: 1)
        case .previousBlendMode: cycleBlendMode(by: -1)
        case .trackMatte: setTrackMatte(argument.flatMap(MatteKind.init(rawValue:)) ?? .alpha)
        case .setParent: setParent(argument.flatMap(UUID.init(uuidString:)))
        case .bringToFront: arrange(.front)
        case .bringForward: arrange(.forward)
        case .sendBackward: arrange(.backward)
        case .sendToBack: arrange(.back)
        case .label:
            guard let label = argument.flatMap(LabelColor.init(rawValue:)) else { return false }
            setLabel(label)
        case .selectLabelGroup: selectLabelGroup(argument.flatMap(LabelColor.init(rawValue:)))
        case .selectNextLayer: selectAdjacentLayer(below: true)
        case .selectPreviousLayer: selectAdjacentLayer(below: false)
        case .applyLastEffect:
            guard let id = extras.recentEffectIDs.first else { return false }
            applyEffect(id)
        case .removeAllEffects: removeAllEffects()
        case .applyEffect:
            guard let argument else { return false }
            applyEffect(argument)
        case .applyAnimationPreset:
            guard let id = argument.flatMap(UUID.init(uuidString:)) else { return false }
            applyAnimationPreset(id)
        case .addKeyframe: addKeyframesToSelectedProperties()
        case .toggleStopwatch: toggleStopwatch()
        case .toggleHoldKeyframe: toggleHoldKeyframes()
        case .easyEase: applyEase(.easyEase)
        case .easyEaseIn: applyEase(.easyEaseIn)
        case .easyEaseOut: applyEase(.easyEaseOut)
        case .linearKeyframes: applyEase(.linear)
        case .timeReverseKeyframes: timeReverseSelectedKeyframes()
        case .convertExpressionToKeyframes: convertExpressionsToKeyframes()
        case .toggleExpression: toggleExpressionEnabled()
        case .removeExpression: setExpression(nil)
        case .separateDimensions: toggleSeparateDimensions()
        case .addSequenceSelector: return !addTextSelector(kind: TextSelectorKind.sequence).isEmpty
        case .addWigglySelector: return !addTextSelector(kind: TextSelectorKind.wiggly).isEmpty
        case .addTextOutline: addTextOutline()
        case .removeTextOutline: removeTextOutline()
        case .convertSequenceTiming: return convertSequenceTiming()
        case .resetProperty:
            for (layerID, addresses) in Dictionary(grouping: selectedPropertyAddresses, by: \.layerID) {
                for address in addresses { resetProperty(address.path, layers: [layerID]) }
            }
        case .revealPosition: reveal(.position, adding: argument == "add")
        case .revealScale: reveal(.scale, adding: argument == "add")
        case .revealRotation: reveal(.rotation, adding: argument == "add")
        case .revealOpacity: reveal(.opacity, adding: argument == "add")
        case .revealAnchorPoint: reveal(.anchorPoint, adding: argument == "add")
        case .revealAnimated: reveal(.animated, adding: argument == "add")
        case .revealModified: reveal(.modified, adding: argument == "add")
        case .revealEffects: reveal(.effects, adding: argument == "add")
        case .revealMasks: reveal(.maskPaths, adding: argument == "add")
        case .revealAudioLevels: reveal(.audioLevels, adding: argument == "add")
        case .revealMaskFeather: reveal(.maskFeather, adding: argument == "add")
        case .previousKeyframe: goToKeyframe(next: false)
        case .nextKeyframe: goToKeyframe(next: true)
        case .previewResolution:
            guard let resolution = argument.flatMap(PreviewResolution.init(rawValue:)) else { return false }
            setPreviewResolution(resolution)
        case .toggleSnapping: isSnappingEnabled.toggle()
        case .toggleSafeMargins: viewerState.showsSafeMargins.toggle()
        case .toggleGrid: viewerState.showsGrid.toggle()
        case .toggleCenterCross: viewerState.showsCenterCross.toggle()
        case .toggleRuleOfThirds: viewerState.showsRuleOfThirds.toggle()
        case .toggleTransparencyGrid: viewerState.showsTransparencyGrid.toggle()
        case .toggleLayerControls: viewerState.showsLayerControls.toggle()
        case .toggleRulers: viewerState.showsRulers.toggle()
        case .toggleGuides: viewerState.showsGuides.toggle()
        case .lockGuides: viewerState.locksGuides.toggle()
        case .togglePaths: viewerState.showsPaths.toggle()
        case .clearGuides: viewerState.clearGuides(in: activeCompositionID)
        case .selectTool:
            guard let tool = argument.flatMap(Tool.init(rawValue:)) else { return false }
            selectTool(tool)
        default:
            return false
        }
        return true
    }

    /// Q cycles the shape tools; the other keys pick their tool.
    public func selectTool(_ tool: Tool) {
        let shapes: [Tool] = [.rectangle, .roundedRectangle, .ellipse, .polygon, .star]
        if tool == .rectangle, let index = shapes.firstIndex(of: self.tool) {
            self.tool = shapes[(index + 1) % shapes.count]
        } else if self.tool != tool {
            self.tool = tool
        }
    }

    /// A check mark for the menu item of `command` with `argument`.
    public func isChecked(_ command: Command, argument: String? = nil) -> Bool {
        switch command {
        case .toggleLoop: extras.loops
        case .separateDimensions: selectedPositionsSeparated == true
        case .toggleUseProxies: usesProxies
        case .toggleMute: extras.isMuted
        case .toggleCacheBeforePlayback: extras.cachesBeforePlayback
        case .togglePreviewRange: extras.previewRange == .wholeComposition
        case .toggleSnapping: isSnappingEnabled
        case .toggleSafeMargins: viewerState.showsSafeMargins
        case .toggleGrid: viewerState.showsGrid
        case .toggleCenterCross: viewerState.showsCenterCross
        case .toggleRuleOfThirds: viewerState.showsRuleOfThirds
        case .toggleTransparencyGrid: viewerState.showsTransparencyGrid
        case .toggleLayerControls: viewerState.showsLayerControls
        case .toggleRulers: viewerState.showsRulers
        case .toggleGuides: viewerState.showsGuides
        case .lockGuides: viewerState.locksGuides
        case .togglePaths: viewerState.showsPaths
        case .showSnapshot: extras.isShowingSnapshot
        case .previewResolution: argument == extras.resolution.rawValue
        case .selectTool: argument == tool.rawValue || (argument == Tool.rectangle.rawValue && [.roundedRectangle, .ellipse, .polygon, .star].contains(tool))
        case .layerSwitch: argument.flatMap(LayerSwitch.init(rawValue:)).map(switchState) ?? false
        case .blendMode: !selectedLayers.isEmpty && selectedLayers.allSatisfy { $0.blendMode.rawValue == argument }
        case .label: !selectedLayers.isEmpty && selectedLayers.allSatisfy { $0.label.rawValue == argument }
        case .maskMode: !selectedMasks.isEmpty && selectedMasks.allSatisfy { $0.mask.mode.rawValue == argument }
        case .invertMask: !selectedMasks.isEmpty && selectedMasks.allSatisfy(\.mask.isInverted)
        case .lockMask: !selectedMasks.isEmpty && selectedMasks.allSatisfy(\.mask.isLocked)
        case .toggleTimeRemap: !editableLayers.isEmpty && editableLayers.allSatisfy(\.isTimeRemapEnabled)
        case .setParent:
            !selectedLayers.isEmpty && selectedLayers.allSatisfy { $0.parentID?.uuidString == argument || ($0.parentID == nil && argument == nil) }
        case .trackMatte:
            !selectedLayers.isEmpty && selectedLayers.allSatisfy { layer in
                let kind: MatteKind = switch (layer.matte?.channel, layer.matte?.isInverted) {
                case (nil, _): .none
                case (.alpha?, true?): .alphaInverted
                case (.alpha?, _): .alpha
                case (.luma?, true?): .lumaInverted
                case (.luma?, _): .luma
                }
                return kind.rawValue == argument
            }
        default: false
        }
    }

    /// The title a menu item shows now ("Undo Add Keyframe", "Disable Time Remapping").
    public func dynamicTitle(for command: Command) -> String? {
        switch command {
        case .undoEdit: undoName.map { "Undo \($0)" } ?? "Undo"
        case .redoEdit: redoName.map { "Redo \($0)" } ?? "Redo"
        case .toggleExpression:
            selectedPropertyAddresses.contains { composition?.property($0.path, of: $0.layerID)?.expression?.isEnabled == false } ? "Enable Expression" : "Disable Expression"
        case .playPreview: extras.isPlaying ? "Stop" : "Play"
        case .showSnapshot: extras.isShowingSnapshot ? "Hide Snapshot" : "Show Snapshot"
        default: nil
        }
    }
}
