// OWNER: Shell workstream (W8). Character and Paragraph: the font family and style (each previewed in its
// own face), size, leading, tracking, fill and stroke colour and width, stroke order, scale, baseline
// shift, faux bold and italic and all caps; alignment and justification. They edit the selected text
// layers' Source Text at the playhead (a keyframe when Source Text is animated). Later rounds narrow the
// edit to the range being typed in the viewer (W10 exposes it on the session).
import AppKit
import PhasmaCore
import SwiftUI

extension EditorSession {
    /// Changes the style of every selected text layer's Source Text at the playhead (one undo step).
    /// While text is being typed in the viewer, only the selected characters change (all of them with
    /// just a caret), and the change is committed with the typing.
    public func editTextStyle(_ name: String, _ body: @escaping (inout TextStyle) -> Void) {
        if textEditing != nil, TextEditRecorder.active == nil {
            viewerState.updateEditedText { document, range in document.restyle(range, body) }
            return
        }
        editTextDocuments(name) { document in
            body(&document.style)
            for i in document.runs.indices { body(&document.runs[i].style) }
        }
    }

    /// Changes every selected text layer's whole document at the playhead.
    public func editTextDocuments(_ name: String, _ body: @escaping (inout TextDocument) -> Void) {
        if textEditing != nil, TextEditRecorder.active == nil {
            viewerState.updateEditedText { document, _ in body(&document) }
            return
        }
        if let recorder = TextEditRecorder.active {
            recorder.edits.append(body)
            return
        }
        let time = currentTime
        let ids = editableLayers.filter { $0.source.text != nil }.map(\.id)
        guard !ids.isEmpty else { return }
        editComposition(name) { comp in
            for id in ids {
                guard let layer = comp.layer(id), var document = layer.property(at: .sourceText)?.value(at: layer.layerTime(at: time)).text else { continue }
                body(&document)
                comp.setValue(.text(document), of: .sourceText, layer: id, at: time)
            }
        }
    }

    /// `base` with the text edits `body` makes applied (for previewing a drag without an undo step).
    func textEdited(_ base: Composition, _ body: () -> Void) -> Composition {
        let recorder = TextEditRecorder()
        TextEditRecorder.active = recorder
        body()
        TextEditRecorder.active = nil
        var changed = base
        let time = currentTime
        for id in editableLayers.filter({ $0.source.text != nil }).map(\.id) {
            guard let layer = changed.layer(id), var document = layer.property(at: .sourceText)?.value(at: layer.layerTime(at: time)).text else { continue }
            for edit in recorder.edits { edit(&document) }
            changed.setValue(.text(document), of: .sourceText, layer: id, at: time)
        }
        return changed
    }

    public var textProblem: String? {
        guard composition != nil else { return CommandReason.noComposition }
        return editableLayers.contains { $0.source.text != nil } ? nil : "Select a text layer first."
    }
}

/// Collects text edits instead of committing them, while a Character panel drag previews.
@MainActor
final class TextEditRecorder {
    static var active: TextEditRecorder?
    var edits: [(inout TextDocument) -> Void] = []
}

/// The installed font families, read once.
@MainActor
enum FontCatalog {
    static let families: [String] = NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") }

    /// (PostScript name, style name) for each member of `family`.
    static func members(of family: String) -> [(name: String, style: String)] {
        (NSFontManager.shared.availableMembers(ofFontFamily: family) ?? []).compactMap { member in
            guard member.count >= 2, let name = member[0] as? String, let style = member[1] as? String else { return nil }
            return (name, style)
        }
    }

    static func family(of postScriptName: String) -> String? { NSFont(name: postScriptName, size: 12)?.familyName }
    static func style(of postScriptName: String) -> String? {
        guard let family = family(of: postScriptName) else { return nil }
        return members(of: family).first { $0.name == postScriptName }?.style
    }
}

struct CharacterPanel: View {
    let session: EditorSession
    let facts: SelectionFacts

    var body: some View {
        if let document = facts.textDocument, !facts.textLayerIDs.isEmpty {
            ScrollView { content(document.style).padding(Theme.space3) }.background(Theme.surface)
        } else {
            EmptyState(symbol: "textformat", title: "No text layer selected", detail: "Select a text layer, or make one with Layer ▸ New ▸ Text (⌥⇧⌘T).")
                .background(Theme.surface)
        }
    }

