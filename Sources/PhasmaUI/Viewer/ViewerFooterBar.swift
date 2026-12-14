// OWNER: Viewer workstream. The bar under the picture: zoom and resolution menus, the current time,
// and the view toggles (transparency, safe margins, grid, guides, rulers, layer controls, paths) and
// the snapshot buttons. AppKit, so the time readout follows the playhead without SwiftUI.
import AppKit
import PhasmaCore
import PhasmaEngine

/// An icon-only toggle in the footer: SF Symbol, shrinks to 90% while pressed (Aurora), tints when on.
@MainActor
final class ViewerIconButton: NSButton {
    var isOnState = false { didSet { updateTint() } }

    convenience init(symbol: String, label: String, target: AnyObject?, action: Selector) {
        self.init(frame: NSRect(x: 0, y: 0, width: Theme.hitMin, height: Theme.hitMin))
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        imagePosition = .imageOnly
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        self.target = target
        self.action = action
        toolTip = label
        setAccessibilityLabel(label)
        wantsLayer = true
        layer?.cornerRadius = Theme.radiusSmall
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: Theme.hitMin).isActive = true
        heightAnchor.constraint(equalToConstant: Theme.hitMin).isActive = true
        focusRingType = .default
        updateTint()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateTint()
    }

    /// The ring shows after keyboard navigation, not after a click (`FocusVisibility`).
    override func drawFocusRingMask() {
        guard FocusVisibility.showsRing(for: self) else { return }
        super.drawFocusRingMask()
    }

    private func updateTint() {
        contentTintColor = isOnState ? Theme.NS.accent : Theme.NS.fg
        layer?.backgroundColor = isOnState ? Theme.NS.accent.cgColor(in: effectiveAppearance).copy(alpha: 0.18) : .clear
        setAccessibilityValue(isOnState ? "On" : "Off")
    }

    override func mouseDown(with event: NSEvent) {
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !reduce, let layer {
            layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            layer.position = CGPoint(x: frame.midX, y: frame.midY)
            layer.setAffineTransform(CGAffineTransform(scaleX: 0.9, y: 0.9))
        }
        super.mouseDown(with: event)
        layer?.setAffineTransform(.identity)
    }
}

@MainActor
final class ViewerFooterBar: NSView {
    let zoomMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    let resolutionMenu = NSPopUpButton(frame: .zero, pullsDown: false)
    let timeLabel = NSTextField(labelWithString: "0:00:00:00")
    private(set) var toggles: [String: ViewerIconButton] = [:]
    private let stack = NSStackView()

    /// (identifier, symbol, command) for every toggle, in order. Each sends its command up the
    /// responder chain, exactly as the View menu item does; the tooltip names the shortcut.
    static let toggleSpecs: [(String, String, Command)] = [
        ("transparency", "checkerboard.rectangle", .toggleTransparencyGrid),
        ("safe", "rectangle.dashed", .toggleSafeMargins),
        ("grid", "grid", .toggleGrid),
        ("guides", "squareshape.split.2x2.dotted", .toggleGuides),
        ("rulers", "ruler", .toggleRulers),
        ("controls", "square.on.square.dashed", .toggleLayerControls),
        ("paths", "point.topleft.down.to.point.bottomright.curvepath", .togglePaths),
    ]

    /// "Guides (⌘;)": a command's title with its shortcut, for tooltips.
    static func help(_ command: Command, _ title: String? = nil) -> String {
        let name = title ?? command.title
        return command.shortcut.map { "\(name) (\($0.display))" } ?? name
    }

    init(target: AnyObject) {
        super.init(frame: .zero)
        wantsLayer = true
        zoomMenu.controlSize = .small
        zoomMenu.font = Theme.Viewer.readoutFont
        zoomMenu.target = target
        zoomMenu.action = #selector(CompositionViewerView.chooseZoom(_:))
        zoomMenu.setAccessibilityLabel("Magnification")
        zoomMenu.toolTip = "Magnification (⌘+ and ⌘− step, ⇧/ fits)"
        resolutionMenu.controlSize = .small
        resolutionMenu.font = Theme.Viewer.readoutFont
        resolutionMenu.target = target
        resolutionMenu.action = #selector(CompositionViewerView.chooseResolution(_:))
        resolutionMenu.setAccessibilityLabel("Resolution")
        resolutionMenu.toolTip = "Preview resolution"
        for resolution in PreviewResolution.allCases {
            resolutionMenu.addItem(withTitle: Self.name(resolution))
            resolutionMenu.lastItem?.representedObject = resolution.rawValue
        }
        timeLabel.font = Theme.Viewer.readoutFont
        timeLabel.textColor = Theme.NS.fg
        timeLabel.setAccessibilityLabel("Current time")
        timeLabel.toolTip = "Current time"

        stack.orientation = .horizontal
        stack.spacing = Theme.space1
        stack.edgeInsets = NSEdgeInsets(top: 0, left: Theme.space2, bottom: 0, right: Theme.space2)
        stack.alignment = .centerY
        stack.addArrangedSubview(zoomMenu)
        stack.addArrangedSubview(resolutionMenu)
        stack.addArrangedSubview(timeLabel)
        stack.setCustomSpacing(Theme.space3, after: resolutionMenu)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        stack.addArrangedSubview(spacer)
        for (id, symbol, command) in Self.toggleSpecs {
            let button = ViewerIconButton(symbol: symbol, label: command.title, target: nil, action: command.selector)
            button.toolTip = Self.help(command)
            toggles[id] = button
            stack.addArrangedSubview(button)
        }
        let snap = ViewerIconButton(symbol: "camera", label: Command.takeSnapshot.title, target: nil, action: Command.takeSnapshot.selector)
        snap.toolTip = Self.help(.takeSnapshot)
        let show = ViewerIconButton(symbol: "photo", label: Command.showSnapshot.title, target: nil, action: Command.showSnapshot.selector)
        show.toolTip = Self.help(.showSnapshot)
        toggles["showSnapshot"] = show
        stack.setCustomSpacing(Theme.space3, after: toggles["paths"]!)
        stack.addArrangedSubview(snap)
        stack.addArrangedSubview(show)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("ViewerFooterBar is created in code") }

