// OWNER: Shell workstream (W8); text sections by the Interface workstream (U1, Round 5B). The Effect
// Controls panel: the selected layer's effects, built entirely from `PropertySpec`s — sliders and
// scrub fields, angle dials, points with "pick in viewer", colour wells with an eyedropper, choices,
// checkboxes, layer pickers, curve and gradient editors — each row with a stopwatch and a keyframe
// navigator; each effect with its on/off switch, reset, a menu, collapse and drag to reorder. A text
// layer shows, in this order, its text animations (effects of kind `.text`, with Convert to
// Animators), its stored animators (each with its properties, its selectors' properties and their
// stored choices), its outline, then its picture effects: text animations act on the characters
// before any picture effect, so effects reorder only among their own kind. An effect with looks
// (Energy) has a Look row at the top. Mixed values across a multi-selection show as "—"; edits apply
// to every selected layer. Each row observes only its own `ParameterCell`, so scrubbing one value
// re-renders one row.
import AppKit
import Observation
import PhasmaCore
import SwiftUI
import UniformTypeIdentifiers

struct EffectControlsPanel: View {
    let session: EditorSession
    let facts: EffectControlsFacts
    let state: WorkspaceState
    let editor: ParameterEditor
    let pickPoint: PointPicker
    @State private var collapsed: Set<UUID> = []
    @State private var isDropTarget = false

    var body: some View {
        VStack(spacing: 0) {
            if let layerID = facts.layerID {
                header
                HLine()
                if facts.sections.isEmpty {
                    EmptyState(symbol: "fx", title: "No effects on “\(facts.layerName)”",
                               detail: facts.isTextLayer
                                   ? "Text animations and effects are in Effects & Presets: double-click one, or drag it here."
                                   : "Double-click an effect in Effects & Presets, drag one here, or choose one from the Effect menu.")
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Self.captioned(facts.sections), id: \.section.id) { item in
                                let section = item.section
                                if item.caption {
                                    SectionCaption(title: section.kind.actsOnText ? "Text Animation" : "Effects",
                                                   help: section.kind.actsOnText ? TextEffectReason.textActsFirst
                                                       : "Picture effects change the layer's picture after its text is animated.")
                                }
                                EffectSectionView(session: session, facts: facts, section: section, leadID: layerID, editor: editor, pickPoint: pickPoint,
                                                  isCollapsed: Binding(get: { collapsed.contains(section.id) },
                                                                       set: { if $0 { collapsed.insert(section.id) } else { collapsed.remove(section.id) } }))
                                HLine()
                            }
                        }
                    }
                }
            } else {
                EmptyState(symbol: "slider.horizontal.3", title: "No layer selected", detail: "Select a layer to see its effects.")
            }
        }
        .background(Theme.surface)
        .onDrop(of: [UTType(PhasmaPasteboard.effect.rawValue) ?? .data, UTType(PhasmaPasteboard.preset.rawValue) ?? .data],
                isTargeted: $isDropTarget) { providers in
            dropEffects(providers)
        }
        .overlay {
            if isDropTarget { RoundedRectangle(cornerRadius: Theme.radiusSmall).strokeBorder(Theme.accent, lineWidth: 2).padding(2) }
        }
    }

    /// Each section, and whether a caption ("Text Animation", "Effects") goes above it: on a layer
    /// with text sections, above the first of each run.
    static func captioned(_ sections: [EffectSection]) -> [(section: EffectSection, caption: Bool)] {
        let showsCaptions = sections.contains { $0.kind.actsOnText }
        return sections.enumerated().map { index, section in
            (section, showsCaptions && (index == 0 || sections[index - 1].kind.actsOnText != section.kind.actsOnText))
        }
    }

    private var header: some View {
        HStack(spacing: Theme.space1) {
            Text(facts.compositionName).foregroundStyle(Theme.muted).lineLimit(1)
            Text("·").foregroundStyle(Theme.muted)
            Text(facts.layerName).foregroundStyle(Theme.fg).lineLimit(1).truncationMode(.middle)
            if facts.otherLayerCount > 0 {
                Text("and \(facts.otherLayerCount) more").foregroundStyle(Theme.muted)
                    .help("Changes apply to every selected layer that has the same effect in the same place.")
            }
            Spacer()
        }
        .font(Theme.textBody)
        .padding(.horizontal, Theme.space3)
        .frame(height: Theme.rowHeight)
    }

    private func dropEffects(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        guard let leadID = facts.layerID else { return false }
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(PhasmaPasteboard.effect.rawValue) {
                handled = true
                _ = provider.loadDataRepresentation(forTypeIdentifier: PhasmaPasteboard.effect.rawValue) { data, _ in
                    guard let data, let id = String(data: data, encoding: .utf8) else { return }
                    Task { @MainActor in session.applyEffect(id, to: [leadID]) }
                }
            }
            if provider.hasItemConformingToTypeIdentifier(PhasmaPasteboard.preset.rawValue) {
                handled = true
                _ = provider.loadDataRepresentation(forTypeIdentifier: PhasmaPasteboard.preset.rawValue) { data, _ in
                    guard let data, let string = String(data: data, encoding: .utf8), let id = UUID(uuidString: string) else { return }
                    Task { @MainActor in session.applyAnimationPreset(id) }
                }
            }
        }
        return handled
    }
}