    @ViewBuilder private func content(_ style: TextStyle) -> some View {
        let family = FontCatalog.family(of: style.fontName) ?? style.fontName
        VStack(alignment: .leading, spacing: Theme.space2) {
            Menu {
                ForEach(FontCatalog.families, id: \.self) { name in
                    Button { setFamily(name) } label: { Text(name).font(.custom(name, size: 13)) }
                }
            } label: {
                Text(family).font(.custom(family, size: 13)).lineLimit(1)
            }
            .help("Font family")
            .accessibilityLabel("Font family, \(family)")
            Menu {
                ForEach(FontCatalog.members(of: family), id: \.name) { member in
                    Button { session.editTextStyle("Font Style") { $0.fontName = member.name } } label: {
                        Text(member.style).font(.custom(member.name, size: 13))
                    }
                }
            } label: {
                Text(FontCatalog.style(of: style.fontName) ?? "Regular").lineLimit(1)
            }
            .help("Font style")
            HStack(spacing: Theme.space3) {
                numberField("textformat.size", "Font size", style.fontSize, unit: "px", min: 1) { value in session.editTextStyle("Font Size") { $0.fontSize = value } }
                numberField("arrow.up.and.down.text.horizontal", "Leading (empty = automatic)", style.leading ?? style.fontSize * 1.2, unit: "px", min: 0) { value in
                    session.editTextStyle("Leading") { $0.leading = value }
                }
            }
            HStack(spacing: Theme.space3) {
                numberField("character", "Tracking (thousandths of an em)", style.tracking, unit: "", min: -1000) { value in
                    session.editTextStyle("Tracking") { $0.tracking = value }
                }
                numberField("arrow.up.to.line", "Baseline shift", style.baselineShift, unit: "px", min: -10_000) { value in
                    session.editTextStyle("Baseline Shift") { $0.baselineShift = value }
                }
            }
            HLine()
            HStack(spacing: Theme.space2) {
                colorControl("Fill", style.fillColor) { color in session.editTextStyle("Fill Color") { $0.fillColor = color } }
                colorControl("Stroke", style.strokeColor) { color in session.editTextStyle("Stroke Color") { $0.strokeColor = color } }
                numberField("line.3.horizontal", "Stroke width", style.strokeWidth, unit: "px", min: 0) { value in
                    session.editTextStyle("Stroke Width") { $0.strokeWidth = value }
                }
            }
            Picker("Stroke order", selection: Binding(get: { style.strokeOverFill }, set: { over in session.editTextStyle("Stroke Order") { $0.strokeOverFill = over } })) {
                Text("Fill Over Stroke").tag(false)
                Text("Stroke Over Fill").tag(true)
            }
            .pickerStyle(.menu)
            .controlSize(.small)
            HLine()
            HStack(spacing: Theme.space3) {
                numberField("arrow.left.and.right", "Horizontal scale", style.horizontalScale, unit: "%", min: 1) { value in
                    session.editTextStyle("Horizontal Scale") { $0.horizontalScale = value }
                }
                numberField("arrow.up.and.down", "Vertical scale", style.verticalScale, unit: "%", min: 1) { value in
                    session.editTextStyle("Vertical Scale") { $0.verticalScale = value }
                }
            }
            HStack(spacing: Theme.space1) {
                toggle("bold", "Faux Bold", style.fauxBold) { on in session.editTextStyle("Faux Bold") { $0.fauxBold = on } }
                toggle("italic", "Faux Italic", style.fauxItalic) { on in session.editTextStyle("Faux Italic") { $0.fauxItalic = on } }
                toggle("textformat", "All Caps", style.allCaps) { on in session.editTextStyle("All Caps") { $0.allCaps = on } }
                Spacer()
            }
            if facts.textLayerIDs.count > 1 {
                Text("Changes apply to all \(facts.textLayerIDs.count) selected text layers.").font(Theme.textLabel).foregroundStyle(Theme.muted)
            }
        }
    }

    private func setFamily(_ family: String) {
        guard let first = FontCatalog.members(of: family).first(where: { $0.style == "Regular" }) ?? FontCatalog.members(of: family).first else { return }
        session.editTextStyle("Font") { $0.fontName = first.name }
    }

