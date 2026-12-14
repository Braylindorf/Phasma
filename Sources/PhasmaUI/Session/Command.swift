// OWNER: Shell workstream (W8). Every command the menus, the keyboard, the toolbar and the panels can run,
// with its menu title and After Effects' shortcut. One list drives the menu bar, the shortcuts reference,
// validation (`EditorSession.problem(for:)`: whether it can run now and, if not, why in one sentence)
// and headless execution (`EditorSession.perform`). The menu item for a command sends the selector
// `<rawValue>:` up the responder chain (`PhasmaCommands`), so the timeline (W9) or the viewer (W10) can
// take any command while focused by implementing that selector; the workspace answers the rest.
import AppKit
import PhasmaCore
import PhasmaEngine

public enum Command: String, CaseIterable, Sendable {
    // App and Help
    case showAbout, showSettings, showShortcuts
    // File
    case newProject, openProject, saveProject, saveProjectAs, incrementAndSave, revertProject
    case importFile, importMultiple, importImageSequence, newFolder, newCompFromSelection, exportLottie
    case replaceFootage, relinkFootage, interpretFootage, revealInFinder
    case importSVGAsShapes, createProxy, attachProxy, toggleUseProxies, detachProxy
    // Edit. Cut, Copy, Paste, Delete and Select All are AppKit's standard actions, so text fields take
    // them while editing; Undo and Redo have their own (SwiftUI's hosting views answer `undo:` with their
    // own undo manager) and hand a text field being edited its own undo.
    case undoEdit, redoEdit, cut, copy, paste, delete, selectAll
    case pasteAttributes, duplicate, splitLayer, deselectAll, invertSelection, purgeMemory
    // Composition
    case newComposition, compositionSettings, addToRenderQueue, addToComposition, trimCompToWorkArea
    case setWorkAreaStart, setWorkAreaEnd, addMarker, removeMarkers, saveFrameAs, takeSnapshot, showSnapshot
    case playPreview, cacheAndPlay, toggleLoop, toggleMute, toggleCacheBeforePlayback, togglePreviewRange
    case goToTime, nextFrame, previousFrame, forwardTenFrames, backTenFrames
    case goToStart, goToEnd, goToWorkAreaStart, goToWorkAreaEnd
    // Layer
    case newSolid, newText, newShapeLayer, newNull, newAdjustmentLayer, newCamera, layerSettings
    case openLayerSource, revealLayerSource, renameLayer
    case newMask, newEllipseMask, invertMask, lockMask, deleteMask, maskMode
    case layerSwitch, unlockAllLayers
    case resetTransform, centerAnchorPoint, fitToComp, fitToCompWidth, fitToCompHeight, flipHorizontal, flipVertical
    case toggleTimeRemap, reverseLayer, timeStretch, freezeFrame, moveInPoint, moveOutPoint, trimInPoint, trimOutPoint
    case blendMode, nextBlendMode, previousBlendMode, trackMatte, setParent
    case bringToFront, bringForward, sendBackward, sendToBack, precompose
    case createTextOnPath, removeTextFromPath
    case label, selectLabelGroup, selectNextLayer, selectPreviousLayer
    // Effect
    case showEffectControls, applyLastEffect, removeAllEffects, applyEffect
    // Animation
    case saveAnimationPreset, applyAnimationPreset, addKeyframe, toggleStopwatch, toggleHoldKeyframe
    case keyframeInterpolation, keyframeVelocity, easyEase, easyEaseIn, easyEaseOut, linearKeyframes
    case sequenceLayers, timeReverseKeyframes, convertExpressionToKeyframes, trackMotion
    case addExpression, toggleExpression, removeExpression, resetProperty, separateDimensions
    case addSequenceSelector, addWigglySelector, addTextOutline, removeTextOutline, convertSequenceTiming
    case revealPosition, revealScale, revealRotation, revealOpacity, revealAnchorPoint, revealAnimated, revealModified
    case revealEffects, revealMasks, revealAudioLevels, revealMaskFeather, previousKeyframe, nextKeyframe
    // View
    case zoomIn, zoomOut, zoomToFit, zoomTo100, previewResolution
    case toggleSafeMargins, toggleGrid, toggleRuleOfThirds, toggleTransparencyGrid, toggleSnapping, toggleLayerControls
    case toggleCenterCross, toggleRulers, toggleGuides, lockGuides, clearGuides, togglePaths
    case toggleGraphEditor, toggleSwitchesModes, zoomTimeIn, zoomTimeOut, toggleTimeFit
    case selectTool
    // Window
    case workspace, resetWorkspace, showPanel, maximizePanel, showTracker

