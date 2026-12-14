// OWNER: Viewer workstream. Text typed and edited in place: the editing model (the text, the
// selection, marked text, style runs following the edits) and how it is written to the layer.
// Adapted from Chroma's InlineTextEditorController (same owner): anchor/head selection, grapheme and
// word movement, goal-x for up and down, typing coalesced into one undo step.
import AppKit
import PhasmaCore
import PhasmaVector

/// One text layer being edited. The caret, selection and hit-testing come from `TextLayout` of the
/// same document the renderer lays out, so they sit on the rendered glyphs.
@MainActor
final class TextEditController {
    enum Movement { case left, right, wordLeft, wordRight, lineStart, lineEnd, up, down, documentStart, documentEnd }

    let layerID: UUID
    /// The layer didn't exist before editing began (the Type tool just made it).
    let isNewLayer: Bool
    /// The layer's text as last committed (what Escape-less cancel returns to).
    private(set) var originalDocument: TextDocument
    private(set) var document: TextDocument
    private(set) var layout: TextLayout
    /// The fixed end of the selection; `head` moves with ⇧-arrows and dragging.
    private(set) var anchor = 0
    private(set) var head = 0
    /// The input method's composition, if any.
    var markedRange: Range<Int>?
    private var goalX: Double?

    // Undo inside the editing session (⌘Z while typing undoes typing, not the last committed edit).
    private struct Snapshot { var document: TextDocument; var anchor: Int; var head: Int }
    private var undoStack: [Snapshot] = []
    private var redoStack: [Snapshot] = []
    /// The last change was typing at the caret: the next character joins its undo step.
    private var coalescesTyping = false
    /// Called after every change of the text (not of the selection alone).
    var onTextChange: ((TextDocument) -> Void)?
    /// Called after every change of the selection or text.
    var onSelectionChange: (() -> Void)?

    init(layerID: UUID, document: TextDocument, isNewLayer: Bool, caret: Int? = nil) {
        self.layerID = layerID
        self.isNewLayer = isNewLayer
        originalDocument = document
        self.document = document
        layout = TextLayout(document)
        let end = length
        anchor = min(max(caret ?? end, 0), end)
        head = anchor
    }

    var string: String { document.text }
    var length: Int { (document.text as NSString).length }
    var selection: Range<Int> { min(anchor, head)..<max(anchor, head) }

    // MARK: Selection

    func setSelection(anchor a: Int, head h: Int) {
        coalescesTyping = false
        anchor = clamp(a)
        head = clamp(h)
        goalX = nil
        onSelectionChange?()
    }

    func select(_ range: Range<Int>) { setSelection(anchor: range.lowerBound, head: range.upperBound) }
    func selectAll() { select(0..<length) }
    func clamp(_ i: Int) -> Int { min(max(i, 0), length) }

    func clampRange(_ r: NSRange) -> Range<Int> {
        guard r.location != NSNotFound else { return selection }
        let lo = clamp(r.location)
        return lo..<clamp(r.location + r.length)
    }

    func wordRange(at i: Int) -> Range<Int> { layout.wordRange(at: min(i, max(length - 1, 0))) ?? clamp(i)..<clamp(i) }
    func lineRange(at i: Int) -> Range<Int> { layout.lineRange(at: i) ?? 0..<length }

    /// The index under a point in layer pixels.
    func index(at point: Vec2) -> Int { clamp(layout.index(at: point)) }

    var caretRect: Rect { layout.caret(at: head, style: style(at: head)) }
    var selectionRects: [Rect] { layout.selectionRects(for: selection) }
    var markedRects: [Rect] { markedRange.map { layout.selectionRects(for: $0) } ?? [] }

    func style(at index: Int) -> TextStyle {
        let probe = max(index - 1, 0)
        return document.runs.first { probe >= $0.location && probe < $0.location + $0.length }?.style ?? document.style
    }

    // MARK: Editing

    /// Replaces `range` with `text`; the caret goes after it (or `selectAfter`, absolute). Style runs
    /// follow: runs after the edit shift, a run that ends where typing happens grows with it.
    func replace(_ range: Range<Int>, with text: String, selectAfter: Range<Int>? = nil, typing: Bool = false) {
        if !(typing && coalescesTyping) { remember() }
        coalescesTyping = typing
        let lo = clamp(range.lowerBound), hi = max(lo, clamp(range.upperBound))
        let ns = document.text as NSString
        let inserted = (text as NSString).length
        document.text = ns.replacingCharacters(in: NSRange(location: lo, length: hi - lo), with: text)
        document.runs = Self.adjust(document.runs, replacing: lo..<hi, with: inserted)
        if let box = document.boxSize { document.boxSize = box }
        layout = TextLayout(document)
        let caret = lo + inserted
        if let selectAfter {
            anchor = clamp(selectAfter.lowerBound)
            head = clamp(selectAfter.upperBound)
        } else {
            anchor = caret
            head = caret
        }
        goalX = nil
        onTextChange?(document)
        onSelectionChange?()
    }