    override var isFlipped: Bool { true }

    static func name(_ resolution: PreviewResolution) -> String {
        switch resolution {
        case .auto: "Auto"
        case .full: "Full"
        case .half: "Half"
        case .third: "Third"
        case .quarter: "Quarter"
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(Theme.Viewer.footerBackground.cgColor(in: effectiveAppearance))
        ctx.fill(bounds)
        ctx.setFillColor(Theme.NS.line.cgColor(in: effectiveAppearance))
        ctx.fill(CGRect(x: 0, y: 0, width: bounds.width, height: 1))
    }

    private var shownZoom: (zoom: ViewerZoom, percent: Double)?

    /// Rebuilds the zoom menu around the current zoom (only when it changed: rebuilding a pop-up's
    /// items is the costliest thing a drag could otherwise do here).
    func updateZoom(_ zoom: ViewerZoom, percent: Double) {
        if let shown = shownZoom, shown.zoom == zoom, abs(shown.percent - percent) < 1e-6 { return }
        shownZoom = (zoom, percent)
        zoomMenu.removeAllItems()
        func label(_ p: Double) -> String {
            let v = p * 100
            return v >= 10 || v == v.rounded() ? "\(Int(v.rounded()))%" : String(format: "%.1f%%", v)
        }
        zoomMenu.addItem(withTitle: "Fit")
        zoomMenu.lastItem?.representedObject = "fit"
        zoomMenu.addItem(withTitle: "Fit up to 100%")
        zoomMenu.lastItem?.representedObject = "fit100"
        zoomMenu.menu?.addItem(.separator())
        for step in Viewport.steps {
            zoomMenu.addItem(withTitle: label(step))
            zoomMenu.lastItem?.representedObject = step
        }
        switch zoom {
        case .fit:
            zoomMenu.selectItem(at: 0)
            zoomMenu.item(at: 0)?.title = "Fit (\(label(percent)))"
        case .fitUpTo100:
            zoomMenu.selectItem(at: 1)
            zoomMenu.item(at: 1)?.title = "Fit up to 100% (\(label(percent)))"
        case .percent(let p):
            if let index = zoomMenu.itemArray.firstIndex(where: { ($0.representedObject as? Double).map { abs($0 - p) < 1e-4 } ?? false }) {
                zoomMenu.selectItem(at: index)
            } else {
                zoomMenu.addItem(withTitle: label(p))
                zoomMenu.lastItem?.representedObject = p
                zoomMenu.select(zoomMenu.lastItem)
            }
        }
    }

    func updateResolution(_ resolution: PreviewResolution) {
        if let index = resolutionMenu.itemArray.firstIndex(where: { ($0.representedObject as? String) == resolution.rawValue }) {
            resolutionMenu.selectItem(at: index)
        }
    }

    func updateToggles(_ state: ViewerState, showingSnapshot: Bool, hasSnapshot: Bool) {
        toggles["showSnapshot"]?.isEnabled = hasSnapshot
        toggles["showSnapshot"]?.toolTip = hasSnapshot ? Self.help(.showSnapshot, showingSnapshot ? "Hide Snapshot" : "Show Snapshot")
            : "Take a snapshot first (⇧F5)."
        toggles["transparency"]?.isOnState = state.showsTransparencyGrid
        toggles["safe"]?.isOnState = state.showsSafeMargins
        toggles["grid"]?.isOnState = state.showsGrid
        toggles["guides"]?.isOnState = state.showsGuides
        toggles["rulers"]?.isOnState = state.showsRulers
        toggles["controls"]?.isOnState = state.showsLayerControls
        toggles["paths"]?.isOnState = state.showsPaths
        toggles["showSnapshot"]?.isOnState = showingSnapshot
    }
}
