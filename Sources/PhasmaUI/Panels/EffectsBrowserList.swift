// OWNER: Interface workstream (U1, Round 5B). The list in Effects & Presets: an AppKit outline view, so
// scrolling a long catalogue reuses a handful of row views and costs the main thread almost nothing
// per event, and a playing preview never touches SwiftUI. Folders (categories, text animation
// families) open and close with a click, ← → or their triangle; a text animation's row shows its
// poster, name and summary, and plays its preview when the pointer rests on it or it is selected
// (Space plays it again or stops it). Double-click or Return applies the row; rows drag onto a layer
// in the timeline or the viewer, or into Effect Controls.
import AppKit
import PhasmaCore
import SwiftUI

/// The SwiftUI wrapper: the nodes come from `EffectsBrowserTree`, the rest from the model.
struct EffectsBrowserList: NSViewRepresentable {
    var nodes: [EffectsBrowserNode]
    var searching: Bool
    var model: EffectsBrowserModel

    func makeNSView(context: Context) -> EffectsBrowserScrollView {
        let view = EffectsBrowserScrollView(model: model)
        view.update(nodes: nodes, searching: searching)
        return view
    }

    func updateNSView(_ view: EffectsBrowserScrollView, context: Context) {
        view.update(nodes: nodes, searching: searching)
    }

    static func dismantleNSView(_ view: EffectsBrowserScrollView, coordinator: ()) {
        view.model.panelDisappeared()
    }
}

/// A node as the outline view holds it (it needs objects with identity).
@MainActor
final class EffectsBrowserItem: NSObject {
    var node: EffectsBrowserNode
    var children: [EffectsBrowserItem] = []
    init(_ node: EffectsBrowserNode) { self.node = node }
}