/// A quiet caption above a run of sections ("Text Animation", "Effects"), with what it means as help.
private struct SectionCaption: View {
    var title: String
    var help: String

    var body: some View {
        HStack(spacing: Theme.space1) {
            Text(title).font(Theme.textLabel).foregroundStyle(Theme.muted)
            Image(systemName: "info.circle").font(.system(size: Theme.iconSmall)).foregroundStyle(Theme.muted)
                .accessibilityHidden(true)
            Spacer()
        }
        .padding(.horizontal, Theme.space3)
        .padding(.top, Theme.space2)
        .frame(height: Theme.rowHeight - 4, alignment: .bottomLeading)
        .contentShape(Rectangle())
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title). \(help)")
    }
}

/// One section: an effect, a stored animator or the outline — its header and its rows.
private struct EffectSectionView: View {
    let session: EditorSession
    let facts: EffectControlsFacts
    let section: EffectSection
    let leadID: UUID
    let editor: ParameterEditor
    let pickPoint: PointPicker
    @Binding var isCollapsed: Bool
    @State private var renaming = false
    @State private var draft = ""
    /// Why Convert to Animators was refused, shown under the header until the next try.
    @State private var convertProblem: String?
    /// Groups opened or closed by hand (others follow `Theme.EffectControls.collapsedGroups`).
    @State private var openedGroups: Set<String> = []
    @State private var closedGroups: Set<String> = []

