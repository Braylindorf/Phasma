// OWNER: Shell workstream (W8). The window's arrangement: which panels sit in which group, which tab
// each group shows, the group sizes, collapsed and maximized groups, the workspace preset. Each preset's arrangement is remembered as the person leaves it. Observable,
// changing only when someone changes a view choice (never per frame). The viewer's view options live
// in `ViewerState` (one home, shared by the View menu, the viewer's footer and the viewer).
import AppKit
import Observation
import PhasmaCore
import PhasmaEngine

/// The panels of the main window.
public enum PanelKind: String, CaseIterable, Codable, Sendable {
    case project, effectControls, composition, timeline, effectsPresets, info, preview, character, paragraph, align, renderQueue

    public var title: String {
        switch self {
        case .project: "Project"
        case .effectControls: "Effect Controls"
        case .composition: "Composition"
        case .timeline: "Timeline"
        case .effectsPresets: "Effects & Presets"
        case .info: "Info"
        case .preview: "Preview"
        case .character: "Character"
        case .paragraph: "Paragraph"
        case .align: "Align"
        case .renderQueue: "Render Queue"
        }
    }

    /// The tab's title in a group too narrow for every whole title (menus keep `title`).
    public var shortTitle: String { title }

    /// Round 5's Text Animations panel was folded into Effects & Presets (Round 5B): a saved layout
    /// that names it opens with Effects & Presets in its place.
    static let retiredRawValues: [String: PanelKind] = ["textAnimations": .effectsPresets]

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let kind = PanelKind(rawValue: raw) ?? Self.retiredRawValues[raw] else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "No panel called \(raw)"))
        }
        self = kind
    }

    /// Window ▸ <panel>: After Effects' shortcuts.
    public var shortcut: Shortcut? {
        switch self {
        case .project: Shortcut("0")
        case .info: Shortcut("2")
        case .preview: Shortcut("3")
        case .effectsPresets: Shortcut("5")
        case .character: Shortcut("6")
        case .paragraph: Shortcut("7")
        case .renderQueue: Shortcut("0", [.command, .option])
        case .timeline: Shortcut("1", [.command, .option])
        case .composition: Shortcut("1")
        case .align: Shortcut("8")
        case .effectControls: nil
        }
    }
}

/// The places panels sit: a left column, the centre (the viewer), three stacked groups on the right,
/// and the bottom (the timeline).
public enum PanelSlot: String, CaseIterable, Codable, Sendable {
    case left, center, rightTop, rightMiddle, rightBottom, bottom

    var isRight: Bool { [.rightTop, .rightMiddle, .rightBottom].contains(self) }

    /// Where it is, in words (the tab menu's Move To).
    public var title: String {
        switch self {
        case .left: "Left Column"
        case .center: "Centre"
        case .rightTop: "Right Column, Top"
        case .rightMiddle: "Right Column, Middle"
        case .rightBottom: "Right Column, Bottom"
        case .bottom: "Bottom (beside the Timeline)"
        }
    }
}

/// The workspaces of Window ▸ Workspace.
public enum WorkspacePreset: String, CaseIterable, Codable, Sendable {
    case standard, animation, effects, text, minimal

    public var title: String {
        switch self {
        case .standard: "Default"
        case .animation: "Animation"
        case .effects: "Effects"
        case .text: "Text"
        case .minimal: "Minimal"
        }
    }
}

/// One preset's arrangement. Sizes are in points or fractions of the window.
public struct WorkspaceLayout: Codable, Hashable, Sendable {
    /// Panels in each slot, in tab order. A slot with none isn't shown.
    public var slots: [PanelSlot: [PanelKind]]
    public var selected: [PanelSlot: PanelKind]
    public var collapsed: Set<PanelSlot>
    public var leftWidth: Double
    public var rightWidth: Double
    /// The bottom group's share of the window's content height.
    public var bottomFraction: Double
    /// The right column's groups' shares of its height (normalised over the groups shown).
    public var rightWeights: [PanelSlot: Double]

    init(slots: [PanelSlot: [PanelKind]], selected: [PanelSlot: PanelKind], collapsed: Set<PanelSlot>, leftWidth: Double, rightWidth: Double,
         bottomFraction: Double, rightTopFraction: Double, rightMiddleFraction: Double) {
        self.slots = slots
        self.selected = selected
        self.collapsed = collapsed
        self.leftWidth = leftWidth
        self.rightWidth = rightWidth
        self.bottomFraction = bottomFraction
        rightWeights = [.rightTop: rightTopFraction, .rightMiddle: rightMiddleFraction, .rightBottom: max(1 - rightTopFraction - rightMiddleFraction, 0.1)]
    }

    public func panels(in slot: PanelSlot) -> [PanelKind] { slots[slot] ?? [] }

