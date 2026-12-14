// OWNER: Shell workstream (W8). The main window's arrangement: panel groups with tabs placed by
// `WorkspaceGeometry` (a left column, the Composition viewer in the centre, three stacked groups on the
// right, the Timeline across the bottom), one-point dividers that drag, collapsing and maximizing (`),
// and the status bar. Hosts the Viewer workstream's `CompositionViewerView` and the Timeline workstream's
// `TimelinePanelView`, which follow the session's changes themselves (`session.observeChanges`).
import AppKit
import Observation
import PhasmaCore
import PhasmaEngine
import SwiftUI

@MainActor
public final class WorkspaceView: NSView {
    public let session: EditorSession
    public let state: WorkspaceState
    public let observer: SessionObserver
    public let timeline: TimelinePanelView
    public let viewerPanel: ViewerPanelView
    let status: NSHostingView<AnyView>
    private(set) var groups: [PanelSlot: PanelGroupView] = [:]
    private(set) var dividerViews: [WorkspaceDivider: DividerView] = [:]
    private var panelViews: [PanelKind: NSView] = [:]
    /// Told when a panel is asked for (the window controller supplies the actions).
    var makePanel: ((PanelKind) -> NSView)? { didSet { apply() } }
    private var dragStart: WorkspaceLayout?

    public init(session: EditorSession, state: WorkspaceState, observer: SessionObserver, settings: AppSettings = .shared) {
        self.session = session
        self.state = state
        self.observer = observer
        timeline = TimelinePanelView(session: session)
        viewerPanel = ViewerPanelView(session: session, state: state)
        status = ProbedHostingView(rootView: AnyView(StatusBar(session: session, observer: observer, settings: settings)), probe: "status bar")
        super.init(frame: NSRect(x: 0, y: 0, width: 1440, height: 900))
        wantsLayer = true
        layer?.backgroundColor = Theme.NS.line.cgColor(in: effectiveAppearance)
        for slot in PanelSlot.allCases {
            let group = PanelGroupView(slot: slot, session: session, state: state, observer: observer)
            groups[slot] = group
            addSubview(group)
        }
        addSubview(status)
        panelViews[.timeline] = timeline
        panelViews[.composition] = viewerPanel
        track()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("WorkspaceView is created in code") }

    public override var isFlipped: Bool { true }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = Theme.NS.line.cgColor(in: effectiveAppearance)
    }

    /// The view of `panel`, made on first use and kept.
    public func view(for panel: PanelKind) -> NSView {
        if let existing = panelViews[panel] { return existing }
        // Until the window controller supplies the panels, show nothing (and remember nothing).
        guard let makePanel else { return NSView() }
        let made = makePanel(panel)
        panelViews[panel] = made
        return made
    }

    /// The panel group holding `view`, and the panel it belongs to.
    func panel(containing view: NSView) -> PanelKind? {
        var current: NSView? = view
        while let v = current {
            if let group = v as? PanelGroupView { return group.shownPanel }
            current = v.superview
        }
        return nil
    }

    /// The slot under a point in this view's coordinates.
    func slot(at point: NSPoint) -> PanelSlot? {
        groups.first { !$0.value.isHidden && $0.value.frame.contains(point) }?.key
    }

    private func track() {
        withObservationTracking {
            _ = state.layout
            _ = state.maximized
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.track()
                    self.apply()
                }
            }
        }
        apply()
    }

    /// Puts each panel in its group and lays everything out.
    func apply() {
        for (slot, group) in groups {
            let shown = state.layout.shown(in: slot)
            group.show(shown.map(view(for:)), panel: shown, collapsed: state.layout.collapsed.contains(slot))
        }
        needsLayout = true
    }

    public override func layout() {
        BenchProbe.measure("workspace layout") {
            super.layout()
            let statusHeight = Theme.statusHeight
            let content = CGSize(width: bounds.width, height: max(bounds.height - statusHeight, 0))
            status.frame = NSRect(x: 0, y: content.height, width: bounds.width, height: statusHeight)
            let geometry = WorkspaceGeometry.frames(for: state.layout, in: content, maximized: state.maximized, header: Theme.panelHeaderHeight)
            for (slot, group) in groups {
                if let frame = geometry.groups[slot] {
                    group.isHidden = false
                    if group.frame != frame { group.frame = frame }
                } else {
                    group.isHidden = true
                }
            }
            for (divider, view) in dividerViews where geometry.dividers[divider] == nil {
                view.removeFromSuperview()
                dividerViews[divider] = nil
            }
            for (divider, frame) in geometry.dividers {
                let view = dividerViews[divider] ?? makeDivider(divider)
                let vertical = divider == .left || divider == .right
                let grab = Theme.dividerGrab
                view.frame = vertical ? frame.insetBy(dx: -(grab - 1) / 2, dy: 0) : frame.insetBy(dx: 0, dy: -(grab - 1) / 2)
            }
        }
    }

    private func makeDivider(_ divider: WorkspaceDivider) -> DividerView {
        let view = DividerView(vertical: divider == .left || divider == .right)
        view.onBegin = { [weak self] in self?.dragStart = self?.state.layout }
        view.onDrag = { [weak self] delta in
            guard let self, let start = self.dragStart else { return }
            let content = CGSize(width: self.bounds.width, height: max(self.bounds.height - Theme.statusHeight, 0))
            let next = WorkspaceGeometry.dragging(divider, by: delta, from: start, in: content, header: Theme.panelHeaderHeight)
            self.state.update { $0 = next }
        }
        view.onEnd = { [weak self] in self?.dragStart = nil }
        addSubview(view)
        dividerViews[divider] = view
        return view
    }
}