    private var isEffect: Bool { section.kind == .effect || section.kind == .textEffect }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: section.name, isExpanded: Binding(get: { !isCollapsed }, set: { isCollapsed = !$0 }), isDimmed: !section.isEnabled) {
                if section.kind != .outline {
                    Toggle("", isOn: Binding(get: { section.isEnabled }, set: { setEnabled($0) }))
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                        .help(section.isEnabled ? "Turn \(noun) off" : "Turn \(noun) on")
                        .accessibilityLabel("\(section.name) on")
                }
            } trailing: {
                if isEffect {
                    Button("Reset") { session.resetEffect(section.effectID, of: leadID) }
                        .buttonStyle(.plain)
                        .font(Theme.textLabel)
                        .foregroundStyle(Theme.accent)
                        .help("Every parameter back to its default")
                        .disabled(!section.isKnown)
                }
                Menu { menuItems } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("\(noun.capitalizedFirst) options")
                .accessibilityLabel("\(section.name) options")
            }
            .background(Theme.stage.opacity(0.6))
            .help(section.kind == .textEffect ? TextEffectReason.textActsFirst : "")
            .modifier(ReorderModifier(enabled: isEffect, section: section, leadID: leadID, session: session))
            .popover(isPresented: $renaming) {
                HStack {
                    TextField("Name", text: $draft).frame(width: 200).onSubmit { commitRename() }
                    Button("Rename") { commitRename() }.buttonStyle(PhasmaButtonStyle(.primary))
                }
                .padding(Theme.space3)
            }
            if !isCollapsed {
                if let convertProblem {
                    HStack(alignment: .firstTextBaseline, spacing: Theme.space1) {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(Theme.danger)
                        Text(convertProblem).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(Theme.textLabel).foregroundStyle(Theme.fg)
                    .padding(.horizontal, Theme.space4).padding(.vertical, Theme.space2)
                }
                if !section.isKnown {
                    Text("This version of Phasma doesn't know this effect (\(section.typeID)). Its settings are kept.")
                        .font(Theme.textLabel).foregroundStyle(Theme.muted)
                        .padding(.horizontal, Theme.space4).padding(.vertical, Theme.space2)
                }
                if !section.looks.isEmpty {
                    LookRow(session: session, cell: facts.lookCell(section.effectID), looks: section.looks, effectID: section.effectID, leadID: leadID)
                }
                ForEach(Array(section.groupedRows.enumerated()), id: \.offset) { _, group in
                    if let title = group.group {
                        GroupHeading(title: title, isOpen: isOpen(title)) { open in
                            if open { openedGroups.insert(title); closedGroups.remove(title) } else { closedGroups.insert(title); openedGroups.remove(title) }
                        }
                    }
                    if group.group.map(isOpen) ?? true {
                        ForEach(group.rows) { row in
                            ParameterRowView(session: session, row: row, cell: facts.cell(row.path), layerIDs: section.layerIDs, leadID: leadID,
                                             editor: editor, pickPoint: pickPoint, layerChoices: facts.layerChoices, indent: group.group == nil ? 0 : Theme.space3)
                                .opacity(section.isEnabled ? 1 : 0.6)
                        }
                    }
                }
                Color.clear.frame(height: Theme.space1)
            }
        }
    }

    private func isOpen(_ group: String) -> Bool {
        if closedGroups.contains(group) { return false }
        return openedGroups.contains(group) || !Theme.EffectControls.collapsedGroups.contains(group)
    }

    private var noun: String {
        switch section.kind {
        case .textEffect: "the animation"
        case .animator: "the animator"
        case .outline: "the outline"
        case .effect: "the effect"
        }
    }

    private func setEnabled(_ on: Bool) {
        if section.kind == .animator {
            session.setTextAnimatorEnabled(section.effectID, of: leadID, enabled: on)
        } else {
            session.setEffectEnabled(section.effectID, of: [leadID], enabled: on)
        }
    }

    @ViewBuilder private var menuItems: some View {
        switch section.kind {
        case .effect, .textEffect:
            Button("Rename…") { draft = section.name; renaming = true }
            Button("Duplicate") {
                var next = session.selection
                next.effectIDs = [section.effectID]
                session.selection = next
                session.perform(.duplicate)
            }
            if section.kind == .textEffect {
                Button("Convert to Animators") {
                    convertProblem = session.convertTextEffectToAnimators(section.effectID, of: leadID)
                }
            }
            Divider()
            Button("Move Up") { session.moveEffectWithinKind(section.effectID, of: leadID, by: -1) }
            Button("Move Down") { session.moveEffectWithinKind(section.effectID, of: leadID, by: 1) }
            Divider()
            Button("Reveal in Timeline") { session.revealInTimeline(PropertyPath(["effects", section.effectID.uuidString]), layer: leadID) }
            Divider()
            Button(section.kind == .textEffect ? "Remove Animation" : "Remove Effect") { session.removeEffect(section.effectID, from: leadID) }
        case .animator:
            Button("Rename…") { draft = section.name; renaming = true }
            Divider()
            Button("Move Up") { session.moveTextAnimator(section.effectID, of: leadID, by: -1) }
            Button("Move Down") { session.moveTextAnimator(section.effectID, of: leadID, by: 1) }
            Divider()
            Button("Reveal in Timeline") { session.revealInTimeline(PropertyPath(["text", "animators", section.effectID.uuidString]), layer: leadID) }
            Divider()
            Button("Remove Animator") { session.removeTextAnimator(section.effectID, from: leadID) }
        case .outline:
            Button("Reveal in Timeline") { session.revealInTimeline(PropertyPath(["text", "outline"]), layer: leadID) }
            Divider()
            Button("Remove Outline") { session.removeTextOutline(from: leadID) }
        }
    }

    private func commitRename() {
        if section.kind == .animator {
            session.renameTextAnimator(section.effectID, of: leadID, to: draft)
        } else {
            session.renameEffect(section.effectID, of: leadID, to: draft)
        }
        renaming = false
    }
}

/// An effect's header can be dragged onto another effect's header to move it there (among its kind).
private struct ReorderModifier: ViewModifier {
    let enabled: Bool
    let section: EffectSection
    let leadID: UUID
    let session: EditorSession

    func body(content: Content) -> some View {
        if enabled {
            content
                .onDrag { PhasmaPasteboard.itemProvider(PhasmaPasteboard.effectInstance, section.effectID.uuidString) }
                .background(EffectReorderDropTarget(effectID: section.effectID) { moving in
                    guard moving != section.effectID else { return false }
                    session.moveEffect(moving, of: leadID, onto: section.effectID)
                    return true
                })
        } else {
            content
        }
    }
}