    /// Style runs after `range` is replaced by `inserted` UTF-16 units. Typing at a caret takes the
    /// style of the character before it (the run reaching the caret grows); typing over a selection
    /// takes the style of its first character; runs after the edit shift; a run entirely inside a
    /// deleted range disappears.
    static func adjust(_ runs: [TextStyleRun], replacing range: Range<Int>, with inserted: Int) -> [TextStyleRun] {
        let lo = range.lowerBound, hi = range.upperBound, delta = inserted - (hi - lo)
        return runs.compactMap { run in
            let a = run.location, b = run.location + run.length
            let start: Int, end: Int
            if a < lo || (a == lo && a < hi) {
                start = a
                end = b >= hi && b > lo ? b + delta : (b >= lo ? lo + inserted : b)
            } else {
                start = a >= hi ? a + delta : lo + inserted
                end = b >= hi ? b + delta : lo + inserted
            }
            guard end > start else { return nil }
            return TextStyleRun(location: start, length: end - start, style: run.style)
        }
    }

    /// Types `text` over the selection (or the marked text).
    func insert(_ text: String) {
        let target = markedRange ?? selection
        let typing = markedRange == nil && target.isEmpty && (text as NSString).length <= 2 && text != "\n"
        markedRange = nil
        replace(target, with: text, typing: typing)
    }

