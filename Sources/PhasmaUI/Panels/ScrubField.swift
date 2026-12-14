// OWNER: Shell workstream (W8). The scrubbable number (After Effects' "hot text"): drag left or right to
// change the value (⇧ ten times faster, ⌘ ten times finer), click to type a value, ↑/↓ to nudge while
// typing. AppKit, so a scrub re-renders nothing but this field. Its owner supplies what a drag and a typed
// value do (`ParameterEditor` for the Effect Controls).
import AppKit
import Observation
import PhasmaCore
import SwiftUI

@MainActor
final class ScrubFieldView: NSView, NSTextFieldDelegate {
    var text = "" { didSet { if text != oldValue { needsDisplay = true; setAccessibilityValue(text) } } }
    var isMixed = false { didSet { if isMixed != oldValue { needsDisplay = true } } }
    var isEnabled = true { didSet { needsDisplay = true } }
    /// Units per point of drag.
    var step: Double = 1
    var onBegin: (() -> Void)?
    /// The total drag so far, in the value's units.
    var onDrag: ((Double) -> Void)?
    var onEnd: (() -> Void)?
    var onCancel: (() -> Void)?
    /// A typed value (the raw text; the owner parses it, with units).
    var onType: ((String) -> Void)?
    /// The text to start typing from.
    var editText: (() -> String)?

    /// When set, the field follows this (text, mixed) itself, observing what it reads, so a changing
    /// value redraws this field without re-evaluating any SwiftUI view.
    var source: (() -> (String, Bool))? {
        didSet { if source != nil, !isTracking { track() } }
    }
    private var isTracking = false

    private func track() {
        guard let source else { isTracking = false; return }
        isTracking = true
        let (text, mixed) = withObservationTracking { source() } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.track() } }
        }
        self.text = text
        self.isMixed = mixed
    }

    private var downPoint: NSPoint?
    private var dragging = false
    private var accumulated: Double = 0
    private var editor: NSTextField?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.incrementor)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("ScrubFieldView is created in code") }

    override var acceptsFirstResponder: Bool { isEnabled }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        guard showsFocusRing else { return }
        NSBezierPath(roundedRect: bounds, xRadius: Theme.radiusSmall, yRadius: Theme.radiusSmall).fill()
    }
    /// True when the focus ring is drawn: focused, not typing, and the window shows rings (after
    /// keyboard navigation, not after a click — `FocusVisibility`). The field typed in keeps the
    /// system's ring while typing, as macOS text fields do.
    var showsFocusRing: Bool { editor == nil && FocusVisibility.showsRing(for: self) }
    override var intrinsicContentSize: NSSize { NSSize(width: Theme.scrubFieldWidth, height: 20) }

    override func resetCursorRects() {
        if isEnabled && editor == nil { addCursorRect(bounds, cursor: .resizeLeftRight) }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard editor == nil else { return }
        let shown = isMixed ? "—" : text
        let color = !isEnabled ? Theme.NS.muted : (isMixed ? Theme.NS.muted : Theme.NS.accent)
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.nsFieldFont, .foregroundColor: color]
        let string = NSAttributedString(string: shown, attributes: attributes)
        let size = string.size()
        string.draw(at: NSPoint(x: 2, y: (bounds.height - size.height) / 2))
        if isEnabled && !isMixed {
            // A dotted underline marks the value as draggable, as After Effects' hot text does.
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 2, y: (bounds.height - size.height) / 2 + 1))
            path.line(to: NSPoint(x: 2 + min(size.width, bounds.width - 4), y: (bounds.height - size.height) / 2 + 1))
            path.lineWidth = 1
            path.setLineDash([1, 2], count: 2, phase: 0)
            color.withAlphaComponent(0.6).setStroke()
            path.stroke()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        downPoint = event.locationInWindow
        dragging = false
        accumulated = 0
    }

    override func mouseDragged(with event: NSEvent) {
        guard isEnabled, let downPoint else { return }
        let dx = event.locationInWindow.x - downPoint.x
        if !dragging {
            guard abs(dx) >= 2 else { return }
            dragging = true
            onBegin?()
            NSCursor.resizeLeftRight.push()
        }
        let mods = event.modifierFlags
        let factor = mods.contains(.shift) ? 10.0 : (mods.contains(.command) ? 0.1 : 1.0)
        accumulated += Double(event.deltaX) * step * factor
        onDrag?(accumulated)
    }

    override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        if dragging {
            NSCursor.pop()
            onEnd?()
        } else {
            beginTyping()
        }
        dragging = false
        downPoint = nil
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76, 49: beginTyping() // Return, Enter, Space
        case 126, 125: // ↑ ↓ nudge
            let factor = event.modifierFlags.contains(.shift) ? 10.0 : 1.0
            onBegin?()
            onDrag?((event.keyCode == 126 ? 1 : -1) * step * factor)
            onEnd?()
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if dragging { NSCursor.pop(); dragging = false; onCancel?() }
    }

    func beginTyping() {
        guard editor == nil, let window else { return }
        let field = NSTextField(frame: bounds.insetBy(dx: -2, dy: -1))
        field.font = Theme.nsFieldFont
        field.stringValue = editText?() ?? text
        field.isBordered = true
        field.bezelStyle = .roundedBezel
        field.focusRingType = .default
        field.delegate = self
        field.target = self
        field.action = #selector(commitTyping(_:))
        addSubview(field)
        editor = field
        window.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
        needsDisplay = true
        window.invalidateCursorRects(for: self)
    }

    @objc private func commitTyping(_ sender: NSTextField) {
        let value = sender.stringValue
        endTyping()
        onType?(value)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            endTyping()
            return true
        }
        if selector == #selector(NSResponder.insertTab(_:)) || selector == #selector(NSResponder.insertBacktab(_:)) {
            if let field = editor { commitTyping(field) }
            return false
        }
        return false
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = editor else { return }
        let value = field.stringValue
        endTyping()
        if value != (editText?() ?? text) { onType?(value) }
    }

    private func endTyping() {
        guard let field = editor else { return }
        editor = nil
        field.delegate = nil
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }
}

/// SwiftUI wrapper. The closures are refreshed on every update; the text is drawn by AppKit.
struct ScrubField: NSViewRepresentable {
    var text: String
    var isMixed = false
    /// Instead of `text`/`isMixed`: the field reads (and observes) its value itself.
    var source: (() -> (String, Bool))? = nil
    var isEnabled = true
    var step: Double = 1
    var accessibilityLabel: String
    var editText: () -> String
    var onBegin: () -> Void
    var onDrag: (Double) -> Void
    var onEnd: () -> Void
    var onCancel: () -> Void = {}
    var onType: (String) -> Void

    func makeNSView(context: Context) -> ScrubFieldView {
        let view = ScrubFieldView()
        view.setAccessibilityLabel(accessibilityLabel)
        return view
    }

    func updateNSView(_ view: ScrubFieldView, context: Context) {
        if let source {
            view.source = source
        } else {
            view.text = text
            view.isMixed = isMixed
        }
        view.isEnabled = isEnabled
        view.step = step
        view.editText = editText
        view.onBegin = onBegin
        view.onDrag = onDrag
        view.onEnd = onEnd
        view.onCancel = onCancel
        view.onType = onType
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ScrubFieldView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? Theme.scrubFieldWidth, height: 20)
    }
}
