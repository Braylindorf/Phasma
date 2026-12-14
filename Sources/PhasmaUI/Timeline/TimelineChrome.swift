// OWNER: Timeline workstream. The panel's AppKit chrome: the toolbar (time readout, search, shy and
// motion-blur switches, the graph editor and its tools) and the footer (column sets). Buttons keep
// Aurora's always rules: icon buttons shrink to 90% and labelled ones to 97% while pressed (not under
// reduced motion), tint on hover, show a selected state, draw a focus ring after keyboard navigation (not after a click), and a disabled one
// says why in its help tag.
import AppKit
import PhasmaCore

/// A small toolbar button: an SF Symbol or a short title.
@MainActor
final class TimelineButton: NSButton {
    var isSelectedState = false { didSet { if isSelectedState != oldValue { needsDisplay = true } } }
    var onPress: (() -> Void)?
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var pressed = false { didSet { if pressed != oldValue { updatePress() } } }
    private let symbolName: String?

    init(symbol: String? = nil, title: String = "", help: String) {
        symbolName = symbol
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        toolTip = help
        setAccessibilityLabel(help)
        focusRingType = .exterior
        wantsLayer = true
        target = self
        action = #selector(pressedAction)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("created in code") }

    @objc private func pressedAction() { onPress?() }

    var preferredWidth: CGFloat {
        guard symbolName == nil else { return Theme.hitMin }
        let width = (title as NSString).size(withAttributes: [.font: Theme.nsLabelFont]).width
        return ceil(width) + Theme.space3 * 2
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressed = true
        super.mouseDown(with: event)
        pressed = false
    }

    private func updatePress() {
        guard let layer else { return }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let scale: CGFloat = pressed && !reduce ? (symbolName == nil ? 0.97 : 0.9) : 1
        layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer.position = CGPoint(x: frame.midX, y: frame.midY)
        CATransaction.begin()
        CATransaction.setAnimationDuration(Theme.dur1)
        layer.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        CATransaction.commit()
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        layer?.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer?.position = CGPoint(x: frame.midX, y: frame.midY)
    }

    override func draw(_ dirtyRect: NSRect) {
        let box = bounds.insetBy(dx: 1, dy: 2)
        let path = NSBezierPath(roundedRect: box, xRadius: Theme.radiusSmall, yRadius: Theme.radiusSmall)
        if !isEnabled {
            // Flat when disabled.
        } else if isSelectedState {
            Theme.NS.accent.withAlphaComponent(0.18).setFill()
            path.fill()
        } else if pressed {
            Theme.NS.fg.withAlphaComponent(0.12).setFill()
            path.fill()
        } else if hovering {
            Theme.NS.fg.withAlphaComponent(0.06).setFill()
            path.fill()
        }
        let color = !isEnabled ? Theme.NS.muted.withAlphaComponent(0.6) : isSelectedState ? Theme.NS.accent : Theme.NS.fg
        if let symbolName {
            let configuration = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
            guard let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: toolTip)?.withSymbolConfiguration(configuration) else { return }
            let tinted = NSImage(size: image.size, flipped: false) { rect in
                image.draw(in: rect)
                color.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: NSRect(x: bounds.midX - image.size.width / 2, y: bounds.midY - image.size.height / 2, width: image.size.width, height: image.size.height))
        } else {
            let attributes: [NSAttributedString.Key: Any] = [.font: Theme.nsLabelFont, .foregroundColor: color]
            let size = (title as NSString).size(withAttributes: attributes)
            (title as NSString).draw(at: NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2), withAttributes: attributes)
        }
    }

    override func drawFocusRingMask() {
        // Only after keyboard navigation, not after a click (`FocusVisibility`).
        guard FocusVisibility.showsRing(for: self) else { return }
        NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 2), xRadius: Theme.radiusSmall, yRadius: Theme.radiusSmall).fill()
    }

    override var focusRingMaskBounds: NSRect { bounds }
}

/// The toolbar above the outline and the time area.
@MainActor
final class TimelineToolbarView: NSView {
    weak var panel: TimelinePanelView?
    let timeReadout = NSTextField(labelWithString: "0:00:00:00")
    let frameReadout = NSTextField(labelWithString: "")
    let search = NSSearchField()
    let shyButton = TimelineButton(symbol: "eye.slash", help: "Hide shy layers")
    let motionBlurButton = TimelineButton(symbol: "circle.dotted.circle", help: "Enable motion blur for the composition")
    let graphButton = TimelineButton(symbol: "point.topleft.down.to.point.bottomright.curvepath", help: "Graph Editor (⇧F3)")
    let graphModeButton = TimelineButton(title: "Auto", help: "Choose the graph type")
    let fitSelectionButton = TimelineButton(symbol: "arrow.down.right.and.arrow.up.left", help: "Fit the selection to the view")
    let fitAllButton = TimelineButton(symbol: "arrow.up.left.and.arrow.down.right", help: "Fit all graphs to the view")
    let holdButton = TimelineButton(symbol: "square", help: "Convert the selected keys to Hold")
    let linearButton = TimelineButton(symbol: "diamond", help: "Convert the selected keys to Linear")
    let autoBezierButton = TimelineButton(symbol: "circle", help: "Convert the selected keys to Auto Bézier")
    let easeButton = TimelineButton(symbol: "hourglass", help: "Easy Ease (F9)")
    let easeInButton = TimelineButton(symbol: "arrow.down.right", help: "Easy Ease In (⇧F9)")
    let easeOutButton = TimelineButton(symbol: "arrow.up.right", help: "Easy Ease Out (⇧⌘F9)")
    private var graphTools: [TimelineButton] { [graphModeButton, fitSelectionButton, fitAllButton, holdButton, linearButton, autoBezierButton, easeButton, easeInButton, easeOutButton] }

