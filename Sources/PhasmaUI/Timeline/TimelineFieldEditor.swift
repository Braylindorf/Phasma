// OWNER: Timeline workstream. Editing text in place: a layer's name (Return or double-click), a typed value
// (click a field; Tab and ⇧Tab move between fields and rows), a time (the In/Out/Duration columns, the
// time readout), a marker's comment, and an expression (a multi-line editor in the expression row). While
// it is open the field is first responder, so typing never triggers a reveal or tool shortcut.
import AppKit
import PhasmaCore

@MainActor
final class TimelineFieldEditor: NSObject, NSTextFieldDelegate, NSTextViewDelegate {
    enum Part: Hashable {
        case name
        case value(Int)
        case timing(Int)
        case expression
        case marker(UUID)
        case goToTime
    }

    struct Target: Hashable {
        var row: TimelineRow.ID?
        var part: Part
    }

    weak var panel: TimelinePanelView?
    private(set) var target: Target?
    private let field = NSTextField()
    private let scroll = NSScrollView()
    private let textView = NSTextView()
    private var onCommit: ((String) -> Void)?
    private var frameProvider: (() -> CGRect?)?
    private var isMultiline = false

    override init() {
        super.init()
        field.font = Theme.nsFieldFont
        field.focusRingType = .exterior
        field.bezelStyle = .roundedBezel
        field.delegate = self
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        textView.font = Theme.nsFieldFont
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.delegate = self
        textView.textContainerInset = NSSize(width: 4, height: 2)
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.focusRingType = .exterior
    }

    var isActive: Bool { target != nil }

    func isEditing(row: TimelineRow, part: Part) -> Bool { target == Target(row: row.id, part: part) }

    /// Opens the editor over `frame()` (panel coordinates; asked again whenever the panel scrolls).
    func begin(_ target: Target, text: String, multiline: Bool = false, frame: @escaping () -> CGRect?, commit: @escaping (String) -> Void) {
        finish(commit: true)
        guard let panel, let rect = frame() else { return }
        self.target = target
        onCommit = commit
        frameProvider = frame
        isMultiline = multiline
        if multiline {
            textView.string = text
            scroll.frame = rect
            textView.frame = CGRect(origin: .zero, size: rect.size)
            textView.minSize = NSSize(width: 0, height: rect.height)
            textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            textView.isVerticallyResizable = true
            textView.textContainer?.widthTracksTextView = true
            panel.addSubview(scroll)
            panel.window?.makeFirstResponder(textView)
            textView.selectAll(nil)
        } else {
            field.stringValue = text
            field.frame = rect
            panel.addSubview(field)
            panel.window?.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
        }
        panel.requestFrames()
    }

    /// Follows a scroll or zoom.
    func reposition() {
        guard target != nil, let rect = frameProvider?() else { return }
        if isMultiline { scroll.frame = rect } else { field.frame = rect }
    }

    func commit() { finish(commit: true) }
    func cancel() { finish(commit: false) }

    private func finish(commit: Bool) {
        guard target != nil else { return }
        let text = isMultiline ? textView.string : field.stringValue
        let action = onCommit
        target = nil
        onCommit = nil
        frameProvider = nil
        let hadFocus = field.currentEditor() != nil || panel?.window?.firstResponder === textView
        field.removeFromSuperview()
        scroll.removeFromSuperview()
        if hadFocus, let input = panel?.inputView { panel?.window?.makeFirstResponder(input) }
        if commit { action?(text) }
        panel?.requestFrames()
    }

    // MARK: Keys

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            commit()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            cancel()
            return true
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            let from = target
            commit()
            if let from { panel?.advanceField(from: from, backward: selector == #selector(NSResponder.insertBacktab(_:))) }
            return true
        default:
            return false
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        // Clicking elsewhere commits, as a Mac text field does.
        if target != nil, !isMultiline { commit() }
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard textView === self.textView else { return false }
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            cancel()
            return true
        case #selector(NSResponder.insertNewline(_:)) where NSEvent.modifierFlags.contains(.command) || NSApp.currentEvent?.keyCode == 76:
            // ⌘Return or the keypad's Enter applies the expression; Return adds a line.
            commit()
            return true
        default:
            return false
        }
    }

    func textDidEndEditing(_ notification: Notification) {
        if target != nil, isMultiline { commit() }
    }
}