@MainActor
final class EffectsBrowserScrollView: NSScrollView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let model: EffectsBrowserModel
    let outline = EffectsOutlineView()
    private(set) var roots: [EffectsBrowserItem] = []
    private var byID: [String: EffectsBrowserItem] = [:]
    private var shownNodes: [EffectsBrowserNode] = []
    private var searching = false
    private var restoring = false

    init(model: EffectsBrowserModel) {
        self.model = model
        super.init(frame: .zero)
        drawsBackground = true
        backgroundColor = Theme.NS.surface
        hasVerticalScroller = true
        autohidesScrollers = true
        borderType = .noBorder
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("main"))
        column.resizingMask = .autoresizingMask
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .plain
        outline.backgroundColor = Theme.NS.surface
        outline.rowSizeStyle = .custom
        outline.intercellSpacing = NSSize(width: 0, height: 0)
        outline.indentationPerLevel = Theme.EffectsBrowser.indent
        outline.indentationMarkerFollowsCell = true
        outline.autoresizesOutlineColumn = false
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.selectionHighlightStyle = .regular
        outline.focusRingType = .none
        outline.allowsMultipleSelection = false
        outline.allowsEmptySelection = true
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.action = #selector(clicked(_:))
        outline.doubleAction = #selector(doubleClicked(_:))
        outline.browser = self
        outline.setDraggingSourceOperationMask(.copy, forLocal: true)
        outline.setDraggingSourceOperationMask([], forLocal: false)
        outline.setAccessibilityLabel("Effects and presets")
        documentView = outline
        model.list = self
    }

    /// Opens every folder the model has open (after it changed them itself).
    func applyExpansion() {
        restoring = true
        func open(_ items: [EffectsBrowserItem]) {
            for item in items where item.node.isFolder && (searching || model.expanded.contains(item.node.id)) {
                outline.expandItem(item)
                open(item.children)
            }
        }
        open(roots)
        restoring = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Contents

    func update(nodes: [EffectsBrowserNode], searching: Bool) {
        guard nodes != shownNodes || searching != self.searching else {
            refreshPreviewTargets()
            return
        }
        shownNodes = nodes
        self.searching = searching
        var made: [String: EffectsBrowserItem] = [:]
        func box(_ node: EffectsBrowserNode) -> EffectsBrowserItem {
            let item = byID[node.id] ?? EffectsBrowserItem(node)
            item.node = node
            item.children = (node.children ?? []).map(box)
            made[node.id] = item
            return item
        }
        roots = nodes.map(box)
        byID = made
        restoring = true
        outline.reloadData()
        applyExpansion()
        restoring = true
        if let id = model.selectedNodeID, let item = byID[id], outline.row(forItem: item) >= 0 {
            outline.selectRowIndexes(IndexSet(integer: outline.row(forItem: item)), byExtendingSelection: false)
        }
        restoring = false
        refreshPreviewTargets()
    }

    /// Tells every preview row on screen what it draws on (after the selected layer changed).
    func refreshPreviewTargets() {
        let document = model.player.document
        outline.enumerateAvailableRowViews { rowView, _ in
            (rowView.view(atColumn: 0) as? EffectsPreviewCellView)?.poster.document = document
        }
    }

    func item(_ any: Any?) -> EffectsBrowserItem? { any as? EffectsBrowserItem }

    var selectedItem: EffectsBrowserItem? { outline.selectedRow >= 0 ? item(outline.item(atRow: outline.selectedRow)) : nil }

    // MARK: Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        self.item(item)?.children.count ?? roots.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        self.item(item)?.children[index] ?? roots[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { self.item(item)?.node.isFolder == true }

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let node = self.item(item)?.node else { return nil }
        let pasteboardItem = NSPasteboardItem()
        switch node.kind {
        case .effect(let id): pasteboardItem.setString(id, forType: PhasmaPasteboard.effect)
        case .preset(let id): pasteboardItem.setString(id.uuidString, forType: PhasmaPasteboard.preset)
        case .folder: return nil
        }
        model.player.stop()
        return pasteboardItem
    }

    // MARK: Delegate

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        self.item(item)?.node.previews == true ? Theme.EffectsBrowser.previewRowHeight : Theme.EffectsBrowser.rowHeight
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("row")
        return outlineView.makeView(withIdentifier: id, owner: nil) as? EffectsBrowserRowView ?? {
            let row = EffectsBrowserRowView()
            row.identifier = id
            return row
        }()
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = self.item(item)?.node else { return nil }
        if node.isFolder {
            let cell = reuse(EffectsFolderCellView.self, "folder")
            cell.configure(node)
            return cell
        }
        if node.previews, let id = node.effectID {
            let cell = reuse(EffectsPreviewCellView.self, "preview")
            cell.configure(node, effectID: id, player: model.player, document: model.player.document)
            return cell
        }
        let cell = reuse(EffectsRowCellView.self, "effect")
        cell.configure(node, showsDetail: searching)
        return cell
    }

    private func reuse<T: NSTableCellView>(_ type: T.Type, _ name: String) -> T {
        let id = NSUserInterfaceItemIdentifier(name)
        if let cell = outline.makeView(withIdentifier: id, owner: nil) as? T { return cell }
        let cell = T(frame: .zero)
        cell.identifier = id
        return cell
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !restoring, !searching, let item = item(notification.userInfo?["NSObject"]) else { return }
        model.expanded.insert(item.node.id)
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !restoring, !searching, let item = item(notification.userInfo?["NSObject"]) else { return }
        model.expanded.remove(item.node.id)
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !restoring else { return }
        let node = selectedItem?.node
        model.selectedNodeID = node?.id
        // The selected row plays (once), as a pointer resting on it does.
        if let node, node.previews, let id = node.effectID { model.player.play(id) }
    }

    func outlineView(_ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any) -> String? {
        self.item(item)?.node.title
    }

    // MARK: Actions

    @objc private func clicked(_ sender: Any?) {
        let row = outline.clickedRow
        guard row >= 0, let item = item(outline.item(atRow: row)), item.node.isFolder else { return }
        // A click anywhere on a folder's row opens or closes it (not only its triangle).
        if outline.isItemExpanded(item) { outline.animator().collapseItem(item) } else { outline.animator().expandItem(item) }
    }

    @objc private func doubleClicked(_ sender: Any?) {
        let row = outline.clickedRow
        guard row >= 0, let item = item(outline.item(atRow: row)), !item.node.isFolder else { return }
        apply(item.node)
    }

    func apply(_ node: EffectsBrowserNode) {
        switch node.kind {
        case .effect(let id): model.apply(effect: id)
        case .preset(let id): model.apply(preset: id)
        case .folder: break
        }
    }

    /// Return on the selected row.
    func applySelected() {
        guard let item = selectedItem else { return }
        if item.node.isFolder {
            if outline.isItemExpanded(item) { outline.collapseItem(item) } else { outline.expandItem(item) }
        } else {
            apply(item.node)
        }
    }

    /// Space on the selected row: its preview plays or stops. Nil when it has none.
    func togglePreviewOfSelection() -> Bool {
        guard let node = selectedItem?.node, node.previews, let id = node.effectID else { return false }
        model.player.toggle(id)
        return true
    }

    func menu(for node: EffectsBrowserNode) -> NSMenu? {
        guard !node.isFolder else { return nil }
        let menu = NSMenu()
        let apply = NSMenuItem(title: "Apply to Selected Layers", action: #selector(menuApply(_:)), keyEquivalent: "")
        apply.target = self
        apply.representedObject = node.id
        menu.addItem(apply)
        if case .preset(let id) = node.kind {
            let delete = NSMenuItem(title: "Delete Preset", action: #selector(menuDeletePreset(_:)), keyEquivalent: "")
            delete.target = self
            delete.representedObject = id.uuidString
            menu.addItem(delete)
        }
        return menu
    }

    @objc private func menuApply(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let node = byID[id]?.node else { return }
        apply(node)
    }

    @objc private func menuDeletePreset(_ sender: NSMenuItem) {
        guard let string = sender.representedObject as? String, let id = UUID(uuidString: string) else { return }
        model.session.deleteAnimationPreset(id)
    }

    // MARK: Being on screen

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { model.panelDisappeared() } else { syncPreviewSize() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncPreviewSize()
    }

    override func viewDidHide() {
        super.viewDidHide()
        model.player.stop()
    }

    /// Previews are rendered at the backing pixels the poster covers on this display.
    private func syncPreviewSize() {
        guard let window else { return }
        model.player.setSize(Theme.EffectsBrowser.posterPixels(scale: window.backingScaleFactor))
    }
}

/// The outline view: Return applies, Space previews, Escape stops a preview; the pointer resting on
/// a preview row plays it.
@MainActor
final class EffectsOutlineView: NSOutlineView {
    weak var browser: EffectsBrowserScrollView?
    private var hoveredRow = -1
    private var hoverArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control])
        guard flags.isEmpty else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 36, 76: browser?.applySelected() // Return, Enter
        case 53: browser?.model.player.stop() // Escape
        case 49: if browser?.togglePreviewOfSelection() != true { super.keyDown(with: event) } // Space without the menu bar
        default: super.keyDown(with: event)
        }
    }

    /// Space is the transport's Play/Stop in the menu bar; on a preview row it plays the preview.
    @objc func playPreview(_ sender: Any?) {
        if browser?.togglePreviewOfSelection() == true { return }
        _ = nextResponder?.tryToPerform(#selector(playPreview(_:)), with: sender)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0, let node = (item(atRow: row) as? EffectsBrowserItem)?.node else { return nil }
        selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        return browser?.menu(for: node)
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        hover(row: row(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hover(row: -1)
    }

    override func scrollWheel(with event: NSEvent) {
        super.scrollWheel(with: event)
        // What is under the pointer changed without it moving.
        guard let window else { return }
        hover(row: row(at: convert(window.mouseLocationOutsideOfEventStream, from: nil)))
    }

    /// The row under the pointer (−1: none): it tints, and a preview row plays after a short dwell.
    func hover(row: Int) {
        guard row != hoveredRow else { return }
        let old = hoveredRow
        hoveredRow = row
        if old >= 0, old < numberOfRows {
            (rowView(atRow: old, makeIfNecessary: false) as? EffectsBrowserRowView)?.isHovered = false
            if let node = (item(atRow: old) as? EffectsBrowserItem)?.node, node.previews, let id = node.effectID { browser?.model.player.hoverEnded(id) }
        }
        guard row >= 0, row < numberOfRows else { return }
        (rowView(atRow: row, makeIfNecessary: false) as? EffectsBrowserRowView)?.isHovered = true
        if let node = (item(atRow: row) as? EffectsBrowserItem)?.node, node.previews, let id = node.effectID { browser?.model.player.hoverBegan(id) }
    }
}

extension EffectsOutlineView: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(playPreview(_:)) { return true }
        return true
    }
}

