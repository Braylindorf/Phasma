// OWNER: Shell workstream (W8). The menu bar, in After Effects' structure: Phasma, File, Edit,
// Composition, Layer, Effect (generated from `EffectCatalog` by category when opened), Animation, View,
// Window, Help. Every item has no target, so it travels the responder chain: a text field takes Cut,
// Copy, Paste, Select All and Undo while editing; the timeline or viewer take the commands they
// implement while focused; `WorkspaceActions` answers the rest, validating each item and saying why it
// can't run in its tooltip.
import AppKit
import PhasmaCore
import PhasmaEngine

@MainActor
public enum MainMenu {
    public static func build() -> NSMenu {
        let main = NSMenu()
        for menu in [appMenu(), fileMenu(), editMenu(), compositionMenu(), layerMenu(), effectMenu(), animationMenu(), viewMenu(), windowMenu(), helpMenu()] {
            main.addItem(submenu(menu))
        }
        return main
    }

    static func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    /// A command's item, with its title and shortcut (or `title` / `shortcut` given here).
    static func item(_ command: Command, _ title: String? = nil, argument: String? = nil, shortcut: Shortcut?? = nil) -> NSMenuItem {
        let key = shortcut ?? command.shortcut
        let item = NSMenuItem(title: title ?? command.title, action: command.selector, keyEquivalent: key?.key ?? "")
        item.keyEquivalentModifierMask = key?.modifiers ?? []
        item.representedObject = argument
        return item
    }

    static func plain(_ title: String, _ action: Selector, _ key: String = "", _ mods: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = key.isEmpty ? [] : mods
        return item
    }