/// A parameter group's heading, which opens and closes it ("Glow Layers" opens closed).
private struct GroupHeading: View {
    var title: String
    var isOpen: Bool
    var toggle: (Bool) -> Void

    var body: some View {
        Button { toggle(!isOpen) } label: {
            HStack(spacing: Theme.space1) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: 10)
                Text(title).font(Theme.textLabel)
                Spacer(minLength: 0)
            }
            .foregroundStyle(Theme.muted)
            .padding(.leading, Theme.space5 - 14)
            .padding(.top, Theme.space2)
            .frame(height: Theme.rowHeight - 6, alignment: .bottomLeading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(isOpen ? "expanded" : "collapsed")")
    }
}

/// The Look row: a plain popup of the effect's looks; choosing one writes its values in one undoable
/// edit. It says "Custom" once a value differs from every look.
private struct LookRow: View {
    let session: EditorSession
    let cell: LookCell
    let looks: [EffectLook]
    let effectID: UUID
    let leadID: UUID

    var body: some View {
        HStack(spacing: Theme.space1) {
            Color.clear.frame(width: 22, height: 22)
            Text("Look").font(Theme.textBody).foregroundStyle(Theme.fg)
                .frame(width: Theme.parameterLabelWidth, alignment: .leading)
            LookPopUp(looks: looks, current: cell.current) { look in session.applyEffectLook(look, to: effectID, of: leadID) }
                .fixedSize()
                .help("Starting values for every part of the effect; adjust any of them afterwards.")
                .accessibilityLabel("Look")
            Spacer(minLength: 0)
        }
        .padding(.leading, Theme.space1)
        .padding(.trailing, Theme.space2)
        .frame(minHeight: Theme.rowHeight)
    }
}

extension String {
    /// "the animation" → "The animation".
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// One parameter: stopwatch, name, control(s), keyframe navigator.
struct ParameterRowView: View {
    let session: EditorSession
    let row: ParameterRow
    let cell: ParameterCell
    let layerIDs: Set<UUID>
    let leadID: UUID
    let editor: ParameterEditor
    let pickPoint: PointPicker
    var layerChoices: [LayerChoice] = []
    var indent: CGFloat = 0

    private var spec: PropertySpec { row.spec }
    private var name: String { "Change \(spec.name)" }

    var body: some View {
        HStack(spacing: Theme.space1) {
            stopwatch
            Text(spec.name)
                .font(Theme.textBody)
                .foregroundStyle(Theme.fg)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: Theme.parameterLabelWidth - indent, alignment: .leading)
                .padding(.leading, indent)
                .help(spec.name)
            if cell.hasExpression {
                Image(systemName: "curlybraces")
                    .font(.system(size: Theme.iconSmall, weight: .semibold))
                    .foregroundStyle(cell.expressionError == nil ? Theme.accent : Theme.danger)
                    .help(cell.expressionError.map { "Expression error: \($0)" } ?? "Driven by an expression")
            }
            control
            Spacer(minLength: 0)
            if spec.isAnimatable && cell.isAnimated { navigator }
        }
        .padding(.leading, Theme.space1)
        .padding(.trailing, Theme.space2)
        .frame(minHeight: Theme.rowHeight)
        .contextMenu {
            Button("Reset \(spec.name)") { session.resetProperty(row.path, layers: [leadID]) }
            Button("Reveal in Timeline") { session.revealInTimeline(row.path, layer: leadID) }
            if spec.isAnimatable {
                Button(cell.isAnimated ? "Remove Keyframes" : "Add Keyframe") { editor.setAnimated(!cell.isAnimated, path: row.path, layers: layerIDs, leadID: leadID) }
            }
        }
    }

