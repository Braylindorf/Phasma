// OWNER: Shell workstream (W8). Generated from `Command` (one line per case): the selector each command's
// menu item sends, as an @objc protocol other panels can implement to take a command while focused
// (`#selector(PhasmaCommands.splitLayer(_:))`), and the workspace's method for each. Regenerate when
// `Command` changes; `MenuTests` fails if one is missing.
import AppKit

@MainActor @objc public protocol PhasmaCommands {
    @objc optional func showAbout(_ sender: Any?)
    @objc optional func showSettings(_ sender: Any?)
    @objc optional func showShortcuts(_ sender: Any?)
    @objc optional func importSVGAsShapes(_ sender: Any?)
    @objc optional func createProxy(_ sender: Any?)
    @objc optional func attachProxy(_ sender: Any?)
    @objc optional func toggleUseProxies(_ sender: Any?)
    @objc optional func detachProxy(_ sender: Any?)
    @objc optional func createTextOnPath(_ sender: Any?)
    @objc optional func removeTextFromPath(_ sender: Any?)
    @objc optional func trackMotion(_ sender: Any?)
    @objc optional func showTracker(_ sender: Any?)
    @objc optional func newProject(_ sender: Any?)
    @objc optional func openProject(_ sender: Any?)
    @objc optional func saveProject(_ sender: Any?)
    @objc optional func saveProjectAs(_ sender: Any?)
    @objc optional func incrementAndSave(_ sender: Any?)
    @objc optional func revertProject(_ sender: Any?)
    @objc optional func importFile(_ sender: Any?)
    @objc optional func importMultiple(_ sender: Any?)
    @objc optional func importImageSequence(_ sender: Any?)
    @objc optional func newFolder(_ sender: Any?)
    @objc optional func newCompFromSelection(_ sender: Any?)
    @objc optional func exportLottie(_ sender: Any?)
    @objc optional func replaceFootage(_ sender: Any?)
    @objc optional func relinkFootage(_ sender: Any?)
    @objc optional func interpretFootage(_ sender: Any?)
    @objc optional func revealInFinder(_ sender: Any?)
    @objc optional func undoEdit(_ sender: Any?)
    @objc optional func redoEdit(_ sender: Any?)
    @objc optional func cut(_ sender: Any?)
    @objc optional func copy(_ sender: Any?)
    @objc optional func paste(_ sender: Any?)
    @objc optional func delete(_ sender: Any?)
    @objc optional func pasteAttributes(_ sender: Any?)
    @objc optional func duplicate(_ sender: Any?)
    @objc optional func splitLayer(_ sender: Any?)
    @objc optional func deselectAll(_ sender: Any?)
    @objc optional func invertSelection(_ sender: Any?)
    @objc optional func purgeMemory(_ sender: Any?)
    @objc optional func newComposition(_ sender: Any?)
    @objc optional func compositionSettings(_ sender: Any?)
    @objc optional func addToRenderQueue(_ sender: Any?)
    @objc optional func addToComposition(_ sender: Any?)
    @objc optional func trimCompToWorkArea(_ sender: Any?)
    @objc optional func setWorkAreaStart(_ sender: Any?)
    @objc optional func setWorkAreaEnd(_ sender: Any?)
    @objc optional func addMarker(_ sender: Any?)
    @objc optional func removeMarkers(_ sender: Any?)
    @objc optional func saveFrameAs(_ sender: Any?)
    @objc optional func takeSnapshot(_ sender: Any?)
    @objc optional func showSnapshot(_ sender: Any?)
    @objc optional func playPreview(_ sender: Any?)
    @objc optional func cacheAndPlay(_ sender: Any?)
    @objc optional func toggleLoop(_ sender: Any?)
    @objc optional func toggleMute(_ sender: Any?)
    @objc optional func toggleCacheBeforePlayback(_ sender: Any?)
    @objc optional func togglePreviewRange(_ sender: Any?)
    @objc optional func goToTime(_ sender: Any?)
    @objc optional func nextFrame(_ sender: Any?)
    @objc optional func previousFrame(_ sender: Any?)
    @objc optional func forwardTenFrames(_ sender: Any?)
    @objc optional func backTenFrames(_ sender: Any?)
    @objc optional func goToStart(_ sender: Any?)
    @objc optional func goToEnd(_ sender: Any?)
    @objc optional func goToWorkAreaStart(_ sender: Any?)
    @objc optional func goToWorkAreaEnd(_ sender: Any?)
    @objc optional func newSolid(_ sender: Any?)
    @objc optional func newText(_ sender: Any?)
    @objc optional func newShapeLayer(_ sender: Any?)
    @objc optional func newNull(_ sender: Any?)
    @objc optional func newAdjustmentLayer(_ sender: Any?)
    @objc optional func newCamera(_ sender: Any?)
    @objc optional func layerSettings(_ sender: Any?)
    @objc optional func openLayerSource(_ sender: Any?)
    @objc optional func revealLayerSource(_ sender: Any?)
    @objc optional func renameLayer(_ sender: Any?)
    @objc optional func newMask(_ sender: Any?)
    @objc optional func newEllipseMask(_ sender: Any?)
    @objc optional func invertMask(_ sender: Any?)
    @objc optional func lockMask(_ sender: Any?)
    @objc optional func deleteMask(_ sender: Any?)
    @objc optional func maskMode(_ sender: Any?)
    @objc optional func layerSwitch(_ sender: Any?)
    @objc optional func unlockAllLayers(_ sender: Any?)
    @objc optional func resetTransform(_ sender: Any?)
    @objc optional func centerAnchorPoint(_ sender: Any?)
    @objc optional func fitToComp(_ sender: Any?)
    @objc optional func fitToCompWidth(_ sender: Any?)
    @objc optional func fitToCompHeight(_ sender: Any?)
    @objc optional func flipHorizontal(_ sender: Any?)
    @objc optional func flipVertical(_ sender: Any?)
    @objc optional func toggleTimeRemap(_ sender: Any?)
    @objc optional func reverseLayer(_ sender: Any?)
    @objc optional func timeStretch(_ sender: Any?)
    @objc optional func freezeFrame(_ sender: Any?)
    @objc optional func moveInPoint(_ sender: Any?)
    @objc optional func moveOutPoint(_ sender: Any?)
    @objc optional func trimInPoint(_ sender: Any?)
    @objc optional func trimOutPoint(_ sender: Any?)
    @objc optional func blendMode(_ sender: Any?)
    @objc optional func nextBlendMode(_ sender: Any?)
    @objc optional func previousBlendMode(_ sender: Any?)
    @objc optional func trackMatte(_ sender: Any?)
    @objc optional func setParent(_ sender: Any?)
    @objc optional func bringToFront(_ sender: Any?)
    @objc optional func bringForward(_ sender: Any?)
    @objc optional func sendBackward(_ sender: Any?)
    @objc optional func sendToBack(_ sender: Any?)
    @objc optional func precompose(_ sender: Any?)
    @objc optional func label(_ sender: Any?)
    @objc optional func selectLabelGroup(_ sender: Any?)
    @objc optional func selectNextLayer(_ sender: Any?)
    @objc optional func selectPreviousLayer(_ sender: Any?)
    @objc optional func showEffectControls(_ sender: Any?)
    @objc optional func applyLastEffect(_ sender: Any?)
    @objc optional func removeAllEffects(_ sender: Any?)
    @objc optional func applyEffect(_ sender: Any?)
    @objc optional func saveAnimationPreset(_ sender: Any?)
    @objc optional func applyAnimationPreset(_ sender: Any?)
    @objc optional func addKeyframe(_ sender: Any?)
    @objc optional func toggleStopwatch(_ sender: Any?)
    @objc optional func toggleHoldKeyframe(_ sender: Any?)
    @objc optional func keyframeInterpolation(_ sender: Any?)
    @objc optional func keyframeVelocity(_ sender: Any?)
    @objc optional func easyEase(_ sender: Any?)
    @objc optional func easyEaseIn(_ sender: Any?)
    @objc optional func easyEaseOut(_ sender: Any?)
    @objc optional func linearKeyframes(_ sender: Any?)
    @objc optional func sequenceLayers(_ sender: Any?)
    @objc optional func timeReverseKeyframes(_ sender: Any?)
    @objc optional func convertExpressionToKeyframes(_ sender: Any?)
    @objc optional func addExpression(_ sender: Any?)
    @objc optional func toggleExpression(_ sender: Any?)
    @objc optional func removeExpression(_ sender: Any?)
    @objc optional func resetProperty(_ sender: Any?)
    @objc optional func separateDimensions(_ sender: Any?)
    @objc optional func addSequenceSelector(_ sender: Any?)
    @objc optional func addWigglySelector(_ sender: Any?)
    @objc optional func addTextOutline(_ sender: Any?)
    @objc optional func removeTextOutline(_ sender: Any?)
    @objc optional func convertSequenceTiming(_ sender: Any?)
    @objc optional func revealPosition(_ sender: Any?)
    @objc optional func revealScale(_ sender: Any?)
    @objc optional func revealRotation(_ sender: Any?)
    @objc optional func revealOpacity(_ sender: Any?)
    @objc optional func revealAnchorPoint(_ sender: Any?)
    @objc optional func revealAnimated(_ sender: Any?)
    @objc optional func revealModified(_ sender: Any?)
    @objc optional func revealEffects(_ sender: Any?)
    @objc optional func revealMasks(_ sender: Any?)
    @objc optional func revealAudioLevels(_ sender: Any?)
    @objc optional func revealMaskFeather(_ sender: Any?)
    @objc optional func previousKeyframe(_ sender: Any?)
    @objc optional func nextKeyframe(_ sender: Any?)
    @objc optional func zoomIn(_ sender: Any?)
    @objc optional func zoomOut(_ sender: Any?)
    @objc optional func zoomToFit(_ sender: Any?)
    @objc optional func zoomTo100(_ sender: Any?)
    @objc optional func previewResolution(_ sender: Any?)
    @objc optional func toggleSafeMargins(_ sender: Any?)
    @objc optional func toggleGrid(_ sender: Any?)
    @objc optional func toggleRuleOfThirds(_ sender: Any?)
    @objc optional func toggleTransparencyGrid(_ sender: Any?)
    @objc optional func toggleSnapping(_ sender: Any?)
    @objc optional func toggleLayerControls(_ sender: Any?)
    @objc optional func toggleCenterCross(_ sender: Any?)
    @objc optional func toggleRulers(_ sender: Any?)
    @objc optional func toggleGuides(_ sender: Any?)
    @objc optional func lockGuides(_ sender: Any?)
    @objc optional func clearGuides(_ sender: Any?)
    @objc optional func togglePaths(_ sender: Any?)
    @objc optional func toggleGraphEditor(_ sender: Any?)
    @objc optional func toggleSwitchesModes(_ sender: Any?)
    @objc optional func zoomTimeIn(_ sender: Any?)
    @objc optional func zoomTimeOut(_ sender: Any?)
    @objc optional func toggleTimeFit(_ sender: Any?)
    @objc optional func selectTool(_ sender: Any?)
    @objc optional func workspace(_ sender: Any?)
    @objc optional func resetWorkspace(_ sender: Any?)
    @objc optional func showPanel(_ sender: Any?)
    @objc optional func maximizePanel(_ sender: Any?)
}