/// A one-point divider with a wider grab area and a resize cursor.
final class DividerView: NSView {
    let vertical: Bool
    var onBegin: (() -> Void)?
    var onDrag: ((CGFloat) -> Void)?
    var onEnd: (() -> Void)?
    private var origin: NSPoint?

    init(vertical: Bool) {
        self.vertical = vertical
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.splitter)
        setAccessibilityLabel("Panel divider")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("DividerView is created in code") }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: vertical ? .resizeLeftRight : .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {
        origin = event.locationInWindow
        onBegin?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin else { return }
        let p = event.locationInWindow
        // Window coordinates have y up; the workspace's have y down.
        onDrag?(vertical ? p.x - origin.x : origin.y - p.y)
    }

    override func mouseUp(with event: NSEvent) {
        origin = nil
        onEnd?()
    }
}

/// One group of tabbed panels: a header with the tabs and the group's controls, and the shown panel.
@MainActor
final class PanelGroupView: NSView {
    let slot: PanelSlot
    let header: NSHostingView<PanelGroupHeader>
    private let container = NSView()
    private(set) var shownPanel: PanelKind?
    private weak var content: NSView?

    init(slot: PanelSlot, session: EditorSession, state: WorkspaceState, observer: SessionObserver) {
        self.slot = slot
        header = NSHostingView(rootView: PanelGroupHeader(slot: slot, session: session, state: state, facts: observer.selection))
        header.sizingOptions = []
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.NS.surface.cgColor(in: effectiveAppearance)
        // A panel draws inside its group, whatever size its content asks for: views don't clip by
        // default (macOS 14), and a list SwiftUI sized past the group's bottom drew its last rows over
        // the next group's tabs.
        clipsToBounds = true
        container.clipsToBounds = true
        addSubview(container)
        addSubview(header)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("PanelGroupView is created in code") }

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = Theme.NS.surface.cgColor(in: effectiveAppearance)
    }

    func show(_ view: NSView?, panel: PanelKind?, collapsed: Bool) {
        shownPanel = panel
        container.isHidden = collapsed
        guard content !== view else { return }
        // Only if it is still here: switching workspaces, another group may already have taken the
        // view this one showed (groups are visited in no fixed order), and removing it would blank it.
        if let content, content.isDescendant(of: container) { content.removeFromSuperview() }
        if let view {
            view.removeFromSuperview()
            container.addSubview(view)
        }
        content = view
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let h = Theme.panelHeaderHeight
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: min(h, bounds.height))
        container.frame = NSRect(x: 0, y: h, width: bounds.width, height: max(bounds.height - h, 0))
        content?.frame = container.bounds
    }
}