    private func numberField(_ symbol: String, _ help: String, _ value: Double, unit: String, min: Double, set: @escaping (Double) -> Void) -> some View {
        HStack(spacing: Theme.space1) {
            Image(systemName: symbol).font(.system(size: Theme.iconSmall)).foregroundStyle(Theme.muted).frame(width: 16).help(help)
            TextScrubber(value: value, unit: unit, minimum: min, label: help, session: session, set: set)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func colorControl(_ title: String, _ color: RGBAColor?, set: @escaping (RGBAColor?) -> Void) -> some View {
        HStack(spacing: Theme.space1) {
            Text(title).font(Theme.textLabel).foregroundStyle(Theme.muted)
            ColorWell(color: color ?? .black) { set($0) }.frame(width: 32, height: 20).opacity(color == nil ? 0.4 : 1)
            Button { set(color == nil ? (title == "Fill" ? .white : .black) : nil) } label: {
                Image(systemName: color == nil ? "circle.slash" : "xmark.circle").font(.system(size: Theme.iconSmall))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.muted)
            .help(color == nil ? "Turn \(title.lowercased()) on" : "No \(title.lowercased())")
        }
        .accessibilityLabel("\(title) color")
    }

    private func toggle(_ symbol: String, _ title: String, _ on: Bool, set: @escaping (Bool) -> Void) -> some View {
        IconButton(symbol: symbol, help: title, isSelected: on, size: 26) { set(!on) }
    }
}

/// A scrubbable number for the Character panel: a drag previews on every move and is one undo step.
private struct TextScrubber: View {
    var value: Double
    var unit: String
    var minimum: Double
    var label: String
    let session: EditorSession
    var set: (Double) -> Void
    @State private var base: Composition?
    @State private var start: Double = 0

    var body: some View {
        ScrubField(text: Format.number(value) + unit, step: 1, accessibilityLabel: label, editText: { Format.number(value, digits: 2) },
                   onBegin: {
                       start = value
                       // While typing in the viewer, a drag restyles the selected characters directly
                       // (committed with the typing), so no separate drag edit starts.
                       base = session.textEditing == nil ? session.beginInteractiveEdit() : nil
                   },
                   onDrag: { delta in
                       let next = max(start + delta, minimum)
                       if session.textEditing != nil { set(next); return }
                       guard let base else { return }
                       session.previewInteractiveEdit(session.textEdited(base) { set(next) })
                   },
                   onEnd: {
                       guard base != nil else { return }
                       base = nil
                       session.commitInteractiveEdit(label)
                   },
                   onCancel: {
                       guard base != nil else { return }
                       base = nil
                       session.cancelInteractiveEdit()
                   },
                   onType: { text in
                       if let parsed = ParameterEditor.parse(text, current: value) { set(max(parsed, minimum)) }
                   })
            .frame(width: Theme.scrubFieldWidth, height: 20)
    }
}

struct ParagraphPanel: View {
    let session: EditorSession
    let facts: SelectionFacts

    var body: some View {
        if let document = facts.textDocument, !facts.textLayerIDs.isEmpty {
            VStack(alignment: .leading, spacing: Theme.space3) {
                HStack(spacing: Theme.space1) {
                    ForEach([TextJustification.left, .center, .right], id: \.self) { j in button(j, document) }
                }
                HStack(spacing: Theme.space1) {
                    ForEach([TextJustification.justifyLastLeft, .justifyLastCenter, .justifyLastRight, .justifyAll], id: \.self) { j in
                        button(j, document).disabled(because: document.boxSize == nil ? "Justification needs box text: drag a box with the Type tool." : nil)
                    }
                }
                Text(document.boxSize == nil ? "Point text: lines break only where you press Return." : "Box text: \(Int(document.boxSize?.x ?? 0)) × \(Int(document.boxSize?.y ?? 0)) px")
                    .font(Theme.textLabel).foregroundStyle(Theme.muted)
                Spacer()
            }
            .padding(Theme.space3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface)
        } else {
            EmptyState(symbol: "text.alignleft", title: "No text layer selected", detail: "Select a text layer to set its alignment.")
                .background(Theme.surface)
        }
    }

    private func button(_ j: TextJustification, _ document: TextDocument) -> some View {
        IconButton(symbol: Self.symbol(j), help: Self.title(j), isSelected: document.justification == j, size: 28) {
            session.editTextDocuments("Paragraph Alignment") { $0.justification = j }
        }
    }

    static func symbol(_ j: TextJustification) -> String {
        switch j {
        case .left: "text.alignleft"
        case .center: "text.aligncenter"
        case .right: "text.alignright"
        case .justifyLastLeft: "text.justify.left"
        case .justifyLastCenter: "text.justify"
        case .justifyLastRight: "text.justify.right"
        case .justifyAll: "text.justify"
        }
    }

    static func title(_ j: TextJustification) -> String {
        switch j {
        case .left: "Left Align Text"
        case .center: "Center Text"
        case .right: "Right Align Text"
        case .justifyLastLeft: "Justify Last Line Left"
        case .justifyLastCenter: "Justify Last Line Centered"
        case .justifyLastRight: "Justify Last Line Right"
        case .justifyAll: "Justify All Lines"
        }
    }
}