    @ViewBuilder private var stopwatch: some View {
        if spec.isAnimatable {
            Button {
                editor.setAnimated(!cell.isAnimated, path: row.path, layers: layerIDs, leadID: leadID)
            } label: {
                Image(systemName: "stopwatch")
                    .font(.system(size: Theme.iconMedium, weight: cell.isAnimated ? .semibold : .regular))
                    .foregroundStyle(cell.isAnimated ? Theme.accent : Theme.muted)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(cell.isAnimated ? "Stop animating \(spec.name) (removes its keyframes)" : "Animate \(spec.name): adds a keyframe at the playhead")
            .accessibilityLabel(cell.isAnimated ? "Stopwatch on" : "Stopwatch off")
        } else {
            Color.clear.frame(width: 22, height: 22)
        }
    }

    private var navigator: some View {
        HStack(spacing: 0) {
            Button { editor.goToKey(path: row.path, leadID: leadID, next: false) } label: { Image(systemName: "chevron.left") }
                .disabled(!cell.hasPreviousKey).help("Previous keyframe")
            Button { editor.toggleKey(path: row.path, layers: layerIDs, leadID: leadID) } label: {
                Image(systemName: cell.keyAtPlayhead ? "diamond.fill" : "diamond")
                    .foregroundStyle(cell.keyAtPlayhead ? Theme.accent : Theme.muted)
            }
            .help(cell.keyAtPlayhead ? "Remove the keyframe at the playhead" : "Add a keyframe at the playhead")
            Button { editor.goToKey(path: row.path, leadID: leadID, next: true) } label: { Image(systemName: "chevron.right") }
                .disabled(!cell.hasNextKey).help("Next keyframe")
        }
        .buttonStyle(.plain)
        .font(.system(size: 9, weight: .semibold))
        .foregroundStyle(Theme.muted)
        .frame(width: 48)
    }

    @ViewBuilder private var control: some View {
        switch row.control {
        case .slider(let range):
            scrub(component: nil)
            CellSlider(range: range, label: spec.name, value: { [cell] in cell.value?.number },
                       onBegin: { editor.beginScrub() },
                       onChange: { editor.preview(.number($0), path: row.path, layers: layerIDs, leadID: leadID) },
                       onEnd: { editor.endScrub(name: name) })
                .frame(minWidth: 60, maxWidth: 140)
        case .number:
            scrub(component: nil)
        case .angle:
            scrub(component: nil)
            AngleDial(degrees: cell.value?.number ?? 0, isMixed: cell.value == nil,
                      onBegin: { editor.beginScrub() },
                      onChange: { editor.preview(.number($0), path: row.path, layers: layerIDs, leadID: leadID) },
                      onEnd: { editor.endScrub(name: name) })
        case .point(let dimensions):
            ForEach(0..<dimensions, id: \.self) { scrub(component: $0) }
            IconButton(symbol: "scope", help: "Pick the point in the viewer", size: 22) {
                pickPoint.pick(for: leadID) { point in
                    var components = cell.value?.components ?? [0, 0, 0]
                    components[0] = point.x
                    components[1] = point.y
                    if let value = PropertyValue.fromComponents(components, kind: spec.kind) {
                        editor.set(value, path: row.path, layers: layerIDs, leadID: leadID, name: name)
                    }
                }
            }
        case .vector(let dimensions):
            ForEach(0..<dimensions, id: \.self) { scrub(component: $0) }
        case .color:
            ColorWell(color: cell.value?.color, supportsAlpha: false) { color in
                editor.set(.color(color), path: row.path, layers: layerIDs, leadID: leadID, name: name)
            }
            .frame(width: 44, height: 20)
            IconButton(symbol: "eyedropper", help: "Pick a color from the screen", size: 22) {
                NSColorSampler().show { picked in
                    guard let c = picked?.usingColorSpace(.sRGB) else { return }
                    Task { @MainActor in
                        editor.set(.color(RGBAColor(red: Double(c.redComponent), green: Double(c.greenComponent), blue: Double(c.blueComponent))),
                                   path: row.path, layers: layerIDs, leadID: leadID, name: name)
                    }
                }
            }
        case .checkbox:
            Toggle("", isOn: Binding(get: { cell.value?.bool ?? false },
                                     set: { editor.set(.bool($0), path: row.path, layers: layerIDs, leadID: leadID, name: name) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .accessibilityLabel(spec.name)
        case .popup(let choices):
            Picker(spec.name, selection: Binding(get: { cell.value?.choice ?? -1 },
                                                 set: { editor.set(.choice($0), path: row.path, layers: layerIDs, leadID: leadID, name: name) })) {
                if cell.value == nil { Text("—").tag(-1) }
                ForEach(Array(choices.enumerated()), id: \.offset) { index, title in Text(title).tag(index) }
            }
            .labelsHidden()
            .controlSize(.small)
            // As wide as its longest choice, but never past the panel's edge (long names truncate).
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: Theme.EffectControls.popupMaxWidth, alignment: .leading)
        case .layerPicker:
            Picker(spec.name, selection: Binding(get: { cell.value?.layerID?.uuidString ?? "" },
                                                 set: { editor.set(.layer(UUID(uuidString: $0)), path: row.path, layers: layerIDs, leadID: leadID, name: name) })) {
                Text("None").tag("")
                ForEach(layerChoices) { choice in Text(choice.title).tag(choice.id.uuidString) }
            }
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
        case .curve:
            CurveEditor(points: cell.value?.curve ?? [CurvePoint(x: 0, y: 0), CurvePoint(x: 1, y: 1)],
                        onBegin: { editor.beginScrub() },
                        onChange: { editor.preview(.curve($0), path: row.path, layers: layerIDs, leadID: leadID) },
                        onEnd: { editor.endScrub(name: name) })
        case .gradient:
            GradientEditor(gradient: cell.value?.gradient ?? .blackToWhite,
                           onBegin: { editor.beginScrub() },
                           onChange: { editor.preview(.gradient($0), path: row.path, layers: layerIDs, leadID: leadID) },
                           onEnd: { editor.endScrub(name: name) },
                           onSet: { editor.set(.gradient($0), path: row.path, layers: layerIDs, leadID: leadID, name: name) })
        case .text:
            TextField(spec.name, text: Binding(get: { cell.value?.string ?? "" },
                                               set: { editor.set(.string($0), path: row.path, layers: layerIDs, leadID: leadID, name: name) }))
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .labelsHidden()
        case .pathInViewer:
            Text("Edit the path in the viewer").font(Theme.textLabel).foregroundStyle(Theme.muted)
        case .sourceText:
            Text("Edit the text in the viewer or the Character panel").font(Theme.textLabel).foregroundStyle(Theme.muted)
        }
    }

    /// A scrub field for one component (nil = the whole number). It reads its cell itself (AppKit), so
    /// scrubbing redraws the field without re-evaluating this row.
    private func scrub(component: Int?) -> some View {
        let unit = spec.unit
        let cell = cell
        let number: () -> Double? = {
            cell.value?.components.flatMap { list in component.map { i in i < list.count ? list[i] : 0 } ?? list.first }
        }
        return ScrubField(text: "", source: {
                              let value = number()
                              return (value.map { ParameterEditor.format($0, unit: unit) } ?? "—", cell.value == nil)
                          },
                          isEnabled: true, step: ParameterEditor.step(for: spec),
                          accessibilityLabel: component.map { "\(spec.name) \(["X", "Y", "Z", "W"][min($0, 3)])" } ?? spec.name,
                          editText: { number().map { Format.number($0, digits: 3) } ?? "" },
                          onBegin: { editor.beginScrub() },
                          onDrag: { editor.scrub(row.path, layers: layerIDs, leadID: leadID, component: component, by: $0) },
                          onEnd: { editor.endScrub(name: name) },
                          onCancel: { editor.cancelScrub() },
                          onType: { text in
                              guard let value = ParameterEditor.parse(text, current: number()) else {
                                  session.statusMessage = "“\(text)” isn't a number."
                                  return
                              }
                              if let component {
                                  editor.setComponent(component, to: value, path: row.path, layers: layerIDs, leadID: leadID, name: name)
                              } else {
                                  editor.set(.number(value), path: row.path, layers: layerIDs, leadID: leadID, name: name)
                              }
                          })
            .frame(width: Theme.scrubFieldWidth, height: 20)
    }
}

/// A layer the layer picker offers.
public struct LayerChoice: Hashable, Identifiable, Sendable {
    public var id: UUID
    /// "1. Title"
    public var title: String
}

/// A small dial: drag around it to set an angle (clockwise, 0° up, as After Effects draws it).
struct AngleDial: View {
    var degrees: Double
    var isMixed: Bool
    var onBegin: () -> Void
    var onChange: (Double) -> Void
    var onEnd: () -> Void
    @State private var dragging = false

    var body: some View {
        let size: CGFloat = 22
        ZStack {
            Circle().strokeBorder(Theme.lineStrong, lineWidth: 1)
            if !isMixed {
                Rectangle().fill(Theme.accent).frame(width: 1.5, height: size / 2 - 3).offset(y: -(size / 4 - 1.5))
                    .rotationEffect(.degrees(degrees))
            }
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
            if !dragging { dragging = true; onBegin() }
            let dx = value.location.x - size / 2, dy = value.location.y - size / 2
            guard hypot(dx, dy) > 2 else { return }
            var angle = atan2(dx, -dy) * 180 / .pi
            // Keep whole revolutions: follow the nearest equivalent of the current value.
            let turns = (degrees / 360).rounded(.down) * 360
            angle += turns
            if angle - degrees > 180 { angle -= 360 } else if degrees - angle > 180 { angle += 360 }
            onChange(NSEvent.modifierFlags.contains(.shift) ? (angle / 15).rounded() * 15 : angle)
        }.onEnded { _ in
            dragging = false
            onEnd()
        })
        .help("Drag around the dial to set the angle (⇧ snaps to 15°)")
        .accessibilityLabel("Angle")
        .accessibilityValue("\(Int(degrees)) degrees")
    }
}

/// A tone curve: drag the points; click empty space to add one.
struct CurveEditor: View {
    var points: [CurvePoint]
    var onBegin: () -> Void
    var onChange: ([CurvePoint]) -> Void
    var onEnd: () -> Void
    @State private var dragging: Int?

    var body: some View {
        let side: CGFloat = 120
        Canvas { context, size in
            var grid = Path()
            for i in 1..<4 {
                let f = CGFloat(i) / 4
                grid.move(to: CGPoint(x: f * size.width, y: 0)); grid.addLine(to: CGPoint(x: f * size.width, y: size.height))
                grid.move(to: CGPoint(x: 0, y: f * size.height)); grid.addLine(to: CGPoint(x: size.width, y: f * size.height))
            }
            context.stroke(grid, with: .color(Theme.line), lineWidth: 1)
            let sorted = points.sorted { $0.x < $1.x }
            var curve = Path()
            for (i, p) in sorted.enumerated() {
                let q = CGPoint(x: p.x * size.width, y: (1 - p.y) * size.height)
                if i == 0 { curve.move(to: q) } else { curve.addLine(to: q) }
            }
            context.stroke(curve, with: .color(Theme.fg), lineWidth: 1.5)
            for p in sorted {
                let rect = CGRect(x: p.x * size.width - 3.5, y: (1 - p.y) * size.height - 3.5, width: 7, height: 7)
                context.fill(Path(rect), with: .color(Theme.surface))
                context.stroke(Path(rect), with: .color(Theme.fg), lineWidth: 1)
            }
        }
        .frame(width: side, height: side)
        .background(Theme.stage)
        .overlay(Rectangle().strokeBorder(Theme.line))
        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
            let p = CurvePoint(x: min(max(value.location.x / side, 0), 1), y: min(max(1 - value.location.y / side, 0), 1))
            var next = points
            if dragging == nil {
                onBegin()
                if let hit = next.firstIndex(where: { hypot(($0.x - p.x) * side, ($0.y - p.y) * side) < 8 }) { dragging = hit }
                else { next.append(p); dragging = next.count - 1 }
            }
            if let index = dragging, next.indices.contains(index) { next[index] = p }
            onChange(next.sorted { $0.x < $1.x })
        }.onEnded { _ in
            dragging = nil
            onEnd()
        })
        .help("Drag a point; click to add one")
        .accessibilityLabel("Curve")
    }
}