    /// The action every menu item for this command sends.
    public var selector: Selector { NSSelectorFromString(rawValue + ":") }

    private static let bySelector: [Selector: Command] = Dictionary(uniqueKeysWithValues: allCases.map { ($0.selector, $0) })

    /// The command a menu item or control action names.
    public init?(selector: Selector?) {
        guard let selector, let command = Self.bySelector[selector] else { return nil }
        self = command
    }

    /// True for commands that take an argument (the menu item's `representedObject`, a string).
    public var takesArgument: Bool {
        [.maskMode, .layerSwitch, .blendMode, .trackMatte, .setParent, .label, .selectLabelGroup, .applyEffect, .applyAnimationPreset,
         .previewResolution, .selectTool, .workspace, .showPanel].contains(self)
    }

    /// The reveal commands, whose ⇧ variant ("add") adds to what the timeline already shows.
    public var isReveal: Bool {
        [.revealPosition, .revealScale, .revealRotation, .revealOpacity, .revealAnchorPoint, .revealAnimated, .revealModified,
         .revealEffects, .revealMasks, .revealAudioLevels, .revealMaskFeather].contains(self)
    }
}

// MARK: - Titles and shortcuts

public struct Shortcut: Hashable, Sendable {
    public var key: String
    public var modifiers: NSEvent.ModifierFlags

    public init(_ key: String, _ modifiers: NSEvent.ModifierFlags = [.command]) {
        self.key = key
        self.modifiers = modifiers
    }

    public static func plain(_ key: String) -> Shortcut { Shortcut(key, []) }

    static func function(_ scalar: Int) -> String { String(Character(UnicodeScalar(UInt32(scalar))!)) }
    static let left = function(NSLeftArrowFunctionKey), right = function(NSRightArrowFunctionKey)
    static let up = function(NSUpArrowFunctionKey), down = function(NSDownArrowFunctionKey)
    static let home = function(NSHomeFunctionKey), end = function(NSEndFunctionKey)
    static let f3 = function(NSF3FunctionKey), f4 = function(NSF4FunctionKey), f5 = function(NSF5FunctionKey), f9 = function(NSF9FunctionKey)
    static let backspace = function(8)

    public func hash(into hasher: inout Hasher) {
        hasher.combine(key)
        hasher.combine(modifiers.rawValue)
    }

    /// How the shortcut reads in the reference ("⇧⌘D", "F9", "Space").
    public var display: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) || (key.count == 1 && key.uppercased() == key && key.lowercased() != key) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        let names: [String: String] = [Self.left: "←", Self.right: "→", Self.up: "↑", Self.down: "↓", Self.home: "Home", Self.end: "End",
                                       Self.f3: "F3", Self.f4: "F4", Self.f5: "F5", Self.f9: "F9", Self.backspace: "⌫", " ": "Space", "}": "]", "{": "[",
                                       "+": "=", "_": "-", "?": "/", ":": ";"]
        if ["}", "{", "+", "_", "?", ":"].contains(key) { text = text.replacingOccurrences(of: "⌘", with: "") + "⇧" + (modifiers.contains(.command) ? "⌘" : "") }
        return text + (names[key] ?? key.uppercased())
    }
}