    override init(frame: NSRect) {
        super.init(frame: frame)
        timeReadout.font = NSFont.monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        timeReadout.textColor = Theme.NS.accent
        timeReadout.toolTip = "The current time. Click to go to a time; ⌘-click to show frames or timecode."
        frameReadout.font = Theme.nsDataFont
        frameReadout.textColor = Theme.NS.muted
        search.placeholderString = "Search properties"
        search.font = Theme.nsLabelFont
        search.controlSize = .small
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(searchChanged)
        for view in [timeReadout, frameReadout, search, shyButton, motionBlurButton, graphButton] as [NSView] { addSubview(view) }
        for button in graphTools { addSubview(button) }
        shyButton.onPress = { [weak self] in self?.panel?.toggleHideShyLayers() }
        motionBlurButton.onPress = { [weak self] in self?.panel?.toggleCompositionMotionBlur() }
        graphButton.onPress = { [weak self] in self?.panel?.toggleGraphEditor(nil) }
        graphModeButton.onPress = { [weak self] in self?.showGraphModeMenu() }
        fitSelectionButton.onPress = { [weak self] in self?.panel?.fitGraph(selectionOnly: true) }
        fitAllButton.onPress = { [weak self] in self?.panel?.fitGraph(selectionOnly: false) }
        holdButton.onPress = { [weak self] in self?.panel?.applyEaseCommand(.hold) }
        linearButton.onPress = { [weak self] in self?.panel?.applyEaseCommand(.linear) }
        autoBezierButton.onPress = { [weak self] in self?.panel?.applyEaseCommand(.autoBezier) }
        easeButton.onPress = { [weak self] in self?.panel?.applyEaseCommand(.easyEase) }
        easeInButton.onPress = { [weak self] in self?.panel?.applyEaseCommand(.easyEaseIn) }
        easeOutButton.onPress = { [weak self] in self?.panel?.applyEaseCommand(.easyEaseOut) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("created in code") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let h = bounds.height
        let x = Theme.space3
        timeReadout.sizeToFit()
        timeReadout.frame = CGRect(x: x, y: (h - timeReadout.frame.height) / 2, width: max(timeReadout.frame.width, 96), height: timeReadout.frame.height)
        frameReadout.sizeToFit()
        frameReadout.frame = CGRect(x: timeReadout.frame.maxX + Theme.space2, y: (h - frameReadout.frame.height) / 2 + 1,
                                    width: max(frameReadout.frame.width, 72), height: frameReadout.frame.height)
        let outlineWidth = panel?.effectiveOutlineWidth ?? 600
        let searchWidth: CGFloat = 180
        search.frame = CGRect(x: max(frameReadout.frame.maxX + Theme.space3, outlineWidth - searchWidth - Theme.space2 - Theme.hitMin * 2 - Theme.space1),
                              y: (h - 22) / 2, width: searchWidth, height: 22)
        shyButton.frame = CGRect(x: search.frame.maxX + Theme.space1, y: (h - Theme.hitMin) / 2, width: Theme.hitMin, height: Theme.hitMin)
        motionBlurButton.frame = CGRect(x: shyButton.frame.maxX, y: shyButton.frame.minY, width: Theme.hitMin, height: Theme.hitMin)
        var right = bounds.width - Theme.space2
        graphButton.frame = CGRect(x: right - Theme.hitMin, y: (h - Theme.hitMin) / 2, width: Theme.hitMin, height: Theme.hitMin)
        right = graphButton.frame.minX - Theme.space2
        for button in graphTools.reversed() {
            let width = button.preferredWidth
            button.frame = CGRect(x: right - width, y: (h - Theme.hitMin) / 2, width: width, height: Theme.hitMin)
            right -= width
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.NS.surface.setFill()
        bounds.fill()
        Theme.NS.line.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    @objc private func searchChanged() { panel?.setSearch(search.stringValue) }

    func showTime(_ time: MediaTime, rate: FrameRate, frames: Bool) {
        let frame = rate.frameIndex(at: time)
        let text = frames ? String(format: "%05d", frame) : Timecode.string(forFrame: frame, rate: rate)
        if timeReadout.stringValue != text { timeReadout.stringValue = text }
        let detail = frames ? Timecode.string(forFrame: frame, rate: rate) : "\(frame) (\(ValueFormat.fixed(rate.fps, rate.denominator == 1 ? 0 : 2)) fps)"
        if frameReadout.stringValue != detail { frameReadout.stringValue = detail }
    }

    func refresh() {
        guard let panel else { return }
        let composition = panel.shownComposition
        shyButton.isSelectedState = composition?.hidesShyLayers ?? false
        motionBlurButton.isSelectedState = composition?.motionBlurEnabled ?? false
        graphButton.isSelectedState = panel.showsGraphEditor
        for button in [shyButton, motionBlurButton, graphButton] {
            button.isEnabled = composition != nil
        }
        shyButton.toolTip = composition == nil ? "There is no composition open." : "Hide shy layers"
        let hasKeys = !panel.shownSelection.keyframes.isEmpty
        for button in graphTools {
            button.isHidden = !panel.showsGraphEditor
            if button !== graphModeButton && button !== fitAllButton { button.isEnabled = hasKeys }
        }
        graphModeButton.title = panel.graphMode == .auto ? "Auto" : panel.graphMode == .value ? "Value" : "Speed"
        for button in [holdButton, linearButton, autoBezierButton, easeButton, easeInButton, easeOutButton, fitSelectionButton] where !hasKeys {
            button.toolTip = "Select keyframes first."
        }
        if hasKeys {
            holdButton.toolTip = "Convert the selected keys to Hold"
            linearButton.toolTip = "Convert the selected keys to Linear"
            autoBezierButton.toolTip = "Convert the selected keys to Auto Bézier"
            easeButton.toolTip = "Easy Ease (F9)"
            easeInButton.toolTip = "Easy Ease In (⇧F9)"
            easeOutButton.toolTip = "Easy Ease Out (⇧⌘F9)"
            fitSelectionButton.toolTip = "Fit the selection to the view"
        }
        showTime(panel.currentTime, rate: panel.rate, frames: panel.showsFrames)
        timeReadout.isHidden = composition == nil
        frameReadout.isHidden = composition == nil
        needsLayout = true
        needsDisplay = true
        for button in graphTools + [shyButton, motionBlurButton, graphButton] { button.needsDisplay = true }
    }

    private func showGraphModeMenu() {
        guard let panel else { return }
        let menu = NSMenu()
        for mode in GraphMode.allCases {
            let item = NSMenuItem(title: mode.name, action: #selector(chooseMode(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = mode.rawValue
            item.state = panel.graphMode == mode ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: graphModeButton.frame.minX, y: graphModeButton.frame.maxY), in: self)
    }

    @objc private func chooseMode(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let mode = GraphMode(rawValue: raw) else { return }
        panel?.graphMode = mode
        refresh()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard timeReadout.frame.insetBy(dx: -4, dy: -4).contains(point), let panel else { return super.mouseDown(with: event) }
        if event.modifierFlags.contains(.command) { panel.showsFrames.toggle() } else { panel.beginGoToTime() }
    }
}

/// The footer under the outline: which column sets show.
@MainActor
final class TimelineFooterView: NSView {
    weak var panel: TimelinePanelView?
    let switches = TimelineButton(title: "Switches", help: "Show the switches columns (F4 toggles switches and modes)")
    let modes = TimelineButton(title: "Modes", help: "Show the blend mode and track matte columns")
    let parent = TimelineButton(title: "Parent", help: "Show the parent column")
    let timing = TimelineButton(title: "In/Out", help: "Show the In, Out, Duration and Stretch columns")
    let sourceName = TimelineButton(title: "Source Name", help: "Show source names instead of layer names")

    override init(frame: NSRect) {
        super.init(frame: frame)
        for button in [switches, modes, parent, timing, sourceName] { addSubview(button) }
        switches.onPress = { [weak self] in self?.panel?.columns.showsSwitches.toggle() }
        modes.onPress = { [weak self] in self?.panel?.columns.showsModes.toggle() }
        parent.onPress = { [weak self] in self?.panel?.columns.showsParent.toggle() }
        timing.onPress = { [weak self] in self?.panel?.columns.showsTiming.toggle() }
        sourceName.onPress = { [weak self] in self?.panel?.showsSourceNames.toggle(); self?.refresh() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("created in code") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        var x = Theme.space1
        for button in [switches, modes, parent, timing, sourceName] {
            let width = button.preferredWidth
            button.frame = CGRect(x: x, y: 0, width: width, height: bounds.height)
            x += width
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.NS.surface.setFill()
        bounds.fill()
        Theme.NS.line.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }

    func refresh() {
        guard let panel else { return }
        switches.isSelectedState = panel.columns.showsSwitches
        modes.isSelectedState = panel.columns.showsModes
        parent.isSelectedState = panel.columns.showsParent
        timing.isSelectedState = panel.columns.showsTiming
        sourceName.isSelectedState = panel.showsSourceNames
        needsLayout = true
    }
}
