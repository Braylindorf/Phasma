// OWNER: Viewer workstream. The input side of editing text in place: a transparent view that is first
// responder while a text layer is edited and speaks `NSTextInputClient`, so input methods, dictation,
// marked text and the standard editing keys work. It draws nothing (the overlay draws the caret and
// selection from `TextLayout`, the renderer draws the glyphs) and lets the mouse through to the
// overlay. Adapted from Chroma's InlineTextView (same owner).
import AppKit
import PhasmaCore

@MainActor
final class TextInputView: NSView, @preconcurrency NSTextInputClient {
    weak var controller: ViewerController?
    /// Layer pixels → this view's points, for the input method's candidate window.
    var layerToView: () -> Affine2 = { .identity }

    private var text: TextEditController? { controller?.textController }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { text != nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Told when this view gains (true) or loses (false) the keys, for the caret's blink.
    var onFocusChange: ((Bool) -> Void)?
    /// True while editing ends because the keys are going elsewhere: whoever receives them keeps them.
    private(set) var isReleasingFocus = false

    override func resignFirstResponder() -> Bool {
        if text != nil, let window, let controller {
            // Focus moving elsewhere ends the edit (one undo step), unless the press that moved it is
            // on the picture (the viewer decides) or on the Character and Paragraph panels, which
            // format the selected characters and so need the edit and its range to stay.
            switch TextEditingFocus.pendingPress(in: window) {
            case .stage, .formatting: break
            case .elsewhere, nil:
                isReleasingFocus = true
                controller.endTextEditing(commit: true)
                isReleasingFocus = false
            }
        }
        controller?.caretVisible = false
        controller?.refresh()
        onFocusChange?(false)
        return true
    }

    override func becomeFirstResponder() -> Bool {
        controller?.caretVisible = true
        controller?.refresh()
        onFocusChange?(true)
        return true
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        guard let text else { return super.keyDown(with: event) }
        let flags = event.modifierFlags.intersection([.shift, .command, .option, .control])
        if !hasMarkedText() {
            // Escape and the keypad's Enter commit (Return types a line break), as After Effects does.
            if event.keyCode == 53 || event.keyCode == 76 || (event.keyCode == 36 && flags.contains(.command)) {
                controller?.endTextEditing(commit: true)
                return
            }
        }
        _ = text
        if inputContext?.handleEvent(event) != true { interpretKeyEvents([event]) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let text, window?.firstResponder === self, event.type == .keyDown else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.shift, .command, .option, .control])
        guard flags.contains(.command) else { return false }
        if event.keyCode == 36 || event.keyCode == 76 { controller?.endTextEditing(commit: true); return true }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "a": text.selectAll(); return true
        case "c": copy(nil); return true
        case "x": cut(nil); return true
        case "v": paste(nil); return true
        case "z":
            if flags.contains(.shift) { text.redo() } else { text.undo() }
            return true
        default: return false
        }
    }

    /// Standard key bindings arrive here; unknown commands are swallowed so they never reach tools.
    override func doCommand(by selector: Selector) {
        if responds(to: selector) { perform(selector, with: nil) }
    }

    override func insertNewline(_ sender: Any?) { text?.insert("\n") }
    override func insertLineBreak(_ sender: Any?) { text?.insert("\n") }
    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) { text?.insert("\n") }
    override func insertTab(_ sender: Any?) { text?.insert("\t") }
    override func cancelOperation(_ sender: Any?) { controller?.endTextEditing(commit: true) }
    override func deleteBackward(_ sender: Any?) { text?.deleteBackward() }
    override func deleteBackwardByDecomposingPreviousCharacter(_ sender: Any?) { text?.deleteBackward() }
    override func deleteWordBackward(_ sender: Any?) { text?.deleteBackward(word: true) }
    override func deleteToBeginningOfLine(_ sender: Any?) { text?.deleteBackward(toLineStart: true) }
    override func deleteForward(_ sender: Any?) { text?.deleteForward() }
    override func deleteWordForward(_ sender: Any?) { text?.deleteForward(word: true) }
    override func moveLeft(_ sender: Any?) { text?.move(.left, extend: false) }
    override func moveRight(_ sender: Any?) { text?.move(.right, extend: false) }
    override func moveUp(_ sender: Any?) { text?.move(.up, extend: false) }
    override func moveDown(_ sender: Any?) { text?.move(.down, extend: false) }
    override func moveWordLeft(_ sender: Any?) { text?.move(.wordLeft, extend: false) }
    override func moveWordRight(_ sender: Any?) { text?.move(.wordRight, extend: false) }
    override func moveToBeginningOfLine(_ sender: Any?) { text?.move(.lineStart, extend: false) }
    override func moveToEndOfLine(_ sender: Any?) { text?.move(.lineEnd, extend: false) }
    override func moveToLeftEndOfLine(_ sender: Any?) { text?.move(.lineStart, extend: false) }
    override func moveToRightEndOfLine(_ sender: Any?) { text?.move(.lineEnd, extend: false) }
    override func moveToBeginningOfDocument(_ sender: Any?) { text?.move(.documentStart, extend: false) }
    override func moveToEndOfDocument(_ sender: Any?) { text?.move(.documentEnd, extend: false) }
    override func moveLeftAndModifySelection(_ sender: Any?) { text?.move(.left, extend: true) }
    override func moveRightAndModifySelection(_ sender: Any?) { text?.move(.right, extend: true) }
    override func moveUpAndModifySelection(_ sender: Any?) { text?.move(.up, extend: true) }
    override func moveDownAndModifySelection(_ sender: Any?) { text?.move(.down, extend: true) }
    override func moveWordLeftAndModifySelection(_ sender: Any?) { text?.move(.wordLeft, extend: true) }
    override func moveWordRightAndModifySelection(_ sender: Any?) { text?.move(.wordRight, extend: true) }
    override func moveToBeginningOfLineAndModifySelection(_ sender: Any?) { text?.move(.lineStart, extend: true) }
    override func moveToEndOfLineAndModifySelection(_ sender: Any?) { text?.move(.lineEnd, extend: true) }
    override func moveToLeftEndOfLineAndModifySelection(_ sender: Any?) { text?.move(.lineStart, extend: true) }
    override func moveToRightEndOfLineAndModifySelection(_ sender: Any?) { text?.move(.lineEnd, extend: true) }
    override func moveToBeginningOfDocumentAndModifySelection(_ sender: Any?) { text?.move(.documentStart, extend: true) }
    override func moveToEndOfDocumentAndModifySelection(_ sender: Any?) { text?.move(.documentEnd, extend: true) }
    override func selectAll(_ sender: Any?) { text?.selectAll() }

    @objc func undo(_ sender: Any?) { text?.undo() }
    @objc func redo(_ sender: Any?) { text?.redo() }

    @objc func copy(_ sender: Any?) {
        guard let text, !text.selection.isEmpty else { return }
        let piece = (text.string as NSString).substring(with: NSRange(location: text.selection.lowerBound, length: text.selection.count))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(piece, forType: .string)
    }

    @objc func cut(_ sender: Any?) {
        copy(sender)
        guard let text, !text.selection.isEmpty else { return }
        text.replace(text.selection, with: "")
    }

    @objc func paste(_ sender: Any?) {
        guard let text, let string = NSPasteboard.general.string(forType: .string) else { return }
        text.insert(string)
    }

    // MARK: NSTextInputClient

    private func plain(_ string: Any) -> String { (string as? NSAttributedString)?.string ?? (string as? String) ?? "" }

    func insertText(_ string: Any, replacementRange: NSRange) {
        guard let text else { return }
        let s = plain(string)
        if replacementRange.location != NSNotFound {
            text.markedRange = nil
            text.replace(text.clampRange(replacementRange), with: s)
        } else {
            text.insert(s)
        }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        text?.setMarked(plain(string), selectedRange: selectedRange, replacementRange: replacementRange)
    }

    func unmarkText() { text?.unmark() }

    func selectedRange() -> NSRange {
        guard let r = text?.selection else { return NSRange(location: NSNotFound, length: 0) }
        return NSRange(location: r.lowerBound, length: r.count)
    }

    func markedRange() -> NSRange {
        guard let r = text?.markedRange else { return NSRange(location: NSNotFound, length: 0) }
        return NSRange(location: r.lowerBound, length: r.count)
    }

    func hasMarkedText() -> Bool { text?.markedRange != nil }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard let text else { return nil }
        let r = text.clampRange(range)
        actualRange?.pointee = NSRange(location: r.lowerBound, length: r.count)
        return NSAttributedString(string: (text.string as NSString).substring(with: NSRange(location: r.lowerBound, length: r.count)))
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let text, let window else { return .zero }
        let r = text.clampRange(range)
        actualRange?.pointee = NSRange(location: r.lowerBound, length: r.count)
        let local = text.layout.selectionRects(for: r).first ?? text.layout.caret(at: r.lowerBound, style: text.document.style)
        let toView = layerToView()
        let corners = local.corners.map { CGPoint(toView.apply($0)) }
        let xs = corners.map(\.x), ys = corners.map(\.y)
        let inView = CGRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: max((xs.max() ?? 0) - (xs.min() ?? 0), 1),
                            height: (ys.max() ?? 0) - (ys.min() ?? 0))
        return window.convertToScreen(convert(inView, to: nil))
    }

    func characterIndex(for point: NSPoint) -> Int {
        guard let text, let window else { return NSNotFound }
        let inView = convert(window.convertPoint(fromScreen: point), from: nil)
        return text.index(at: layerToView().inverse.apply(inView.vec))
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { text != nil }
    override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
    override func accessibilityLabel() -> String? { "Text layer" }
    override func accessibilityValue() -> Any? { text?.string }
}