// MARK: Rows

/// Tints on hover and selection and keeps its size; the selection shows a 2 pt ring when the keyboard
/// moved there. Drawn with layer properties only (no drawRect), so a row scrolling into view costs no
/// drawing of its own.
@MainActor
final class EffectsBrowserRowView: NSTableRowView {
    var isHovered = false { didSet { if isHovered != oldValue { refreshTint() } } }
    private let tint = CALayer()
    private var ringObserver: NSObjectProtocol?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        tint.cornerRadius = Theme.radiusSmall
        tint.actions = ["backgroundColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "borderWidth": NSNull(), "borderColor": NSNull()]
        layer?.addSublayer(tint)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { refreshTint() }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override var isSelected: Bool { didSet { if isSelected != oldValue { refreshTint() } } }
    override var isEmphasized: Bool { didSet { if isEmphasized != oldValue { refreshTint() } } }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tint.frame = bounds.insetBy(dx: Theme.space1, dy: 1)
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let ringObserver { NotificationCenter.default.removeObserver(ringObserver) }
        ringObserver = nil
        guard let window else { return }
        ringObserver = NotificationCenter.default.addObserver(forName: FocusVisibility.didChange, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshTint() }
        }
        refreshTint()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshTint()
    }

    private func refreshTint() {
        var colour: NSColor?
        if isSelected { colour = Theme.NS.accent.withAlphaComponent(isEmphasized ? 0.22 : 0.12) }
        else if isHovered { colour = Theme.NS.fg.withAlphaComponent(0.06) }
        let ring = isSelected && isEmphasized && FocusVisibility.showsRing(in: window)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            tint.backgroundColor = colour?.cgColor
            tint.borderWidth = ring ? 2 : 0
            tint.borderColor = ring ? Theme.NS.fg.cgColor : nil
            CATransaction.commit()
        }
    }
}