    /// Each panel once (a saved layout from before Round 5B can name Effects & Presets twice: itself
    /// and the retired Text Animations panel in its place). The first place wins.
    mutating func removeDuplicatePanels() {
        var seen: Set<PanelKind> = []
        for slot in PanelSlot.allCases {
            guard let list = slots[slot] else { continue }
            var kept: [PanelKind] = []
            for panel in list where seen.insert(panel).inserted { kept.append(panel) }
            slots[slot] = kept
            if let chosen = selected[slot], !kept.contains(chosen) { selected[slot] = nil }
        }
    }

    public func slot(of panel: PanelKind) -> PanelSlot? {
        PanelSlot.allCases.first { panels(in: $0).contains(panel) }
    }

    /// The tab a slot shows.
    public func shown(in slot: PanelSlot) -> PanelKind? {
        let panels = panels(in: slot)
        if let chosen = selected[slot], panels.contains(chosen) { return chosen }
        return panels.first
    }

    public static func defaults(for preset: WorkspacePreset) -> WorkspaceLayout {
        switch preset {
        case .standard:
            WorkspaceLayout(slots: [.left: [.project, .effectControls], .center: [.composition], .rightTop: [.info, .preview],
                                    .rightMiddle: [.effectsPresets], .rightBottom: [.character, .paragraph, .align], .bottom: [.timeline, .renderQueue]],
                            selected: [.rightTop: .preview], collapsed: [], leftWidth: 300, rightWidth: 290, bottomFraction: 0.38,
                            rightTopFraction: 0.36, rightMiddleFraction: 0.32)
        case .animation:
            WorkspaceLayout(slots: [.left: [.effectControls, .project], .center: [.composition], .rightTop: [.preview, .info],
                                    .rightMiddle: [.align], .rightBottom: [.effectsPresets], .bottom: [.timeline, .renderQueue]],
                            selected: [:], collapsed: [], leftWidth: 300, rightWidth: 260, bottomFraction: 0.5,
                            rightTopFraction: 0.34, rightMiddleFraction: 0.26)
        case .effects:
            WorkspaceLayout(slots: [.left: [.effectControls, .project], .center: [.composition], .rightTop: [.preview, .info],
                                    .rightMiddle: [.effectsPresets], .bottom: [.timeline, .renderQueue]],
                            selected: [:], collapsed: [], leftWidth: 360, rightWidth: 300, bottomFraction: 0.34,
                            rightTopFraction: 0.3, rightMiddleFraction: 0.7)
        case .text:
            // The library on the right, the selected layer on the left. Effects & Presets — the text
            // animations with their moving previews — has the right column's full height, so eight or
            // more animation rows show at 1440 × 900 (Preview is a tab behind it). The left column
            // beside the viewer holds the selected layer's own settings: Effect Controls first (it
            // comes forward when an animation is applied), then Character and Paragraph, each tab
            // title whole. Project, Align and Info are in the Window menu.
            WorkspaceLayout(slots: [.left: [.effectControls, .character, .paragraph], .center: [.composition],
                                    .rightTop: [.effectsPresets, .preview], .bottom: [.timeline, .renderQueue]],
                            selected: [:], collapsed: [], leftWidth: 352, rightWidth: 300, bottomFraction: 0.3,
                            rightTopFraction: 1, rightMiddleFraction: 0)
        case .minimal:
            WorkspaceLayout(slots: [.center: [.composition], .bottom: [.timeline, .renderQueue]],
                            selected: [:], collapsed: [], leftWidth: 280, rightWidth: 280, bottomFraction: 0.36,
                            rightTopFraction: 0.33, rightMiddleFraction: 0.33)
        }
    }
}

/// The sheets and windows the workspace opens.
public enum WorkspaceDialog: Hashable, Identifiable, Sendable {
    case newComposition
    case compositionSettings(UUID)
    case solidSettings(UUID?)
    case interpretFootage(UUID)
    case timeStretch
    case goToTime
    case keyframeVelocity
    case keyframeInterpolation
    case precompose
    case sequenceLayers
    case pasteAttributes
    case renameLayer(UUID)
    case renameItem(UUID)
    case expression
    case savePreset
    case outputSettings(UUID)
    case newFolder

    public var id: String { String(describing: self) }
}

@MainActor @Observable
public final class WorkspaceState {
    public var preset: WorkspacePreset = .standard
    public private(set) var layout: WorkspaceLayout = .defaults(for: .standard)
    /// The group filling the window (` toggles it), or nil.
    public var maximized: PanelSlot?
    /// The panel the keyboard is in.
    public var focusedPanel: PanelKind = .timeline
    public var dialog: WorkspaceDialog?

    // Panel choices.
    public var projectSearch = ""
    public var effectsSearch = ""
    /// Bumping it moves keyboard focus to the Effects & Presets search field.
    public var effectsSearchFocus = 0
    public var alignTarget: AlignTarget = .selection