/// While text is being typed in place, plain keys are the text's, not the menu bar's single-key
/// shortcuts (V, P, Space…): `TypingKeys` hands them straight here.
extension TextInputView: TypingResponder {
    var isTyping: Bool { text != nil }
}

/// Where in-place text editing meets the rest of the window. Every pointer press in a window is
/// reported here before AppKit dispatches it (`WindowInput`): a press anywhere but the picture and the
/// Character and Paragraph panels commits the text being edited first, so the clicked thing then
/// happens at once on the committed project (no swallowed click). A press on the picture is the
/// viewer's own (`ViewerController.textMouseDown`: a click away from the text ends the edit).
@MainActor
enum TextEditingFocus {
    /// What a press lands on, as far as text editing is concerned.
    enum Region: Equatable {
        /// The picture of a viewer that is editing text.
        case stage
        /// A view that formats the edited characters (the Character and Paragraph panels).
        case formatting
        case elsewhere
    }

    private static let editors = NSHashTable<CompositionViewerView>.weakObjects()
    private static let formattingViews = NSHashTable<NSView>.weakObjects()
    private static var press: (window: ObjectIdentifier, location: CGPoint, generation: Int)?
    private static var generation = 0

    static func editingDidBegin(in viewer: CompositionViewerView) { editors.add(viewer) }
    static func editingDidEnd(in viewer: CompositionViewerView) { editors.remove(viewer) }