    static func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        return menu
    }

    // MARK: Menus

    static func appMenu() -> NSMenu {
        let services = NSMenu(title: "Services")
        NSApp?.servicesMenu = services
        return menu("Phasma", [
            item(.showAbout),
            .separator(),
            item(.showSettings),
            .separator(),
            submenu(services),
            .separator(),
            // ⌘H is Replace Footage, as in After Effects; Hide moves to ⌃⌘H.
            plain("Hide Phasma", #selector(NSApplication.hide(_:)), "h", [.command, .control]),
            plain("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .control, .option]),
            plain("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            plain("Quit Phasma", #selector(NSApplication.terminate(_:)), "q"),
        ])
    }

    static func fileMenu() -> NSMenu {
        let recent = NSMenu(title: "Open Recent")
        recent.addItem(plain("Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:))))
        let importMenu = menu("Import", [item(.importFile, "File…"), item(.importMultiple, "Multiple Files…"),
                                         item(.importImageSequence, "Image Sequence…"), .separator(), item(.importSVGAsShapes)])
        let proxy = menu("Proxy", [item(.createProxy), item(.attachProxy), .separator(), item(.toggleUseProxies), .separator(), item(.detachProxy)])
        return menu("File", [
            menu("New", [item(.newProject, "New Project"), item(.newFolder, "New Folder")]).asItem(),
            item(.openProject),
            submenu(recent),
            .separator(),
            plain("Close", #selector(NSWindow.performClose(_:)), "w"),
            item(.saveProject),
            item(.saveProjectAs),
            item(.incrementAndSave),
            item(.revertProject),
            .separator(),
            submenu(importMenu),
            menu("Export", [item(.exportLottie)]).asItem(),
            .separator(),
            item(.newCompFromSelection),
            .separator(),
            item(.replaceFootage),
            item(.relinkFootage),
            item(.interpretFootage),
            submenu(proxy),
            item(.revealInFinder),
        ])
    }

    static func editMenu() -> NSMenu {
        menu("Edit", [
            item(.undoEdit), item(.redoEdit),
            .separator(),
            item(.cut), item(.copy), item(.paste), item(.pasteAttributes), item(.delete),
            .separator(),
            item(.duplicate), item(.splitLayer),
            .separator(),
            item(.selectAll), item(.deselectAll), item(.invertSelection),
            .separator(),
            menu("Purge", [item(.purgeMemory, "All Memory")]).asItem(),
        ])
    }

    static func compositionMenu() -> NSMenu {
        let preview = menu("Preview", [item(.playPreview), item(.cacheAndPlay), .separator(), item(.toggleLoop), item(.toggleMute),
                                       item(.toggleCacheBeforePlayback), item(.togglePreviewRange)])
        let goTo = menu("Go To", [item(.goToTime), .separator(), item(.nextFrame), item(.previousFrame), item(.forwardTenFrames), item(.backTenFrames),
                                  .separator(), item(.goToStart), item(.goToEnd), item(.goToWorkAreaStart), item(.goToWorkAreaEnd)])
        return menu("Composition", [
            item(.newComposition),
            item(.compositionSettings),
            .separator(),
            item(.addToRenderQueue),
            item(.addToComposition),
            .separator(),
            item(.setWorkAreaStart), item(.setWorkAreaEnd), item(.trimCompToWorkArea),
            .separator(),
            item(.addMarker), item(.removeMarkers),
            .separator(),
            menu("Save Frame As", [item(.saveFrameAs, "File…")]).asItem(),
            submenu(preview),
            submenu(goTo),
            .separator(),
            item(.takeSnapshot), item(.showSnapshot),
        ])
    }

    static func layerMenu() -> NSMenu {
        let new = menu("New", [item(.newText), item(.newSolid), item(.newCamera), item(.newNull), item(.newShapeLayer), item(.newAdjustmentLayer)])
        let maskModes = menu("Mode", MaskMode.allCases.map { item(.maskMode, $0.title, argument: $0.rawValue) })
        let mask = menu("Mask", [item(.newMask), item(.newEllipseMask), .separator(), submenu(maskModes), item(.invertMask), item(.lockMask),
                                 .separator(), item(.deleteMask)])
        let switchKeys: [LayerSwitch: Shortcut] = [.lock: Shortcut("l")]
        let switches = menu("Switches", LayerSwitch.allCases.map { which in
            item(.layerSwitch, which.title, argument: which.rawValue, shortcut: .some(switchKeys[which]))
        } + [.separator(), item(.unlockAllLayers)])
        let transform = menu("Transform", [item(.resetTransform), item(.centerAnchorPoint), .separator(), item(.fitToComp), item(.fitToCompWidth),
                                           item(.fitToCompHeight), .separator(), item(.flipHorizontal), item(.flipVertical)])
        let time = menu("Time", [item(.toggleTimeRemap), item(.reverseLayer), item(.timeStretch), item(.freezeFrame), .separator(),
                                 item(.moveInPoint), item(.moveOutPoint), item(.trimInPoint), item(.trimOutPoint)])
        let blend = menu("Blending Mode", BlendMode.allCases.enumerated().flatMap { index, mode -> [NSMenuItem] in
            let groupStart: Set<BlendMode> = [.darken, .add, .overlay, .difference, .hue, .stencilAlpha]
            return (groupStart.contains(mode) ? [NSMenuItem.separator()] : []) + [item(.blendMode, mode.displayName, argument: mode.rawValue)]
        } + [.separator(), item(.nextBlendMode), item(.previousBlendMode)])
        let matte = menu("Track Matte", MatteKind.allCases.map { item(.trackMatte, $0.title, argument: $0.rawValue) })
        let parent = NSMenu(title: "Parent")
        parent.delegate = ParentMenuFiller.shared
        let arrange = menu("Arrange", [item(.bringToFront), item(.bringForward), item(.sendBackward), item(.sendToBack)])
        let label = menu("Label", LabelColor.allCases.map { color in
            let entry = item(.label, color.rawValue.capitalized, argument: color.rawValue)
            entry.image = swatch(Theme.NS.label(color))
            return entry
        } + [.separator(), item(.selectLabelGroup)])
        return menu("Layer", [
            submenu(new),
            item(.layerSettings),
            item(.renameLayer),
            item(.openLayerSource),
            item(.revealLayerSource),
            .separator(),
            submenu(mask),
            menu("Text", [item(.createTextOnPath), item(.removeTextFromPath)]).asItem(),
            .separator(),
            submenu(switches),
            submenu(transform),
            submenu(time),
            .separator(),
            submenu(blend),
            submenu(matte),
            submenu(parent),
            .separator(),
            submenu(arrange),
            item(.selectNextLayer), item(.selectPreviousLayer),
            .separator(),
            item(.precompose),
            .separator(),
            submenu(label),
        ])
    }

    static func effectMenu() -> NSMenu {
        let menu = NSMenu(title: "Effect")
        menu.delegate = EffectMenuFiller.shared
        EffectMenuFiller.shared.fill(menu)
        return menu
    }

    static func animationMenu() -> NSMenu {
        let assistant = menu("Keyframe Assistant", [item(.easyEase), item(.easyEaseIn), item(.easyEaseOut), .separator(), item(.sequenceLayers),
                                                    item(.timeReverseKeyframes), item(.convertExpressionToKeyframes)])
        let interpolation = menu("Interpolation", [item(.linearKeyframes), item(.toggleHoldKeyframe), item(.keyframeInterpolation)])
        let reveal = menu("Reveal", revealItems([.revealAnchorPoint, .revealPosition, .revealScale, .revealRotation, .revealOpacity])
                          + [.separator()] + revealItems([.revealEffects, .revealMasks, .revealMaskFeather, .revealAudioLevels])
                          + [.separator()] + revealItems([.revealAnimated]) + [item(.revealModified)])
        let presets = NSMenu(title: "Apply Animation Preset")
        presets.delegate = PresetMenuFiller.shared
        let text = menu("Text", [item(.addSequenceSelector), item(.addWigglySelector), .separator(), item(.addTextOutline), item(.removeTextOutline),
                                 .separator(), item(.convertSequenceTiming)])
        return menu("Animation", [
            item(.saveAnimationPreset),
            submenu(presets),
            submenu(text),
            .separator(),
            item(.addKeyframe), item(.toggleStopwatch),
            submenu(interpolation),
            item(.keyframeVelocity),
            submenu(assistant),
            item(.trackMotion),
            .separator(),
            item(.addExpression), item(.toggleExpression), item(.removeExpression),
            .separator(),
            item(.resetProperty), item(.separateDimensions),
            submenu(reveal),
            .separator(),
            item(.previousKeyframe), item(.nextKeyframe),
        ])
    }

    /// Reveal items, each followed by its ⇧ alternate ("Add Position"), which adds to what the timeline
    /// already shows, as ⇧P does in After Effects.
    static func revealItems(_ commands: [Command]) -> [NSMenuItem] {
        commands.flatMap { command -> [NSMenuItem] in
            let primary = item(command)
            guard let key = command.shortcut, key.modifiers.isEmpty else { return [primary] }
            let adding = item(command, "Add \(command.title)", argument: "add", shortcut: .some(Shortcut(key.key, [.shift])))
            adding.isAlternate = true
            return [primary, adding]
        }
    }

    /// The toolbar's tools, with After Effects' keys (⌘T for the Type tool).
    public static let toolKeys: [(tool: Tool, title: String, shortcut: Shortcut, symbol: String)] = [
        (.selection, "Selection", .plain("v"), "cursorarrow"),
        (.hand, "Hand", .plain("h"), "hand.raised"),
        (.zoom, "Zoom", .plain("z"), "plus.magnifyingglass"),
        (.rotate, "Rotation", .plain("w"), "arrow.clockwise"),
        (.anchorPoint, "Pan Behind (Anchor Point)", .plain("y"), "scope"),
        (.rectangle, "Shape (Q cycles)", .plain("q"), "square"),
        (.pen, "Pen", .plain("g"), "pencil.tip"),
        (.text, "Type", Shortcut("t"), "textformat"),
    ]

    static func viewMenu() -> NSMenu {
        let resolution = menu("Resolution", PreviewResolution.allCases.map { item(.previewResolution, $0.title, argument: $0.rawValue, shortcut: .some($0.shortcut)) })
        let tools = menu("Tools", toolKeys.map { item(.selectTool, $0.title, argument: $0.tool.rawValue, shortcut: .some($0.shortcut)) })
        return menu("View", [
            item(.zoomIn), item(.zoomOut), item(.zoomToFit), item(.zoomTo100),
            .separator(),
            submenu(resolution),
            .separator(),
            item(.toggleSafeMargins), item(.toggleGrid), item(.toggleRuleOfThirds), item(.toggleCenterCross), item(.toggleTransparencyGrid),
            .separator(),
            item(.toggleRulers), item(.toggleGuides), item(.lockGuides), item(.clearGuides),
            .separator(),
            item(.toggleLayerControls), item(.togglePaths),
            item(.toggleSnapping),
            .separator(),
            plain("Show Playback Statistics", #selector(WorkspaceActions.togglePlaybackStatistics(_:))),
            .separator(),
            submenu(menu("Timeline", [item(.toggleGraphEditor), item(.toggleSwitchesModes), .separator(),
                                      item(.zoomTimeIn), item(.zoomTimeOut), item(.toggleTimeFit)])),
            .separator(),
            submenu(tools),
            .separator(),
            plain("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
    }

    static func windowMenu() -> NSMenu {
        let workspaces = menu("Workspace", WorkspacePreset.allCases.map { item(.workspace, $0.title, argument: $0.rawValue) }
                              + [.separator(), item(.resetWorkspace)])
        let panels = PanelKind.allCases.sorted { $0.title < $1.title }.map { panel in
            item(.showPanel, panel.title, argument: panel.rawValue, shortcut: .some(panel.shortcut))
        }
        let menu = menu("Window", [submenu(workspaces), .separator()] + panels + [
            item(.showTracker),
            .separator(),
            item(.maximizePanel),
            .separator(),
            // ⌘M is Add to Render Queue, so Minimize has no shortcut (After Effects' choice too).
            plain("Minimize", #selector(NSWindow.miniaturize(_:))),
            plain("Zoom", #selector(NSWindow.performZoom(_:))),
        ])
        return menu
    }

    static func helpMenu() -> NSMenu {
        let help = menu("Help", [item(.showShortcuts)])
        NSApp?.helpMenu = help
        return help
    }

    static func swatch(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            color.setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3).fill()
            return true
        }
    }

    // MARK: Shortcuts reference

    public struct ShortcutEntry: Hashable, Sendable {
        public var menu: String
        public var title: String
        public var shortcut: String
    }

    /// Every item with a shortcut, by menu path ("Layer ▸ Time").
    public static func shortcuts(in menu: NSMenu, path: String = "") -> [ShortcutEntry] {
        menu.items.flatMap { item -> [ShortcutEntry] in
            if let sub = item.submenu { return shortcuts(in: sub, path: path.isEmpty ? item.title : "\(path) ▸ \(item.title)") }
            guard !item.keyEquivalent.isEmpty else { return [] }
            return [ShortcutEntry(menu: path, title: item.title, shortcut: Shortcut(item.keyEquivalent, item.keyEquivalentModifierMask).display)]
        }
    }
}

extension NSMenu {
    func asItem() -> NSMenuItem { MainMenu.submenu(self) }
}

extension MaskMode {
    public var title: String {
        switch self {
        case .none: "None"
        case .add: "Add"
        case .subtract: "Subtract"
        case .intersect: "Intersect"
        case .lighten: "Lighten"
        case .darken: "Darken"
        case .difference: "Difference"
        }
    }
}

/// Effect ▸ the categories of `EffectCatalog`, rebuilt each time the menu opens (effects register at launch).
@MainActor
final class EffectMenuFiller: NSObject, NSMenuDelegate {
    static let shared = EffectMenuFiller()

    func menuNeedsUpdate(_ menu: NSMenu) { fill(menu) }

    func fill(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(MainMenu.item(.showEffectControls))
        let last = MainMenu.item(.applyLastEffect)
        menu.addItem(last)
        menu.addItem(MainMenu.item(.removeAllEffects))
        menu.addItem(.separator())
        // The same folders as Effects & Presets: text animations in their families, then the rest.
        for folder in EffectsBrowserTree.build(query: "", descriptors: EffectCatalog.all, presets: [], recent: [], pathLayerSelected: false)
        where folder.isFolder && folder.id != "folder:\(EffectsBrowserTree.presetsTitle)" && folder.id != "folder:\(EffectsBrowserTree.recentTitle)" {
            menu.addItem(MainMenu.submenu(Self.submenu(folder)))
        }
    }
}

extension EffectMenuFiller {
    static func submenu(_ folder: EffectsBrowserNode) -> NSMenu {
        let sub = NSMenu(title: folder.title)
        for child in folder.children ?? [] {
            if child.isFolder {
                sub.addItem(MainMenu.submenu(submenu(child)))
            } else if let id = child.effectID {
                sub.addItem(MainMenu.item(.applyEffect, child.title, argument: id, shortcut: .some(nil)))
            }
        }
        return sub
    }
}

/// Layer ▸ Parent: None and every other layer, filled when opened.
@MainActor
final class ParentMenuFiller: NSObject, NSMenuDelegate {
    static let shared = ParentMenuFiller()
    weak var session: EditorSession?

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(MainMenu.item(.setParent, "None", argument: nil))
        guard let composition = session?.composition else { return }
        menu.addItem(.separator())
        for (index, layer) in composition.layers.enumerated() {
            menu.addItem(MainMenu.item(.setParent, "\(index + 1). \(layer.name)", argument: layer.id.uuidString))
        }
    }
}

/// Animation ▸ Apply Animation Preset: the saved presets, filled when opened.
@MainActor
final class PresetMenuFiller: NSObject, NSMenuDelegate {
    static let shared = PresetMenuFiller()
    weak var session: EditorSession?

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let presets = session?.extras.presets ?? []
        if presets.isEmpty {
            let none = NSMenuItem(title: "No Saved Presets", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for preset in presets { menu.addItem(MainMenu.item(.applyAnimationPreset, preset.name, argument: preset.id.uuidString)) }
        menu.addItem(.separator())
        menu.addItem(MainMenu.item(.applyAnimationPreset, "Browse Presets…", argument: nil))
    }
}