    private func remember() {
        undoStack.append(Snapshot(document: document, anchor: anchor, head: head))
        if undoStack.count > 500 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    func undo() {
        guard let snapshot = undoStack.popLast() else { return }
        redoStack.append(Snapshot(document: document, anchor: anchor, head: head))
        restore(snapshot)
    }

    func redo() {
        guard let snapshot = redoStack.popLast() else { return }
        undoStack.append(Snapshot(document: document, anchor: anchor, head: head))
        restore(snapshot)
    }

    private func restore(_ snapshot: Snapshot) {
        document = snapshot.document
        layout = TextLayout(document)
        markedRange = nil
        coalescesTyping = false
        anchor = clamp(snapshot.anchor)
        head = clamp(snapshot.head)
        onTextChange?(document)
        onSelectionChange?()
    }

    /// Changes the document from outside the keyboard (the Character and Paragraph panels): `body`
    /// gets the document and the selected range. One undo step inside the editor.
    func update(_ body: (inout TextDocument, Range<Int>) -> Void) {
        var changed = document
        body(&changed, selection)
        guard changed != document else { return }
        remember()
        coalescesTyping = false
        restore(Snapshot(document: changed, anchor: anchor, head: head))
        redoStack.removeAll()
    }

    /// Takes on a document that changed underneath the editor (another panel's edit, an undo), and
    /// treats `committed` as the new starting point.
    func adopt(_ changed: TextDocument, committed: TextDocument) {
        originalDocument = committed
        document = changed
        layout = TextLayout(document)
        markedRange = nil
        coalescesTyping = false
        anchor = clamp(anchor)
        head = clamp(head)
        onSelectionChange?()
    }

    func deleteBackward(word: Bool = false, toLineStart: Bool = false) {
        markedRange = nil
        guard selection.isEmpty else { replace(selection, with: ""); return }
        guard head > 0 else { return }
        let start = toLineStart ? lineRange(at: head).lowerBound : (word ? TextBoundaries.previousWord(string, head) : TextBoundaries.previous(string, head))
        replace(min(start, head)..<head, with: "")
    }

    func deleteForward(word: Bool = false) {
        markedRange = nil
        guard selection.isEmpty else { replace(selection, with: ""); return }
        guard head < length else { return }
        let end = word ? TextBoundaries.nextWord(string, head) : TextBoundaries.next(string, head)
        replace(head..<max(end, head), with: "")
    }

    /// Sets the input method's marked text over the marked range (or the selection).
    func setMarked(_ text: String, selectedRange: NSRange, replacementRange: NSRange) {
        let target = replacementRange.location != NSNotFound ? clampRange(replacementRange) : (markedRange ?? selection)
        let count = (text as NSString).length
        let selLo = target.lowerBound + min(max(selectedRange.location, 0), count)
        let selHi = min(selLo + max(selectedRange.length, 0), target.lowerBound + count)
        markedRange = nil
        replace(target, with: text, selectAfter: selLo..<selHi)
        markedRange = count > 0 ? target.lowerBound..<(target.lowerBound + count) : nil
        onSelectionChange?()
    }

    func unmark() {
        markedRange = nil
        onSelectionChange?()
    }

    // MARK: Movement

    func move(_ movement: Movement, extend: Bool) {
        markedRange = nil
        let sel = selection
        var target: Int
        switch movement {
        case .left: target = !extend && !sel.isEmpty ? sel.lowerBound : TextBoundaries.previous(string, head)
        case .right: target = !extend && !sel.isEmpty ? sel.upperBound : TextBoundaries.next(string, head)
        case .wordLeft: target = TextBoundaries.previousWord(string, head)
        case .wordRight: target = TextBoundaries.nextWord(string, head)
        case .lineStart: target = visualLine(of: head).map { layout.lines[$0].range.lowerBound } ?? 0
        case .lineEnd:
            target = visualLine(of: head).map { l -> Int in
                var end = layout.lines[l].range.upperBound
                if l + 1 < layout.lines.count, layout.lines[l + 1].range.lowerBound == end, end > layout.lines[l].range.lowerBound { end -= 1 }
                return end
            } ?? length
        case .documentStart: target = 0
        case .documentEnd: target = length
        case .up, .down:
            guard let line = visualLine(of: head) else { target = head; break }
            let x = goalX ?? layout.caretRect(at: head).minX
            let next = movement == .up ? line - 1 : line + 1
            if next < 0 { target = 0 }
            else if next >= layout.lines.count { target = length }
            else {
                let l = layout.lines[next]
                target = layout.index(at: Vec2(x, l.baseline - l.ascent / 2))
            }
            let keep = x
            if extend { head = clamp(target) } else { anchor = clamp(target); head = anchor }
            goalX = keep
            onSelectionChange?()
            return
        }
        if extend { head = clamp(target) } else { anchor = clamp(target); head = anchor }
        goalX = nil
        onSelectionChange?()
    }

    private func visualLine(of index: Int) -> Int? { layout.lineIndex(containing: index) }

    // MARK: Writing to the layer

    /// Puts `document` into the layer's Source Text at `time`: the keyframe in effect there when the
    /// text is animated (source text holds, so that is the one showing), otherwise the constant.
    static func write(_ document: TextDocument, to layerID: UUID, in composition: inout Composition, at time: MediaTime) {
        composition.updateLayer(layerID) { layer in
            let layerTime = layer.layerTime(at: time)
            let original = layer.property(at: .sourceText)?.value(at: layerTime).text
            layer.updateProperty(at: .sourceText) { property in
                guard property.isAnimated else { property.base = .text(document); return }
                let index = property.keyframes.lastIndex { $0.time <= layerTime } ?? 0
                property.keyframes[index].value = .text(document)
            }
            // A layer still named after its text follows it, as After Effects names text layers.
            if layer.name == "Text" || layer.name.isEmpty || original.map({ layer.name == autoName($0.text) }) == true {
                layer.name = autoName(document.text)
            }
        }
    }

    static func autoName(_ text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let trimmed = first.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "Text" : String(trimmed.prefix(40))
    }
}

/// A resize handle of box text: its four corners and the middles of its four edges. The edges a handle
/// takes move; the others stay where they are in the layer (moving the top or left edge moves the
/// layer so the opposite edges keep their place).
enum TextBoxHandle: CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    func point(in box: Rect) -> Vec2 {
        Vec2(movesLeft ? box.minX : movesRight ? box.maxX : box.x + box.width / 2,
             movesTop ? box.minY : movesBottom ? box.maxY : box.y + box.height / 2)
    }

    var movesLeft: Bool { self == .topLeft || self == .left || self == .bottomLeft }
    var movesRight: Bool { self == .topRight || self == .right || self == .bottomRight }
    var movesTop: Bool { self == .topLeft || self == .top || self == .topRight }
    var movesBottom: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }

    /// The box after dragging this handle by `delta` (layer pixels), never smaller than `minimum`
    /// either way: its origin's move (what the layer must move by) and its new size.
    func resized(size: Vec2, by delta: Vec2, minimum: Double) -> (origin: Vec2, size: Vec2) {
        var x0 = 0.0, y0 = 0.0, x1 = size.x, y1 = size.y
        if movesLeft { x0 = min(delta.x, x1 - minimum) }
        if movesRight { x1 = max(size.x + delta.x, minimum) }
        if movesTop { y0 = min(delta.y, y1 - minimum) }
        if movesBottom { y1 = max(size.y + delta.y, minimum) }
        return (Vec2(x0, y0), Vec2(x1 - x0, y1 - y0))
    }
}