/// The tabs of a panel group, and its maximize and collapse buttons. The bottom group's tabs are the
/// open compositions' timelines (as After Effects shows them) followed by its other panels; the
/// centre's tab names the composition shown, with the breadcrumb back through nested compositions.
struct PanelGroupHeader: View {
    let slot: PanelSlot
    let session: EditorSession
    let state: WorkspaceState
    let facts: SelectionFacts

    var body: some View {
        GeometryReader { proxy in content(width: proxy.size.width) }
            .frame(height: Theme.panelHeaderHeight)
    }

    private func content(width: CGFloat) -> some View {
        let layout = state.layout
        let panels = layout.panels(in: slot)
        let shown = layout.shown(in: slot)
        let controls = slot != .center && state.maximized == nil ? 2 : 1
        let short = PanelTabTitles.needsShortTitles(panels, width: width, controls: controls)
        return HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(panels, id: \.self) { panel in
                        switch panel {
                        case .timeline: timelineTabs(isShown: shown == .timeline)
                        case .composition: compositionTab
                        default:
                            PanelTabButton(title: short ? panel.shortTitle : panel.title, isSelected: shown == panel, isFocused: state.focusedPanel == panel) {
                                select(panel)
                            }
                            .help(short && panel.shortTitle != panel.title ? panel.title : "")
                            .accessibilityLabel(panel.title)
                            .contextMenu { tabMenu(panel) }
                            // Drag a tab onto another group's tabs to move the panel there.
                            .onDrag { NSItemProvider(object: panel.rawValue as NSString) }
                        }
                    }
                }
            }
            Spacer(minLength: Theme.space1)
            HStack(spacing: 0) {
                IconButton(symbol: state.maximized == slot ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                           help: state.maximized == slot ? "Restore panel (`)" : "Maximize panel (`)", size: PanelTabTitles.buttonSize) {
                    state.toggleMaximized(slot)
                }
                if slot != .center, state.maximized == nil {
                    IconButton(symbol: collapseSymbol, help: layout.collapsed.contains(slot) ? "Expand" : (slot == .left ? "Hide this column" : "Collapse"),
                               size: PanelTabTitles.buttonSize) {
                        state.toggleCollapsed(slot)
                    }
                }
            }
            .padding(.trailing, Theme.space1)
        }
        .frame(height: Theme.panelHeaderHeight)
        .background(isDropTarget ? Theme.accent.opacity(0.14) : Theme.surface)
        .overlay(alignment: .bottom) { HLine() }
        .onDrop(of: [.plainText], isTargeted: slot == .center ? nil : $isDropTarget) { providers in
            guard slot != .center, let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                guard let raw = object as? String, let panel = PanelKind(rawValue: raw) else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { state.move(panel, to: slot) } }
            }
            return true
        }
    }

    @State private var isDropTarget = false

    private var collapseSymbol: String {
        if slot == .left { return "sidebar.left" }
        return state.layout.collapsed.contains(slot) ? "chevron.down" : "chevron.up"
    }

    private func select(_ panel: PanelKind) {
        state.update { $0.selected[slot] = panel; $0.collapsed.remove(slot) }
        state.focusedPanel = panel
    }

    @ViewBuilder private func tabMenu(_ panel: PanelKind) -> some View {
        Menu("Move To") {
            ForEach(WorkspaceState.movableSlots.filter { $0 != slot }, id: \.self) { target in
                Button(target.title) { state.move(panel, to: target) }
            }
        }
        Button("Close \(panel.title)") { state.close(panel) }
        Button(state.maximized == slot ? "Restore Panel" : "Maximize Panel") { state.toggleMaximized(slot) }
    }

    @ViewBuilder private func timelineTabs(isShown: Bool) -> some View {
        if facts.openCompositions.isEmpty {
            PanelTabButton(title: "Timeline", isSelected: isShown, isFocused: state.focusedPanel == .timeline) { select(.timeline) }
        }
        ForEach(facts.openCompositions, id: \.id) { entry in
            CompositionTab(name: entry.name, isSelected: isShown && session.activeCompositionID == entry.id,
                           isFocused: state.focusedPanel == .timeline && session.activeCompositionID == entry.id,
                           onSelect: {
                               select(.timeline)
                               session.openComposition(entry.id)
                           },
                           onClose: { session.closeCompositionTab(entry.id) })
        }
    }

    private var compositionTab: some View {
        HStack(spacing: Theme.space1) {
            PanelTabButton(title: "Composition", detail: facts.trail.isEmpty ? facts.compositionName : nil, isSelected: true,
                           isFocused: state.focusedPanel == .composition) {
                state.focusedPanel = .composition
            }
            if !facts.trail.isEmpty {
                // The composition navigator: where this one was opened from, outermost first.
                ForEach(facts.trail, id: \.id) { entry in
                    Button(entry.name) { session.returnToComposition(entry.id) }
                        .buttonStyle(.plain)
                        .font(Theme.textBody)
                        .foregroundStyle(Theme.muted)
                        .help("Back to “\(entry.name)”")
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.muted)
                }
                Text(facts.compositionName ?? "").font(Theme.textHeading).foregroundStyle(Theme.fg).lineLimit(1)
            }
        }
    }
}