/// A gradient ramp: drag a stop along it; each stop's colour below.
struct GradientEditor: View {
    var gradient: PhasmaCore.Gradient
    var onBegin: () -> Void
    var onChange: (PhasmaCore.Gradient) -> Void
    var onEnd: () -> Void
    var onSet: (PhasmaCore.Gradient) -> Void
    @State private var dragging: Int?

    var body: some View {
        let width: CGFloat = 140
        VStack(alignment: .leading, spacing: Theme.space1) {
            ZStack(alignment: .topLeading) {
                LinearGradient(stops: gradient.stops.map { .init(color: $0.color.swiftUI, location: $0.offset) }, startPoint: .leading, endPoint: .trailing)
                    .frame(width: width, height: 14)
                    .overlay(Rectangle().strokeBorder(Theme.line))
                ForEach(Array(gradient.stops.enumerated()), id: \.offset) { index, stop in
                    Triangle().fill(stop.color.swiftUI).overlay(Triangle().stroke(Theme.fg, lineWidth: 1))
                        .frame(width: 9, height: 7)
                        .offset(x: stop.offset * width - 4.5, y: 15)
                        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                            if dragging == nil { dragging = index; onBegin() }
                            var next = gradient
                            next.stops[index].offset = min(max(stop.offset + value.translation.width / width, 0), 1)
                            onChange(PhasmaCore.Gradient(stops: next.stops))
                        }.onEnded { _ in
                            dragging = nil
                            onEnd()
                        })
                }
            }
            .frame(width: width, height: 24, alignment: .topLeading)
            HStack(spacing: Theme.space2) {
                ForEach(Array(gradient.stops.enumerated()), id: \.offset) { index, stop in
                    ColorWell(color: stop.color, supportsAlpha: true) { color in
                        var next = gradient
                        next.stops[index].color = color
                        onSet(next)
                    }
                    .frame(width: 40, height: 18)
                }
            }
        }
        .accessibilityLabel("Gradient")
    }
}