extension Command {
    /// The menu title (dynamic titles — "Undo Add Keyframe" — are set when the menu opens).
    public var title: String {
        switch self {
        case .showAbout: "About Phasma"
        case .showSettings: "Settings…"
        case .showShortcuts: "Keyboard Shortcuts"
        case .newProject: "New Project"
        case .openProject: "Open Project…"
        case .saveProject: "Save"
        case .saveProjectAs: "Save As…"
        case .incrementAndSave: "Increment and Save"
        case .revertProject: "Revert"
        case .importFile: "Import File…"
        case .importMultiple: "Import Multiple Files…"
        case .importImageSequence: "Import Image Sequence…"
        case .newFolder: "New Folder"
        case .newCompFromSelection: "New Comp from Selection"
        case .exportLottie: "Lottie Animation…"
        case .replaceFootage: "Replace Footage…"
        case .relinkFootage: "Relink Missing Footage…"
        case .interpretFootage: "Interpret Footage…"
        case .revealInFinder: "Reveal in Finder"
        case .importSVGAsShapes: "SVG As Shape Layers…"
        case .createProxy: "Create Proxy"
        case .attachProxy: "Attach Proxy…"
        case .toggleUseProxies: "Use Proxies"
        case .detachProxy: "Detach Proxy"
        case .createTextOnPath: "Create Text on Path"
        case .removeTextFromPath: "Remove Text from Path"
        case .trackMotion: "Track Motion"
        case .showTracker: "Tracker"
        case .undoEdit: "Undo"
        case .redoEdit: "Redo"
        case .cut: "Cut"
        case .copy: "Copy"
        case .paste: "Paste"
        case .delete: "Clear"
        case .selectAll: "Select All"
        case .pasteAttributes: "Paste Attributes…"
        case .duplicate: "Duplicate"
        case .splitLayer: "Split Layer"
        case .deselectAll: "Deselect All"
        case .invertSelection: "Invert Selection"
        case .purgeMemory: "Purge All Memory"
        case .newComposition: "New Composition…"
        case .compositionSettings: "Composition Settings…"
        case .addToRenderQueue: "Add to Render Queue"
        case .addToComposition: "Add Footage to Comp"
        case .trimCompToWorkArea: "Trim Comp to Work Area"
        case .setWorkAreaStart: "Set Work Area Start"
        case .setWorkAreaEnd: "Set Work Area End"
        case .addMarker: "Add Marker"
        case .removeMarkers: "Delete All Markers"
        case .saveFrameAs: "Save Frame As…"
        case .takeSnapshot: "Take Snapshot"
        case .showSnapshot: "Show Snapshot"
        case .playPreview: "Play/Stop"
        case .cacheAndPlay: "Cache and Play"
        case .toggleLoop: "Loop"
        case .toggleMute: "Mute Audio"
        case .toggleCacheBeforePlayback: "Cache Before Playback"
        case .togglePreviewRange: "Preview Entire Composition"
        case .goToTime: "Go to Time…"
        case .nextFrame: "Next Frame"
        case .previousFrame: "Previous Frame"
        case .forwardTenFrames: "Forward 10 Frames"
        case .backTenFrames: "Back 10 Frames"
        case .goToStart: "Go to Start"
        case .goToEnd: "Go to End"
        case .goToWorkAreaStart: "Go to Work Area Start"
        case .goToWorkAreaEnd: "Go to Work Area End"
        case .newSolid: "Solid…"
        case .newText: "Text"
        case .newShapeLayer: "Shape Layer"
        case .newNull: "Null Object"
        case .newAdjustmentLayer: "Adjustment Layer"
        case .newCamera: "Camera"
        case .layerSettings: "Layer Settings…"
        case .openLayerSource: "Open Layer Source"
        case .revealLayerSource: "Reveal Layer Source in Project"
        case .renameLayer: "Rename…"
        case .newMask: "New Mask"
        case .newEllipseMask: "New Ellipse Mask"
        case .invertMask: "Inverted"
        case .lockMask: "Locked"
        case .deleteMask: "Remove Mask"
        case .maskMode: "Mode"
        case .layerSwitch: "Switch"
        case .unlockAllLayers: "Unlock All Layers"
        case .resetTransform: "Reset"
        case .centerAnchorPoint: "Center Anchor Point in Layer Content"
        case .fitToComp: "Fit to Comp"
        case .fitToCompWidth: "Fit to Comp Width"
        case .fitToCompHeight: "Fit to Comp Height"
        case .flipHorizontal: "Flip Horizontal"
        case .flipVertical: "Flip Vertical"
        case .toggleTimeRemap: "Enable Time Remapping"
        case .reverseLayer: "Time-Reverse Layer"
        case .timeStretch: "Time Stretch…"
        case .freezeFrame: "Freeze Frame"
        case .moveInPoint: "Move In Point to Playhead"
        case .moveOutPoint: "Move Out Point to Playhead"
        case .trimInPoint: "Trim In Point to Playhead"
        case .trimOutPoint: "Trim Out Point to Playhead"
        case .blendMode: "Blending Mode"
        case .nextBlendMode: "Next Blending Mode"
        case .previousBlendMode: "Previous Blending Mode"
        case .trackMatte: "Track Matte"
        case .setParent: "Parent"
        case .bringToFront: "Bring Layer to Front"
        case .bringForward: "Bring Layer Forward"
        case .sendBackward: "Send Layer Backward"
        case .sendToBack: "Send Layer to Back"
        case .precompose: "Pre-compose…"
        case .label: "Label"
        case .selectLabelGroup: "Select Label Group"
        case .selectNextLayer: "Select Next Layer"
        case .selectPreviousLayer: "Select Previous Layer"
        case .showEffectControls: "Effect Controls"
        case .applyLastEffect: "Apply Last Effect"
        case .removeAllEffects: "Remove All"
        case .applyEffect: "Apply Effect"
        case .saveAnimationPreset: "Save Animation Preset…"
        case .applyAnimationPreset: "Apply Animation Preset"
        case .addKeyframe: "Add Keyframe"
        case .toggleStopwatch: "Toggle Stopwatch"
        case .toggleHoldKeyframe: "Toggle Hold Keyframe"
        case .keyframeInterpolation: "Keyframe Interpolation…"
        case .keyframeVelocity: "Keyframe Velocity…"
        case .easyEase: "Easy Ease"
        case .easyEaseIn: "Easy Ease In"
        case .easyEaseOut: "Easy Ease Out"
        case .linearKeyframes: "Linear"
        case .sequenceLayers: "Sequence Layers…"
        case .timeReverseKeyframes: "Time-Reverse Keyframes"
        case .convertExpressionToKeyframes: "Convert Expression to Keyframes"
        case .addExpression: "Add Expression…"
        case .toggleExpression: "Enable Expression"
        case .removeExpression: "Remove Expression"
        case .resetProperty: "Reset Property"
        case .separateDimensions: "Separate Dimensions"
        case .addSequenceSelector: "Add Sequence Selector"
        case .addWigglySelector: "Add Wiggly Selector"
        case .addTextOutline: "Add Outline"
        case .removeTextOutline: "Remove Outline"
        case .convertSequenceTiming: "Convert Timing to Progress Keys"
        case .revealPosition: "Position"
        case .revealScale: "Scale"
        case .revealRotation: "Rotation"
        case .revealOpacity: "Opacity"
        case .revealAnchorPoint: "Anchor Point"
        case .revealAnimated: "Properties with Keyframes"
        case .revealModified: "Modified Properties"
        case .revealEffects: "Effects"
        case .revealMasks: "Mask Paths (MM: All Mask Properties)"
        case .revealAudioLevels: "Audio Levels"
        case .revealMaskFeather: "Mask Feather"
        case .previousKeyframe: "Previous Keyframe"
        case .nextKeyframe: "Next Keyframe"
        case .zoomIn: "Zoom In"
        case .zoomOut: "Zoom Out"
        case .zoomToFit: "Fit"
        case .zoomTo100: "Actual Size"
        case .previewResolution: "Resolution"
        case .toggleSafeMargins: "Title/Action Safe"
        case .toggleGrid: "Grid"
        case .toggleCenterCross: "Center Cross"
        case .toggleRulers: "Rulers"
        case .toggleGuides: "Guides"
        case .lockGuides: "Lock Guides"
        case .clearGuides: "Clear Guides"
        case .togglePaths: "Mask and Shape Paths"
        case .toggleGraphEditor: "Graph Editor"
        case .toggleSwitchesModes: "Switches / Modes"
        case .zoomTimeIn: "Zoom In Time"
        case .zoomTimeOut: "Zoom Out Time"
        case .toggleTimeFit: "Fit Time / Frame Level"
        case .toggleRuleOfThirds: "Rule of Thirds"
        case .toggleTransparencyGrid: "Transparency Grid"
        case .toggleSnapping: "Snapping"
        case .toggleLayerControls: "Show Layer Controls"
        case .selectTool: "Tool"
        case .workspace: "Workspace"
        case .resetWorkspace: "Reset Workspace to Default Layout"
        case .showPanel: "Panel"
        case .maximizePanel: "Maximize Panel Under Pointer"
        }
    }