extension WorkspaceActions: PhasmaCommands {
    @objc public func showAbout(_ sender: Any?) { run(.showAbout, sender) }
    @objc public func showSettings(_ sender: Any?) { run(.showSettings, sender) }
    @objc public func showShortcuts(_ sender: Any?) { run(.showShortcuts, sender) }
    @objc public func newProject(_ sender: Any?) { run(.newProject, sender) }
    @objc public func openProject(_ sender: Any?) { run(.openProject, sender) }
    @objc public func saveProject(_ sender: Any?) { run(.saveProject, sender) }
    @objc public func saveProjectAs(_ sender: Any?) { run(.saveProjectAs, sender) }
    @objc public func incrementAndSave(_ sender: Any?) { run(.incrementAndSave, sender) }
    @objc public func revertProject(_ sender: Any?) { run(.revertProject, sender) }
    @objc public func importFile(_ sender: Any?) { run(.importFile, sender) }
    @objc public func importMultiple(_ sender: Any?) { run(.importMultiple, sender) }
    @objc public func importImageSequence(_ sender: Any?) { run(.importImageSequence, sender) }
    @objc public func newFolder(_ sender: Any?) { run(.newFolder, sender) }
    @objc public func newCompFromSelection(_ sender: Any?) { run(.newCompFromSelection, sender) }
    @objc public func exportLottie(_ sender: Any?) { run(.exportLottie, sender) }
    @objc public func replaceFootage(_ sender: Any?) { run(.replaceFootage, sender) }
    @objc public func relinkFootage(_ sender: Any?) { run(.relinkFootage, sender) }
    @objc public func interpretFootage(_ sender: Any?) { run(.interpretFootage, sender) }
    @objc public func revealInFinder(_ sender: Any?) { run(.revealInFinder, sender) }
    @objc public func undoEdit(_ sender: Any?) { run(.undoEdit, sender) }
    @objc public func redoEdit(_ sender: Any?) { run(.redoEdit, sender) }
    @objc public func cut(_ sender: Any?) { run(.cut, sender) }
    @objc public func copy(_ sender: Any?) { run(.copy, sender) }
    @objc public func paste(_ sender: Any?) { run(.paste, sender) }
    @objc public func delete(_ sender: Any?) { run(.delete, sender) }
    @objc public override func selectAll(_ sender: Any?) { run(.selectAll, sender) }
    @objc public func pasteAttributes(_ sender: Any?) { run(.pasteAttributes, sender) }
    @objc public func duplicate(_ sender: Any?) { run(.duplicate, sender) }
    @objc public func splitLayer(_ sender: Any?) { run(.splitLayer, sender) }
    @objc public func deselectAll(_ sender: Any?) { run(.deselectAll, sender) }
    @objc public func invertSelection(_ sender: Any?) { run(.invertSelection, sender) }
    @objc public func purgeMemory(_ sender: Any?) { run(.purgeMemory, sender) }
    @objc public func newComposition(_ sender: Any?) { run(.newComposition, sender) }
    @objc public func compositionSettings(_ sender: Any?) { run(.compositionSettings, sender) }
    @objc public func addToRenderQueue(_ sender: Any?) { run(.addToRenderQueue, sender) }
    @objc public func addToComposition(_ sender: Any?) { run(.addToComposition, sender) }
    @objc public func trimCompToWorkArea(_ sender: Any?) { run(.trimCompToWorkArea, sender) }
    @objc public func setWorkAreaStart(_ sender: Any?) { run(.setWorkAreaStart, sender) }
    @objc public func setWorkAreaEnd(_ sender: Any?) { run(.setWorkAreaEnd, sender) }
    @objc public func addMarker(_ sender: Any?) { run(.addMarker, sender) }
    @objc public func removeMarkers(_ sender: Any?) { run(.removeMarkers, sender) }
    @objc public func saveFrameAs(_ sender: Any?) { run(.saveFrameAs, sender) }
    @objc public func takeSnapshot(_ sender: Any?) { run(.takeSnapshot, sender) }
    @objc public func showSnapshot(_ sender: Any?) { run(.showSnapshot, sender) }
    @objc public func playPreview(_ sender: Any?) { run(.playPreview, sender) }
    @objc public func cacheAndPlay(_ sender: Any?) { run(.cacheAndPlay, sender) }
    @objc public func toggleLoop(_ sender: Any?) { run(.toggleLoop, sender) }
    @objc public func toggleMute(_ sender: Any?) { run(.toggleMute, sender) }
    @objc public func toggleCacheBeforePlayback(_ sender: Any?) { run(.toggleCacheBeforePlayback, sender) }
    @objc public func togglePreviewRange(_ sender: Any?) { run(.togglePreviewRange, sender) }
    @objc public func goToTime(_ sender: Any?) { run(.goToTime, sender) }
    @objc public func nextFrame(_ sender: Any?) { run(.nextFrame, sender) }
    @objc public func previousFrame(_ sender: Any?) { run(.previousFrame, sender) }
    @objc public func forwardTenFrames(_ sender: Any?) { run(.forwardTenFrames, sender) }
    @objc public func backTenFrames(_ sender: Any?) { run(.backTenFrames, sender) }
    @objc public func goToStart(_ sender: Any?) { run(.goToStart, sender) }
    @objc public func goToEnd(_ sender: Any?) { run(.goToEnd, sender) }
    @objc public func goToWorkAreaStart(_ sender: Any?) { run(.goToWorkAreaStart, sender) }
    @objc public func goToWorkAreaEnd(_ sender: Any?) { run(.goToWorkAreaEnd, sender) }
    @objc public func newSolid(_ sender: Any?) { run(.newSolid, sender) }
    @objc public func newText(_ sender: Any?) { run(.newText, sender) }
    @objc public func newShapeLayer(_ sender: Any?) { run(.newShapeLayer, sender) }
    @objc public func newNull(_ sender: Any?) { run(.newNull, sender) }
    @objc public func newAdjustmentLayer(_ sender: Any?) { run(.newAdjustmentLayer, sender) }
    @objc public func newCamera(_ sender: Any?) { run(.newCamera, sender) }
    @objc public func layerSettings(_ sender: Any?) { run(.layerSettings, sender) }
    @objc public func openLayerSource(_ sender: Any?) { run(.openLayerSource, sender) }
    @objc public func revealLayerSource(_ sender: Any?) { run(.revealLayerSource, sender) }
    @objc public func renameLayer(_ sender: Any?) { run(.renameLayer, sender) }
    @objc public func newMask(_ sender: Any?) { run(.newMask, sender) }
    @objc public func newEllipseMask(_ sender: Any?) { run(.newEllipseMask, sender) }
    @objc public func invertMask(_ sender: Any?) { run(.invertMask, sender) }
    @objc public func lockMask(_ sender: Any?) { run(.lockMask, sender) }
    @objc public func deleteMask(_ sender: Any?) { run(.deleteMask, sender) }
    @objc public func maskMode(_ sender: Any?) { run(.maskMode, sender) }
    @objc public func layerSwitch(_ sender: Any?) { run(.layerSwitch, sender) }
    @objc public func unlockAllLayers(_ sender: Any?) { run(.unlockAllLayers, sender) }
    @objc public func resetTransform(_ sender: Any?) { run(.resetTransform, sender) }
    @objc public func centerAnchorPoint(_ sender: Any?) { run(.centerAnchorPoint, sender) }
    @objc public func fitToComp(_ sender: Any?) { run(.fitToComp, sender) }
    @objc public func fitToCompWidth(_ sender: Any?) { run(.fitToCompWidth, sender) }
    @objc public func fitToCompHeight(_ sender: Any?) { run(.fitToCompHeight, sender) }
    @objc public func flipHorizontal(_ sender: Any?) { run(.flipHorizontal, sender) }
    @objc public func flipVertical(_ sender: Any?) { run(.flipVertical, sender) }
    @objc public func toggleTimeRemap(_ sender: Any?) { run(.toggleTimeRemap, sender) }
    @objc public func reverseLayer(_ sender: Any?) { run(.reverseLayer, sender) }
    @objc public func timeStretch(_ sender: Any?) { run(.timeStretch, sender) }
    @objc public func freezeFrame(_ sender: Any?) { run(.freezeFrame, sender) }
    @objc public func moveInPoint(_ sender: Any?) { run(.moveInPoint, sender) }
    @objc public func moveOutPoint(_ sender: Any?) { run(.moveOutPoint, sender) }
    @objc public func trimInPoint(_ sender: Any?) { run(.trimInPoint, sender) }
    @objc public func trimOutPoint(_ sender: Any?) { run(.trimOutPoint, sender) }
    @objc public func blendMode(_ sender: Any?) { run(.blendMode, sender) }
    @objc public func nextBlendMode(_ sender: Any?) { run(.nextBlendMode, sender) }
    @objc public func previousBlendMode(_ sender: Any?) { run(.previousBlendMode, sender) }
    @objc public func trackMatte(_ sender: Any?) { run(.trackMatte, sender) }
    @objc public func setParent(_ sender: Any?) { run(.setParent, sender) }
    @objc public func bringToFront(_ sender: Any?) { run(.bringToFront, sender) }
    @objc public func bringForward(_ sender: Any?) { run(.bringForward, sender) }
    @objc public func sendBackward(_ sender: Any?) { run(.sendBackward, sender) }
    @objc public func sendToBack(_ sender: Any?) { run(.sendToBack, sender) }
    @objc public func precompose(_ sender: Any?) { run(.precompose, sender) }
    @objc public func label(_ sender: Any?) { run(.label, sender) }
    @objc public func selectLabelGroup(_ sender: Any?) { run(.selectLabelGroup, sender) }
    @objc public func selectNextLayer(_ sender: Any?) { run(.selectNextLayer, sender) }
    @objc public func selectPreviousLayer(_ sender: Any?) { run(.selectPreviousLayer, sender) }
    @objc public func showEffectControls(_ sender: Any?) { run(.showEffectControls, sender) }
    @objc public func applyLastEffect(_ sender: Any?) { run(.applyLastEffect, sender) }
    @objc public func removeAllEffects(_ sender: Any?) { run(.removeAllEffects, sender) }
    @objc public func applyEffect(_ sender: Any?) { run(.applyEffect, sender) }
    @objc public func saveAnimationPreset(_ sender: Any?) { run(.saveAnimationPreset, sender) }
    @objc public func applyAnimationPreset(_ sender: Any?) { run(.applyAnimationPreset, sender) }
    @objc public func addKeyframe(_ sender: Any?) { run(.addKeyframe, sender) }
    @objc public func toggleStopwatch(_ sender: Any?) { run(.toggleStopwatch, sender) }
    @objc public func toggleHoldKeyframe(_ sender: Any?) { run(.toggleHoldKeyframe, sender) }
    @objc public func keyframeInterpolation(_ sender: Any?) { run(.keyframeInterpolation, sender) }
    @objc public func keyframeVelocity(_ sender: Any?) { run(.keyframeVelocity, sender) }
    @objc public func easyEase(_ sender: Any?) { run(.easyEase, sender) }
    @objc public func easyEaseIn(_ sender: Any?) { run(.easyEaseIn, sender) }
    @objc public func easyEaseOut(_ sender: Any?) { run(.easyEaseOut, sender) }
    @objc public func linearKeyframes(_ sender: Any?) { run(.linearKeyframes, sender) }
    @objc public func sequenceLayers(_ sender: Any?) { run(.sequenceLayers, sender) }
    @objc public func timeReverseKeyframes(_ sender: Any?) { run(.timeReverseKeyframes, sender) }
    @objc public func convertExpressionToKeyframes(_ sender: Any?) { run(.convertExpressionToKeyframes, sender) }
    @objc public func addExpression(_ sender: Any?) { run(.addExpression, sender) }
    @objc public func toggleExpression(_ sender: Any?) { run(.toggleExpression, sender) }
    @objc public func removeExpression(_ sender: Any?) { run(.removeExpression, sender) }
    @objc public func resetProperty(_ sender: Any?) { run(.resetProperty, sender) }
    @objc public func separateDimensions(_ sender: Any?) { run(.separateDimensions, sender) }
    @objc public func addSequenceSelector(_ sender: Any?) { run(.addSequenceSelector, sender) }
    @objc public func addWigglySelector(_ sender: Any?) { run(.addWigglySelector, sender) }
    @objc public func addTextOutline(_ sender: Any?) { run(.addTextOutline, sender) }
    @objc public func removeTextOutline(_ sender: Any?) { run(.removeTextOutline, sender) }
    @objc public func convertSequenceTiming(_ sender: Any?) { run(.convertSequenceTiming, sender) }
    @objc public func revealPosition(_ sender: Any?) { run(.revealPosition, sender) }
    @objc public func revealScale(_ sender: Any?) { run(.revealScale, sender) }
    @objc public func revealRotation(_ sender: Any?) { run(.revealRotation, sender) }
    @objc public func revealOpacity(_ sender: Any?) { run(.revealOpacity, sender) }
    @objc public func revealAnchorPoint(_ sender: Any?) { run(.revealAnchorPoint, sender) }
    @objc public func revealAnimated(_ sender: Any?) { run(.revealAnimated, sender) }
    @objc public func revealModified(_ sender: Any?) { run(.revealModified, sender) }
    @objc public func revealEffects(_ sender: Any?) { run(.revealEffects, sender) }
    @objc public func revealMasks(_ sender: Any?) { run(.revealMasks, sender) }
    @objc public func revealAudioLevels(_ sender: Any?) { run(.revealAudioLevels, sender) }
    @objc public func revealMaskFeather(_ sender: Any?) { run(.revealMaskFeather, sender) }
    @objc public func previousKeyframe(_ sender: Any?) { run(.previousKeyframe, sender) }
    @objc public func nextKeyframe(_ sender: Any?) { run(.nextKeyframe, sender) }
    @objc public func zoomIn(_ sender: Any?) { run(.zoomIn, sender) }
    @objc public func zoomOut(_ sender: Any?) { run(.zoomOut, sender) }
    @objc public func zoomToFit(_ sender: Any?) { run(.zoomToFit, sender) }
    @objc public func zoomTo100(_ sender: Any?) { run(.zoomTo100, sender) }
    @objc public func previewResolution(_ sender: Any?) { run(.previewResolution, sender) }
    @objc public func toggleSafeMargins(_ sender: Any?) { run(.toggleSafeMargins, sender) }
    @objc public func toggleGrid(_ sender: Any?) { run(.toggleGrid, sender) }
    @objc public func toggleRuleOfThirds(_ sender: Any?) { run(.toggleRuleOfThirds, sender) }
    @objc public func toggleTransparencyGrid(_ sender: Any?) { run(.toggleTransparencyGrid, sender) }
    @objc public func toggleSnapping(_ sender: Any?) { run(.toggleSnapping, sender) }
    @objc public func toggleLayerControls(_ sender: Any?) { run(.toggleLayerControls, sender) }
    @objc public func toggleCenterCross(_ sender: Any?) { run(.toggleCenterCross, sender) }
    @objc public func toggleRulers(_ sender: Any?) { run(.toggleRulers, sender) }
    @objc public func toggleGuides(_ sender: Any?) { run(.toggleGuides, sender) }
    @objc public func lockGuides(_ sender: Any?) { run(.lockGuides, sender) }
    @objc public func clearGuides(_ sender: Any?) { run(.clearGuides, sender) }
    @objc public func togglePaths(_ sender: Any?) { run(.togglePaths, sender) }
    @objc public func toggleGraphEditor(_ sender: Any?) { run(.toggleGraphEditor, sender) }
    @objc public func toggleSwitchesModes(_ sender: Any?) { run(.toggleSwitchesModes, sender) }
    @objc public func zoomTimeIn(_ sender: Any?) { run(.zoomTimeIn, sender) }
    @objc public func zoomTimeOut(_ sender: Any?) { run(.zoomTimeOut, sender) }
    @objc public func toggleTimeFit(_ sender: Any?) { run(.toggleTimeFit, sender) }
    @objc public func selectTool(_ sender: Any?) { run(.selectTool, sender) }
    @objc public func workspace(_ sender: Any?) { run(.workspace, sender) }
    @objc public func resetWorkspace(_ sender: Any?) { run(.resetWorkspace, sender) }
    @objc public func showPanel(_ sender: Any?) { run(.showPanel, sender) }
    @objc public func maximizePanel(_ sender: Any?) { run(.maximizePanel, sender) }
    @objc public func importSVGAsShapes(_ sender: Any?) { run(.importSVGAsShapes, sender) }
    @objc public func createProxy(_ sender: Any?) { run(.createProxy, sender) }
    @objc public func attachProxy(_ sender: Any?) { run(.attachProxy, sender) }
    @objc public func toggleUseProxies(_ sender: Any?) { run(.toggleUseProxies, sender) }
    @objc public func detachProxy(_ sender: Any?) { run(.detachProxy, sender) }
    @objc public func createTextOnPath(_ sender: Any?) { run(.createTextOnPath, sender) }
    @objc public func removeTextFromPath(_ sender: Any?) { run(.removeTextFromPath, sender) }
    @objc public func trackMotion(_ sender: Any?) { run(.trackMotion, sender) }
    @objc public func showTracker(_ sender: Any?) { run(.showTracker, sender) }
}