/// Whether a group's tabs need their short titles ("Animations" for "Text Animations") so every title
/// shows whole. Pure: measured with the tab's own font and padding, so it is tested without a window.
enum PanelTabTitles {
    /// A tab's width for `title`: its text and the padding on each side.
    static func tabWidth(_ title: String) -> CGFloat {
        (NSAttributedString(string: title, attributes: [.font: Theme.nsHeadingFont]).size().width + 2 * Theme.space3).rounded(.up)
    }

    /// The header's maximize and collapse buttons.
    static let buttonSize: CGFloat = 24

    /// The header's trailing part: the gap before the buttons, `controls` buttons, the padding.
    static func controlsWidth(_ controls: Int) -> CGFloat { Theme.space1 + CGFloat(controls) * buttonSize + Theme.space1 }

    /// True when the whole titles of `panels` don't fit `width` beside `controls` buttons (and the
    /// short ones make a difference). The timeline's and the viewer's groups keep their own tabs.
    static func needsShortTitles(_ panels: [PanelKind], width: CGFloat, controls: Int) -> Bool {
        guard width > 0, !panels.contains(.timeline), !panels.contains(.composition),
              panels.contains(where: { $0.shortTitle != $0.title }) else { return false }
        return panels.reduce(0) { $0 + tabWidth($1.title) } + controlsWidth(controls) > width
    }
}

/// A tab in a group header: the selected tab reads in the foreground colour; the panel with keyboard
/// focus underlines it in the accent colour.
struct PanelTabButton: View {
    var title: String
    var detail: String? = nil
    var isSelected: Bool
    var isFocused: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.space1) {
                Text(title)
                    .font(Theme.textHeading)
                    .foregroundStyle(isSelected ? Theme.fg : Theme.muted)
                if let detail, !detail.isEmpty {
                    Text(detail).font(Theme.textBody).foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
            .padding(.horizontal, Theme.space3)
            .frame(height: Theme.panelHeaderHeight)
            .overlay(alignment: .bottom) {
                Rectangle().fill(isSelected ? (isFocused ? Theme.accent : Theme.lineStrong) : .clear).frame(height: 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A composition's timeline tab, with a close button.
struct CompositionTab: View {
    var name: String
    var isSelected: Bool
    var isFocused: Bool
    var onSelect: () -> Void
    var onClose: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 2) {
            Button(action: onSelect) {
                Text(name)
                    .font(Theme.textHeading)
                    .foregroundStyle(isSelected ? Theme.fg : Theme.muted)
                    .lineLimit(1)
                    .padding(.leading, Theme.space3)
                    .frame(height: Theme.panelHeaderHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button(action: onClose) {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.muted)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(hovering || isSelected ? 1 : 0)
            .help("Close “\(name)”")
            .accessibilityLabel("Close \(name)")
            .padding(.trailing, Theme.space1)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(isSelected ? (isFocused ? Theme.accent : Theme.lineStrong) : .clear).frame(height: 2)
        }
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
