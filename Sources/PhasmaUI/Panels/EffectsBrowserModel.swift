// OWNER: Interface workstream (U1, Round 5B). What Effects & Presets needs beyond the catalog, as
// narrow facts that change rarely (AGENTS.md, the SwiftUI observation rule): whether a text or shape
// layer is selected (Energy's row previews then), the words previews are drawn on, and the notice
// after a refused apply ("Text animations need a text layer." with New Text Layer). It follows the
// session itself (edits, the selection, the transport) and assigns a fact only when it differs, so a
// drag elsewhere never re-renders the panel. Applying from the panel (double-click, Return, the row's
// menu) goes through here. One per session.
import AppKit
import Observation
import PhasmaCore
import PhasmaEngine

@MainActor @Observable
final class EffectsBrowserModel {
    /// A text or shape layer is selected (an effect that draws along paths previews on it).
    private(set) var pathLayerSelected = false
    /// The layer previews are drawn on ("Title"), or nil for the sample words.
    private(set) var previewLayerName: String?
    /// Shown under the list after an apply was refused, with the step that fixes it.
    private(set) var notice: Notice?

    struct Notice: Hashable {
        var message: String
        /// The text animation to apply once a text layer exists (New Text Layer).
        var effectID: String?
    }

    /// Folders open, by node id (kept while the panel comes and goes).
    @ObservationIgnored var expanded: Set<String> = []
    /// The row selected, by node id.
    @ObservationIgnored var selectedNodeID: String?

    /// The list on screen, if any (it re-applies `expanded` when asked).
    @ObservationIgnored weak var list: EffectsBrowserScrollView?
    @ObservationIgnored let session: EditorSession
    @ObservationIgnored let player: EffectPreviewPlayer
    @ObservationIgnored private var changeToken: UUID?
    /// The active composition as of the last change followed (to narrow the next one).
    @ObservationIgnored private var shownComposition: Composition?
    /// Times the preview target was worked out again (`refreshTarget`), for the tests and the bench.
    @ObservationIgnored private(set) var targetRefreshes = 0

    init(session: EditorSession, source: (any EffectPreviewSource)? = nil) {
        self.session = session
        player = EffectPreviewPlayer(source: source ?? session.textAudition)
        changeToken = session.observeChanges { [weak self] change in self?.sessionDidChange(change) }
        shownComposition = session.composition
        refreshTarget()
        followSelection()
        followTransport()
    }

    isolated deinit {
        if let changeToken { session.removeChangeObserver(changeToken) }
    }

    /// The model the panel and the tests share for `session`.
    static func shared(for session: EditorSession) -> EffectsBrowserModel {
        if let existing = objc_getAssociatedObject(session, &modelKey) as? EffectsBrowserModel { return existing }
        let made = EffectsBrowserModel(session: session)
        objc_setAssociatedObject(session, &modelKey, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return made
    }

    /// Uses `model` as `session`'s (tests give it a stand-in preview source).
    static func install(_ model: EffectsBrowserModel, for session: EditorSession) {
        objc_setAssociatedObject(session, &modelKey, model, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    // MARK: Following the session

    /// What previews show depends on the selected layers' kinds, the lead text layer's name and its
    /// words: drag steps change none of that until they land, and a recorded edit only when it
    /// touches a selected layer beyond its property values or its Source Text.
    private func sessionDidChange(_ change: SessionChange) {
        guard change.phase == .committed else { return }
        let composition = session.composition
        let damage = CompositionDamage.of(change, old: shownComposition, new: composition)
        shownComposition = composition
        let selected = session.selection.layerIDs
        let touched = damage.isEverything || selected.contains { id in
            guard let changed = damage.changedProperties(of: id) else { return true }
            return changed.contains(.sourceText)
        }
        if touched { refreshTarget() }
    }

    /// Recomputes the preview words and the facts; assigns only what differs.
    func refreshTarget() {
        targetRefreshes += 1
        let layers = session.selectedLayers
        let paths = layers.contains { $0.source.text != nil || $0.source.isShape }
        if paths != pathLayerSelected { pathLayerSelected = paths }
        let lead = layers.first { $0.source.text != nil }
        if lead?.name != previewLayerName { previewLayerName = lead?.name }
        var document = TextRecipeAudition.sampleDocument
        if let lead, case .text(let data) = lead.source,
           case .text(let doc) = data.sourceText.value(at: lead.layerTime(at: session.currentTime)), !doc.text.isEmpty {
            document = doc
        }
        player.setDocument(document)
        list?.refreshPreviewTargets()
        if notice != nil, session.selectedLayers.contains(where: { $0.source.text != nil }) { notice = nil }
    }

    private func followSelection() {
        _ = withObservationTracking { session.selection.layerIDs } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // Another layer: the preview playing on the old words stops.
                    self.player.stop()
                    self.refreshTarget()
                    self.followSelection()
                }
            }
        }
    }

    private func followTransport() {
        let playing = withObservationTracking { session.extras.isPlaying } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.followTransport() } }
        }
        // The main transport comes first: a preview never plays beside it.
        if playing { player.stop() }
    }

    // MARK: Applying

    /// Applies an effect from the panel to the selected layers (one undo step). A refusal is said in
    /// the status bar and, for a text animation without a text layer, under the list with New Text
    /// Layer. Returns true when something was applied.
    @discardableResult
    func apply(effect id: String) -> Bool {
        player.stop()
        if let problem = session.applyEffectProblem(id) {
            session.statusMessage = problem
            let isText = EffectCatalog.descriptor(for: id)?.kind == .text
            notice = Notice(message: problem, effectID: isText && session.composition != nil && problem == TextEffectReason.needsText ? id : nil)
            return false
        }
        notice = nil
        return !session.applyEffect(id).isEmpty
    }

    @discardableResult
    func apply(preset id: UUID) -> Bool {
        player.stop()
        if let problem = session.applyEffectProblem(nil) {
            session.statusMessage = problem
            return false
        }
        session.applyAnimationPreset(id)
        return true
    }

    /// The notice's New Text Layer: a text layer (selected), then the animation that was refused, on it.
    func newTextLayerAndApply() {
        guard let pending = notice else { return }
        notice = nil
        guard session.newTextLayer() != nil else { return }
        refreshTarget()
        if let id = pending.effectID { apply(effect: id) }
    }

    func dismissNotice() { notice = nil }

    /// Opens the Text Animations category and every family in it.
    func openTextAnimationFolders() {
        let base = "folder:\(TextEffects.category)"
        expanded.insert(base)
        for family in Set(EffectCatalog.all.filter { $0.category == TextEffects.category }.compactMap(\.group)) {
            expanded.insert("\(base)/\(family)")
        }
        list?.applyExpansion()
    }

    /// The panel left the screen: nothing plays and no frame is held.
    func panelDisappeared() { player.suspend() }
}

nonisolated(unsafe) private var modelKey: UInt8 = 0

extension LayerSource {
    var isShape: Bool { if case .shape = self { true } else { false } }
}