    /// Where layouts are remembered (diagnostics and tests use a throwaway suite).
    @ObservationIgnored public var defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let saved = defaults.string(forKey: Self.presetKey).flatMap(WorkspacePreset.init(rawValue:)) { preset = saved }
        layout = rememberedLayout(for: preset)
    }

    static let presetKey = "phasma.workspace.preset"
    static func layoutKey(_ preset: WorkspacePreset) -> String { "phasma.workspace.layout.\(preset.rawValue)" }

    /// The layout of `preset` as last left (or its default).
    public func rememberedLayout(for preset: WorkspacePreset) -> WorkspaceLayout {
        guard let data = defaults.data(forKey: Self.layoutKey(preset)),
              var layout = try? JSONDecoder().decode(WorkspaceLayout.self, from: data), layout.slot(of: .composition) != nil else {
            return .defaults(for: preset)
        }
        layout.removeDuplicatePanels()
        return layout
    }

    /// Switches workspace, keeping the one being left as it is.
    public func choose(_ preset: WorkspacePreset) {
        remember()
        self.preset = preset
        maximized = nil
        layout = rememberedLayout(for: preset)
        defaults.set(preset.rawValue, forKey: Self.presetKey)
    }

    /// Window ▸ Workspace ▸ Reset: the preset's default arrangement.
    public func resetLayout() {
        defaults.removeObject(forKey: Self.layoutKey(preset))
        layout = .defaults(for: preset)
        maximized = nil
    }

    /// Changes the layout (a divider drag, a tab choice) and remembers it.
    public func update(_ body: (inout WorkspaceLayout) -> Void) {
        var next = layout
        body(&next)
        guard next != layout else { return }
        layout = next
        remember()
    }

    public func remember() {
        if let data = try? JSONEncoder().encode(layout) { defaults.set(data, forKey: Self.layoutKey(preset)) }
    }

    /// Shows `panel`: selects its tab (and expands its group), or adds it where the default layout puts it.
    public func show(_ panel: PanelKind) {
        update { layout in
            let slot: PanelSlot
            if let existing = layout.slot(of: panel) {
                slot = existing
            } else {
                slot = WorkspaceLayout.defaults(for: .standard).slot(of: panel) ?? .rightBottom
                layout.slots[slot, default: []].append(panel)
            }
            layout.selected[slot] = panel
            layout.collapsed.remove(slot)
        }
        if let slot = layout.slot(of: panel), maximized != nil, maximized != slot { maximized = nil }
        focusedPanel = panel
    }

    /// Brings `panel`'s tab forward (as `show`, without moving the keyboard): Effect Controls after
    /// an effect is applied from Effects & Presets, so its parameters are in view while the keyboard
    /// stays in the list.
    public func bringForward(_ panel: PanelKind) {
        let focus = focusedPanel
        show(panel)
        focusedPanel = focus
    }

    /// Follows `session`: each applied effect brings Effect Controls forward (`SessionExtras.effectControlsRequest`).
    public func follow(_ session: EditorSession) {
        let request = withObservationTracking { session.extras.effectControlsRequest } onChange: { [weak self, weak session] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let session else { return }
                    self.bringForward(.effectControls)
                    self.follow(session)
                }
            }
        }
        _ = request
    }

    /// Moves `panel` into `slot` (before the panel at `index` there, or last), shows it there, and
    /// remembers the arrangement. The Composition and Timeline panels stay where they are. A group
    /// left empty disappears; its neighbours take its room.
    public func move(_ panel: PanelKind, to slot: PanelSlot, at index: Int? = nil) {
        guard panel != .composition, panel != .timeline, slot != .center else { return }
        update { layout in
            let from = layout.slot(of: panel)
            for each in PanelSlot.allCases { layout.slots[each]?.removeAll { $0 == panel } }
            var list = layout.slots[slot] ?? []
            list.insert(panel, at: min(max(index ?? list.count, 0), list.count))
            layout.slots[slot] = list
            layout.selected[slot] = panel
            layout.collapsed.remove(slot)
            if let from, from != slot, layout.selected[from] == panel { layout.selected[from] = nil }
        }
        focusedPanel = panel
    }

    /// Where a panel can be moved: every group but the centre (the viewer's).
    public static let movableSlots: [PanelSlot] = [.left, .rightTop, .rightMiddle, .rightBottom, .bottom]

    /// Hides `panel` from its group (Window ▸ <panel> again, or the tab's close button).
    public func close(_ panel: PanelKind) {
        guard panel != .composition, panel != .timeline else { return }
        update { layout in
            for slot in PanelSlot.allCases { layout.slots[slot]?.removeAll { $0 == panel } }
        }
    }

    public func isVisible(_ panel: PanelKind) -> Bool {
        guard let slot = layout.slot(of: panel) else { return false }
        return layout.shown(in: slot) == panel && !layout.collapsed.contains(slot) && (maximized == nil || maximized == slot)
    }

    public func toggleCollapsed(_ slot: PanelSlot) {
        update { layout in
            if layout.collapsed.contains(slot) { layout.collapsed.remove(slot) } else { layout.collapsed.insert(slot) }
        }
    }

    public func toggleMaximized(_ slot: PanelSlot?) {
        maximized = maximized == nil ? slot : nil
    }
}