    /// After Effects' shortcut where it doesn't fight macOS. A shifted symbol is written as the
    /// shifted character ("}" for ⇧]), a shifted letter as the capital.
    public var shortcut: Shortcut? {
        switch self {
        case .showSettings: Shortcut(",")
        case .newProject: Shortcut("n", [.command, .option])
        case .openProject: Shortcut("o")
        case .saveProject: Shortcut("s")
        case .saveProjectAs: Shortcut("S")
        case .incrementAndSave: Shortcut("S", [.command, .option])
        case .importFile: Shortcut("i")
        case .importMultiple: Shortcut("i", [.command, .option])
        case .newFolder: Shortcut("N", [.command, .option])
        case .replaceFootage: Shortcut("h")
        case .interpretFootage: Shortcut("g", [.command, .option])
        case .revealInFinder: Shortcut("R", [.command, .option])
        case .undoEdit: Shortcut("z")
        case .redoEdit: Shortcut("Z")
        case .cut: Shortcut("x")
        case .copy: Shortcut("c")
        case .paste: Shortcut("v")
        case .delete: Shortcut(Shortcut.backspace, [])
        case .selectAll: Shortcut("a")
        case .pasteAttributes: Shortcut("v", [.command, .option])
        case .duplicate: Shortcut("d")
        case .splitLayer: Shortcut("D")
        case .deselectAll: Shortcut("A")
        case .newComposition: Shortcut("n")
        case .compositionSettings: Shortcut("k")
        case .addToRenderQueue: Shortcut("m")
        case .addToComposition: Shortcut("/")
        case .trimCompToWorkArea: Shortcut("X")
        case .setWorkAreaStart: .plain("b")
        case .setWorkAreaEnd: .plain("n")
        case .addMarker: .plain("*")
        case .saveFrameAs: Shortcut("s", [.command, .option])
        case .takeSnapshot: Shortcut(Shortcut.f5, [.shift])
        case .showSnapshot: Shortcut(Shortcut.f5, [])
        case .playPreview: .plain(" ")
        case .cacheAndPlay: Shortcut(" ", [.shift])
        case .goToTime: Shortcut("J", [.option])
        case .nextFrame: Shortcut(Shortcut.right)
        case .previousFrame: Shortcut(Shortcut.left)
        case .forwardTenFrames: Shortcut(Shortcut.right, [.command, .shift])
        case .backTenFrames: Shortcut(Shortcut.left, [.command, .shift])
        case .goToStart: Shortcut(Shortcut.home, [])
        case .goToEnd: Shortcut(Shortcut.end, [])
        case .goToWorkAreaStart: Shortcut(Shortcut.home, [.shift])
        case .goToWorkAreaEnd: Shortcut(Shortcut.end, [.shift])
        case .newSolid: Shortcut("y")
        case .newText: Shortcut("T", [.command, .option])
        case .newNull: Shortcut("Y", [.command, .option])
        case .newAdjustmentLayer: Shortcut("y", [.command, .option])
        case .newCamera: Shortcut("C", [.command, .option])
        case .layerSettings: Shortcut("Y")
        case .newMask: Shortcut("N")
        case .invertMask: Shortcut("I")
        case .unlockAllLayers: Shortcut("L")
        case .centerAnchorPoint: Shortcut(Shortcut.home, [.command, .option])
        case .fitToComp: Shortcut("f", [.command, .option])
        case .fitToCompWidth: Shortcut("H", [.command, .option])
        case .fitToCompHeight: Shortcut("G", [.command, .option])
        case .toggleTimeRemap: Shortcut("t", [.command, .option])
        case .reverseLayer: Shortcut("r", [.command, .option])
        case .moveInPoint: .plain("[")
        case .moveOutPoint: .plain("]")
        case .trimInPoint: Shortcut("[", [.option])
        case .trimOutPoint: Shortcut("]", [.option])
        case .nextBlendMode: .plain("+")
        case .previousBlendMode: .plain("_")
        case .bringToFront: Shortcut("}")
        case .bringForward: Shortcut("]")
        case .sendBackward: Shortcut("[")
        case .sendToBack: Shortcut("{")
        case .precompose: Shortcut("C")
        case .selectNextLayer: Shortcut(Shortcut.down)
        case .selectPreviousLayer: Shortcut(Shortcut.up)
        case .showEffectControls: Shortcut(Shortcut.f3, [])
        case .applyLastEffect: Shortcut("E", [.command, .option])
        case .removeAllEffects: Shortcut("E")
        case .toggleHoldKeyframe: Shortcut("h", [.command, .option])
        case .keyframeInterpolation: Shortcut("k", [.command, .option])
        case .keyframeVelocity: Shortcut("K")
        case .easyEase: Shortcut(Shortcut.f9, [])
        case .easyEaseIn: Shortcut(Shortcut.f9, [.shift])
        case .easyEaseOut: Shortcut(Shortcut.f9, [.shift, .command])
        case .addExpression: Shortcut("+", [.option])
        case .revealPosition: .plain("p")
        case .revealScale: .plain("s")
        case .revealRotation: .plain("r")
        case .revealOpacity: .plain("t")
        case .revealAnchorPoint: .plain("a")
        case .revealAnimated: .plain("u")
        case .revealEffects: .plain("e")
        case .revealMasks: .plain("m")
        case .revealAudioLevels: .plain("l")
        case .revealMaskFeather: .plain("f")
        case .previousKeyframe: .plain("j")
        case .nextKeyframe: .plain("k")
        case .zoomIn: .plain(".")
        case .zoomOut: .plain(",")
        case .zoomToFit: .plain("?")
        case .zoomTo100: .plain("/")
        case .toggleSafeMargins: .plain("'")
        case .toggleGrid: Shortcut("'")
        case .toggleSnapping: Shortcut(";", [.command, .option])
        case .toggleLayerControls: Shortcut("H")
        case .toggleRulers: Shortcut("r")
        case .toggleGuides: Shortcut(";")
        case .lockGuides: Shortcut(":", [.command, .option])
        case .toggleGraphEditor: Shortcut(Shortcut.f3, [.shift])
        case .toggleSwitchesModes: Shortcut(Shortcut.f4, [])
        case .zoomTimeIn: .plain("=")
        case .zoomTimeOut: .plain("-")
        case .toggleTimeFit: .plain(";")
        case .maximizePanel: .plain("`")
        default: nil
        }
    }
}
