// OWNER: Shell workstream (W8); rebuilt by the Interface workstream (U1, Round 5B). Effects & Presets:
// one place to find everything that changes a layer. The saved animation presets, the recently used
// effects, the text animations in their families — each row with a moving preview on the selected
// layer's own words — and every other effect by category, with search across names, families and
// summaries. Double-click or Return applies to the selected layers (one undo step; Effect Controls
// comes forward with the new effect's parameters); rows drag onto a layer in the timeline or the
// viewer. A text animation without a text layer is refused, with the reason and New Text Layer.
import AppKit
import PhasmaCore
import SwiftUI

struct EffectsPresetsPanel: View {
    let session: EditorSession
    let state: WorkspaceState

    var body: some View {
        let model = EffectsBrowserModel.shared(for: session)
        let query = state.effectsSearch.trimmingCharacters(in: .whitespaces)
        let nodes = EffectsBrowserTree.build(query: query, descriptors: EffectCatalog.all,
                                             presets: session.extras.presets.map { ($0.id, $0.name) },
                                             recent: session.extras.recentEffectIDs, pathLayerSelected: model.pathLayerSelected)
        VStack(spacing: 0) {
            SearchField(text: Binding(get: { state.effectsSearch }, set: { state.effectsSearch = $0 }), prompt: "Search effects and animations",
                        focusRequest: state.effectsSearchFocus)
                .padding(.horizontal, Theme.space2)
                .padding(.vertical, Theme.space1)
            if nodes.isEmpty {
                EmptyState(symbol: "magnifyingglass", title: "No matches", detail: "Nothing is called “\(state.effectsSearch)”.")
            } else {
                EffectsBrowserList(nodes: nodes, searching: !query.isEmpty, model: model)
            }
            if let notice = model.notice {
                HLine()
                NoticeBar(notice: notice, model: model)
            }
        }
        .background(Theme.surface)
    }
}

/// Under the list after a refused apply: the reason, and the step that fixes it.
private struct NoticeBar: View {
    let notice: EffectsBrowserModel.Notice
    let model: EffectsBrowserModel

    var body: some View {
        HStack(spacing: Theme.space2) {
            Text(notice.message).font(Theme.textLabel).foregroundStyle(Theme.fg).lineLimit(2)
            Spacer(minLength: 0)
            if notice.effectID != nil {
                Button("New Text Layer") { model.newTextLayerAndApply() }
                    .buttonStyle(PhasmaButtonStyle(.secondary))
                    .controlSize(.small)
                    .help("Adds a text layer, selects it and applies the animation to it.")
            }
            IconButton(symbol: "xmark", help: "Dismiss", size: 22) { model.dismissNotice() }
        }
        .padding(.horizontal, Theme.space2)
        .padding(.vertical, Theme.space1)
        .frame(minHeight: Theme.rowHeight + Theme.space2)
    }
}