/// Text laid out with Core Text once per string, font and width, and kept (rows that scroll back
/// into view only draw glyphs). Drawn in the given colour, so one layout serves both themes.
@MainActor
enum RowText {
    private struct Key: Hashable { var text: String; var font: String; var size: CGFloat; var width: Int; var lines: Int }
    private static var cache: [Key: [CTLine]] = [:]

    static func lineHeight(_ font: NSFont) -> CGFloat { ceil(font.ascender - font.descender + font.leading) + 1 }

    /// Up to `lines` word-wrapped lines of `text` in `width`, the last truncated with an ellipsis.
    static func lines(_ text: String, font: NSFont, width: CGFloat, lines maximum: Int = 1) -> [CTLine] {
        let key = Key(text: text, font: font.fontName, size: font.pointSize, width: Int(width.rounded(.down)), lines: maximum)
        if let hit = cache[key] { return hit }
        if cache.count > 2048 { cache.removeAll(keepingCapacity: true) }
        let string = NSAttributedString(string: text, attributes: [.font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true])
        let w = Double(max(width, 1))
        func truncated(_ line: CTLine) -> CTLine {
            guard CTLineGetTypographicBounds(line, nil, nil, nil) > w else { return line }
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: [.font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]))
            return CTLineCreateTruncatedLine(line, w, .end, ellipsis) ?? line
        }
        var result: [CTLine] = []
        if maximum <= 1 {
            result = [truncated(CTLineCreateWithAttributedString(string))]
        } else {
            let typesetter = CTTypesetterCreateWithAttributedString(string)
            var start = 0
            while start < string.length, result.count < maximum {
                let count = CTTypesetterSuggestLineBreak(typesetter, start, w)
                guard count > 0 else { break }
                if result.count == maximum - 1, start + count < string.length {
                    result.append(truncated(CTTypesetterCreateLine(typesetter, CFRange(location: start, length: string.length - start))))
                } else {
                    result.append(CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count)))
                }
                start += count
            }
        }
        cache[key] = result
        return result
    }

    /// Draws `lines` into the current (flipped) context, each line box `lineHeight` tall from `top`.
    static func draw(_ lines: [CTLine], font: NSFont, color: NSColor, x: CGFloat, top: CGFloat, alignRightTo right: CGFloat? = nil) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.setFillColor(color.cgColor)
        let height = lineHeight(font)
        for (index, line) in lines.enumerated() {
            let box = top + CGFloat(index) * height
            var lx = x
            if let right { lx = right - CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) }
            context.textPosition = CGPoint(x: lx, y: box + (height + font.ascender + font.descender) / 2)
            CTLineDraw(line, context)
        }
        context.restoreGState()
    }
}