private nonisolated struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// Starts "pick a point in the viewer" for the Effect Controls through the viewer's own pick mode
/// (`ViewerState.beginPickingPoint`): the viewer's next click gives a point in the layer's own pixels,
/// Escape or another tool cancels. The viewer shows the layer being picked for.
@MainActor
public final class PointPicker: ViewerPointPicking {
    weak var session: EditorSession?
    private var done: ((Vec2) -> Void)?

    public init(session: EditorSession? = nil) { self.session = session }

    public func pick(for layerID: UUID, _ done: @escaping (Vec2) -> Void) {
        guard let session else { return }
        self.done = done
        session.viewerState.beginPickingPoint(for: layerID, picker: self)
        session.statusMessage = "Click in the viewer to pick the point. Press Escape to cancel."
    }

    public func viewer(didPick point: Vec2, inLayer layerID: UUID) {
        let done = self.done
        self.done = nil
        session?.statusMessage = nil
        done?(point)
    }

    public func viewerDidCancelPicking() {
        done = nil
        session?.statusMessage = nil
    }
}

/// The slider beside a scrub field (`ValueSlider`): it follows the cell's value itself (observing
/// what it reads), so a scrub of the same parameter elsewhere moves the knob without re-evaluating
/// the row.
struct CellSlider: NSViewRepresentable {
    var range: ClosedRange<Double>
    var label: String
    var value: () -> Double?
    var onBegin: () -> Void
    var onChange: (Double) -> Void
    var onEnd: () -> Void