    /// Marks `view`'s area as formatting the edited text: a press there keeps the edit and its range.
    static func addFormattingRegion(_ view: NSView) { formattingViews.add(view) }
    static func removeFormattingRegion(_ view: NSView) { formattingViews.remove(view) }

    /// A pointer press at `location` (window coordinates) is about to be dispatched in `window`.
    static func pointerWillPress(at location: CGPoint, in window: NSWindow) {
        generation += 1
        let mine = generation
        press = (ObjectIdentifier(window), location, mine)
        // The press is "being dispatched" until the main queue turns over.
        DispatchQueue.main.async { if press?.generation == mine { press = nil } }
        for viewer in editors.allObjects where viewer.window === window && viewer.controller.textController != nil {
            if region(at: location, in: window, editor: viewer) == .elsewhere { viewer.endTextEditingForPress() }
        }
    }

    /// Forgets the press being dispatched (tests, between presses they make by hand).
    static func clearPendingPress() { press = nil }

    /// Where the press being dispatched in `window` landed (nil when no press is being dispatched:
    /// focus moved by a key or by the app).
    static func pendingPress(in window: NSWindow) -> Region? {
        if let press, press.window == ObjectIdentifier(window) {
            return region(at: press.location, in: window, editor: editors.allObjects.first { $0.window === window })
        }
        if let event = NSApp?.currentEvent, event.window === window,
           [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) {
            return region(at: event.locationInWindow, in: window, editor: editors.allObjects.first { $0.window === window })
        }
        return nil
    }

    static func region(at location: CGPoint, in window: NSWindow, editor: CompositionViewerView?) -> Region {
        if let editor, let hit = hitView(at: location, in: window), hit.isDescendant(of: editor.overlay) { return .stage }
        for view in formattingViews.allObjects where view.window === window && !view.isHiddenOrHasHiddenAncestor {
            if view.convert(view.bounds, to: nil).contains(location) { return .formatting }
        }
        return .elsewhere
    }

    private static func hitView(at location: CGPoint, in window: NSWindow) -> NSView? {
        guard let content = window.contentView else { return nil }
        let point = content.superview?.convert(location, from: nil) ?? location
        return content.hitTest(point)
    }
}