/// A cell whose text is drawn into its own layer, once, when it changes (not one layer per label).
@MainActor
class DrawnCellView: NSTableCellView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize.width != frame.width
        super.setFrameSize(newSize)
        if changed { needsDisplay = true }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// A folder: its name and how many it holds.
@MainActor
final class EffectsFolderCellView: DrawnCellView {
    private var title = ""
    private var count = ""

    func configure(_ node: EffectsBrowserNode) {
        let nextCount = "\(node.leafCount)"
        guard node.title != title || nextCount != count else { return }
        title = node.title
        count = nextCount
        needsDisplay = true
        setAccessibilityLabel("\(node.title), \(node.leafCount) items")
    }

    override func draw(_ dirtyRect: NSRect) {
        let countFont = Theme.EffectsBrowser.nsCountFont, font = Theme.EffectsBrowser.nsFolderFont
        let right = bounds.width - Theme.space3
        let countLines = RowText.lines(count, font: countFont, width: 40)
        RowText.draw(countLines, font: countFont, color: Theme.NS.muted, x: 0, top: (bounds.height - RowText.lineHeight(countFont)) / 2, alignRightTo: right)
        RowText.draw(RowText.lines(title, font: font, width: max(right - 40 - Theme.space2 - 2, 1)), font: font, color: Theme.NS.fg,
                     x: 2, top: (bounds.height - RowText.lineHeight(font)) / 2)
    }
}

/// An effect or preset: a symbol, its name, and where it lives while searching.
@MainActor
final class EffectsRowCellView: DrawnCellView {
    private let symbol = NSImageView()
    private var title = ""
    private var detail = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        symbol.contentTintColor = Theme.NS.muted
        symbol.symbolConfiguration = .init(pointSize: Theme.iconSmall, weight: .regular)
        addSubview(symbol)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        symbol.frame = CGRect(x: 2, y: (bounds.height - 16) / 2, width: 16, height: 16)
    }

    func configure(_ node: EffectsBrowserNode, showsDetail: Bool) {
        let nextDetail = showsDetail ? node.detail : ""
        let name: String
        switch node.kind {
        case .preset: name = "wand.and.stars"
        case .effect(let id) where EffectCatalog.descriptor(for: id)?.kind == .audio: name = "waveform"
        case .effect(let id) where EffectCatalog.descriptor(for: id)?.kind == .text: name = "textformat"
        default: name = "fx"
        }
        symbol.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        guard node.title != title || nextDetail != detail else { return }
        title = node.title
        detail = nextDetail
        needsDisplay = true
        toolTip = "Double-click or press Return to apply “\(node.title)” to the selected layers, or drag it onto a layer."
        setAccessibilityLabel(node.title)
    }

    override func draw(_ dirtyRect: NSRect) {
        let font = Theme.EffectsBrowser.nsRowFont, detailFont = Theme.nsLabelFont
        let x = 2 + 16 + Theme.space1 + 2
        let right = bounds.width - Theme.space3
        var titleRight = right
        if !detail.isEmpty {
            let lines = RowText.lines(detail, font: detailFont, width: max(right - x, 0) * 0.5)
            let width = lines.first.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) } ?? 0
            RowText.draw(lines, font: detailFont, color: Theme.NS.muted, x: 0, top: (bounds.height - RowText.lineHeight(detailFont)) / 2, alignRightTo: right)
            titleRight = right - width - Theme.space2
        }
        RowText.draw(RowText.lines(title, font: font, width: max(titleRight - x, 1)), font: font, color: Theme.NS.fg,
                     x: x, top: (bounds.height - RowText.lineHeight(font)) / 2)
    }
}

/// A text animation (or Energy): its preview on the left, its name and summary beside it.
@MainActor
final class EffectsPreviewCellView: DrawnCellView {
    let poster = EffectPosterView(effectID: "")
    private var title = ""
    private var summary = ""

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(poster)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var posterTop: CGFloat { ((bounds.height - Theme.EffectsBrowser.posterSize.height) / 2).rounded() }