    func makeNSView(context: Context) -> ValueSlider {
        let slider = ValueSlider()
        slider.setAccessibilityLabel(label)
        return slider
    }

    func updateNSView(_ slider: ValueSlider, context: Context) {
        slider.minValue = range.lowerBound
        slider.maxValue = range.upperBound
        slider.onBegin = onBegin
        slider.onChange = onChange
        slider.onEnd = onEnd
        slider.source = value
    }
}

/// The drop target behind an effect's header: an effect dragged by its header onto another's moves it
/// there. AppKit, so a drop is delivered (and the self-test can deliver one) the way the timeline's are;
/// clicks pass through to the header above it.
struct EffectReorderDropTarget: NSViewRepresentable {
    let effectID: UUID
    let onDrop: @MainActor (UUID) -> Bool

    func makeNSView(context: Context) -> EffectDropView {
        let view = EffectDropView()
        view.registerForDraggedTypes([NSPasteboard.PasteboardType(PhasmaPasteboard.effectInstance.rawValue)])
        update(view)
        return view
    }

    func updateNSView(_ view: EffectDropView, context: Context) { update(view) }

    private func update(_ view: EffectDropView) {
        view.effectID = effectID
        view.onDrop = onDrop
    }
}

@MainActor
final class EffectDropView: NSView {
    var effectID = UUID()
    var onDrop: (@MainActor (UUID) -> Bool)?
    private(set) var isTargeted = false {
        didSet { if isTargeted != oldValue { needsDisplay = true } }
    }

    /// The effect a pasteboard carries (dragged by its header in this panel).
    static func effect(on pasteboard: NSPasteboard) -> UUID? {
        let type = NSPasteboard.PasteboardType(PhasmaPasteboard.effectInstance.rawValue)
        let text = pasteboard.string(forType: type) ?? pasteboard.data(forType: type).flatMap { String(data: $0, encoding: .utf8) }
        return text.flatMap(UUID.init(uuidString:))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let moving = Self.effect(on: sender.draggingPasteboard), moving != effectID else { isTargeted = false; return [] }
        isTargeted = true
        return .move
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { isTargeted = false }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        isTargeted = false
        guard let moving = Self.effect(on: sender.draggingPasteboard) else { return false }
        return onDrop?(moving) ?? false
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isTargeted else { return }
        Theme.NS.accent.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 2).fill()
    }

    override var isFlipped: Bool { true }
}