    override func layout() {
        super.layout()
        let size = Theme.EffectsBrowser.posterSize
        let frame = CGRect(x: 2, y: posterTop, width: size.width, height: size.height)
        if poster.frame != frame { poster.frame = frame }
    }

    func configure(_ node: EffectsBrowserNode, effectID: String, player: EffectPreviewPlayer, document: TextDocument) {
        poster.document = document
        poster.emitsLight = EffectCatalog.descriptor(for: effectID)?.kind != .text
        if poster.player !== player {
            poster.detach()
            poster.player = player
        }
        poster.setEffect(effectID)
        poster.attach()
        let nextSummary = node.summary.isEmpty ? node.detail : node.summary
        guard node.title != title || nextSummary != summary else { return }
        title = node.title
        summary = nextSummary
        needsDisplay = true
        toolTip = "\(node.title): \(node.summary)\nPoint at it or select it to preview it on your words; double-click or press Return to apply it."
        setAccessibilityLabel(node.summary.isEmpty ? node.title : "\(node.title). \(node.summary)")
    }

    override func draw(_ dirtyRect: NSRect) {
        let nameFont = Theme.EffectsBrowser.nsNameFont, summaryFont = Theme.EffectsBrowser.nsSummaryFont
        let x = 2 + Theme.EffectsBrowser.posterSize.width + Theme.space2
        let width = max(bounds.width - x - Theme.space2, 1)
        let top = posterTop - 2
        RowText.draw(RowText.lines(title, font: nameFont, width: width), font: nameFont, color: Theme.NS.fg, x: x, top: top)
        RowText.draw(RowText.lines(summary, font: summaryFont, width: width, lines: 2), font: summaryFont, color: Theme.NS.muted,
                     x: x, top: top + RowText.lineHeight(nameFont))
    }
}

/// Snapshots draw views, not layers: the row draws its tint (a layer here), then each cell, then any
/// preview (an IOSurface the snapshot can't see) on top — only the part of the row the list shows (a
/// snapshot places this image over the row's whole frame, and the list keeps rows ready past its
/// edges: a window clips them with its layers, a snapshot wouldn't).
extension EffectsBrowserRowView: OffscreenSnapshotting {
    func snapshotImage(scale: CGFloat) -> CGImage? {
        let shown = visibleRect
        // A row wholly out of view still answers (with nothing): a nil would send the snapshot into its poster.
        guard bounds.width > 0, bounds.height > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * scale), pixelsHigh: Int(bounds.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = bounds.size
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        let cg = context.cgContext
        func place(_ view: NSView) -> CGRect {
            let r = view.convert(view.bounds, to: self)
            return CGRect(x: r.minX, y: isFlipped ? bounds.height - r.maxY : r.minY, width: r.width, height: r.height)
        }
        cg.clip(to: CGRect(x: shown.minX, y: isFlipped ? bounds.height - shown.maxY : shown.minY, width: shown.width, height: shown.height))
        if let colour = tintColour {
            let path = CGPath(roundedRect: place(self).insetBy(dx: Theme.space1, dy: 1), cornerWidth: Theme.radiusSmall, cornerHeight: Theme.radiusSmall, transform: nil)
            cg.addPath(path)
            cg.setFillColor(colour.cgColor)
            cg.fillPath()
        }
        func visit(_ view: NSView) {
            for sub in view.subviews where !sub.isHidden {
                if let snapshotting = sub as? OffscreenSnapshotting, let image = snapshotting.snapshotImage(scale: scale) {
                    cg.draw(image, in: place(sub))
                } else if let cell = sub as? DrawnCellView, let image = SnapshotRunner.rep(for: cell)?.cgImage {
                    // The cell's own drawing and its plain subviews (the symbol); its preview is drawn next.
                    cg.draw(image, in: place(sub))
                    visit(sub)
                } else {
                    visit(sub)
                }
            }
        }
        visit(self)
        context.flushGraphics()
        return rep.cgImage
    }

    /// The tint the row shows now, if any.
    private var tintColour: NSColor? {
        var colour: NSColor?
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if isSelected { colour = Theme.NS.accent.withAlphaComponent(isEmphasized ? 0.22 : 0.12).usingColorSpace(.sRGB) }
            else if isHovered { colour = Theme.NS.fg.withAlphaComponent(0.06).usingColorSpace(.sRGB) }
        }
        return colour
    }
}
