// OWNER: Timeline workstream. The Timeline panel: a toolbar, the outline (layer and property rows with
// their columns) and the time area (ruler, layer bars, keyframes — or the graph editor), drawn by two
// Metal canvases from one shared `TimelineLayout`, with one input layer over both. The workspace hosts it
// and calls `projectDidChange(_:)` after every edit and during drags. Nothing here is SwiftUI: the
// playhead, the cache strip, drags and scrolling never invalidate a SwiftUI view.
//
// Design plan (Aurora, working tool; adapted from Kinema's timeline):
//   Job: animate — find a property, set its keys, shape its timing. Direction: calm neutral chrome; the
//   bars, keys and curves are the colour.
//   Order: the rows and their keys under the playhead (what is animated, where am I) → the ruler (when,
//   the work area, what is cached) → the values and switches (what it is now) → toolbar and footer at the
//   edges (search, the graph editor, column sets).
//   Exceptions (AGENTS.md): 28 pt rows and 20 pt icon cells inside them (the row is the hit area);
//   data colours on bars, keys, curves and the cache strip, each also told apart by shape or pattern.
import AppKit
import Observation
import PhasmaCore
import PhasmaEngine

/// The Timeline panel: the active composition's layers, their properties and keyframes, their bars in
/// time, the playhead, the work area, markers and the cache strip — and the graph editor.
public final class TimelinePanelView: NSView {
    public let session: EditorSession

    // MARK: Parts
    let toolbar: TimelineToolbarView
    let outlineCanvas = TimelineCanvasView(frame: .zero)
    let timeCanvas = TimelineCanvasView(frame: .zero)
    let inputView = TimelineInputView(frame: .zero)
    let footer: TimelineFooterView
    let emptyLabel = NSTextField(labelWithString: "Make a composition (⌘N), then add layers from the Layer menu.")
    private let playheadLine = CALayer()
    private let playheadHead = CAShapeLayer()
    let fieldEditor = TimelineFieldEditor()

    // MARK: View state (not part of the document)
    var outline = OutlineState() { didSet { if outline != oldValue { rowsNeedRebuild = true; outlineRevision += 1 } } }
    /// Bumps whenever `outline` changes (the row cache compares only layers while it holds).
    private(set) var outlineRevision = 0
    var columns = OutlineColumns() { didSet { if columns != oldValue { columnsDidChange() } } }
    /// The outline's width (the divider's position) once dragged; until then it fits the shown columns.
    var outlineWidth: CGFloat?
    var scrollY: CGFloat = 0
    /// Zoom (points per second) and the composition time at the time area's left edge.
    var pointsPerSecond: Double = 60
    var startTime: MediaTime = .zero
    /// The graph editor replaces the bars and keys (⇧F3).
    var showsGraphEditor = false { didSet { if showsGraphEditor != oldValue { graphEditorDidToggle() } } }
    var graphMode: GraphMode = .auto { didSet { if graphMode != oldValue { graphRanges = nil; requestFrames(outline: false) } } }
    /// The graph's value ranges while they are held (a drag, a manual zoom); nil = fit to the curves.
    var graphRanges: [GraphScaleKey: ClosedRange<Double>]?
    /// The ruler and time fields show frame numbers instead of timecode (⌘-click the time readout).
    var showsFrames = false { didSet { if showsFrames != oldValue { toolbar.showTime(session.currentTime, rate: rate, frames: showsFrames); requestFrames() } } }
    /// The name column shows source names instead of layer names.
    var showsSourceNames = false { didSet { if showsSourceNames != oldValue { requestFrames(time: false) } } }
    /// Scale properties whose dimensions move separately (the chain is on by default).
    var unlinkedScales: Set<GroupKey> = []
    /// What a gesture draws over the canvases.
    var overlay = TimelineOverlay() {
        didSet {
            guard overlay != oldValue else { return }
            requestFrames(outline: overlay.outlineParts != oldValue.outlineParts, time: overlay.timeParts != oldValue.timeParts)
        }
    }
    /// A marquee's keyframe selection while it is drawn (committed to the session on mouse-up).
    var liveKeySelection: Set<KeyframeRef>? { didSet { if liveKeySelection != oldValue { requestFrames(outline: false) } } }
    var gesture: TimelineGesture?
    /// The row keyboard focus is on (drawn with a focus ring while the panel has focus and the window
    /// shows rings: after keyboard navigation, not after a click — `FocusVisibility`).
    var focusedRow: Int? {
        didSet {
            guard focusedRow != oldValue else { return }
            // An arrow key moving focus between rows is keyboard navigation: the ring shows.
            if focusedRow != nil, let window, FocusVisibility.isDispatchingArrowKey(in: window) { FocusVisibility.keyboardMovedFocus(in: window) }
            requestFrames(time: false)
        }
    }
    /// True when the focused row's ring is drawn.
    var showsFocusedRowRing: Bool {
        guard let focusedRow, rows.indices.contains(focusedRow), let window, window.firstResponder === inputView else { return false }
        return FocusVisibility.showsRing(in: window)
    }
    private var focusVisibilityObservation: NSObjectProtocol?
    var lastPointer: CGPoint?
    /// A press on a number field that hasn't moved yet (a click types; a drag scrubs).
    var pendingValueClick: (row: Int, dimension: Int, point: CGPoint)?
    /// Snap targets for the drag in progress, computed once when it starts.
    var gestureSnapTargets: [MediaTime]?
    /// The graph's fitted ranges and what they were fitted to.
    var graphFitCache: (key: GraphFitKey, ranges: [GraphScaleKey: ClosedRange<Double>])?
    /// The layer a ⇧-click range starts from.
    var selectionAnchor: UUID?
    /// The property the colour panel is editing.
    var colorTarget: (layerID: UUID, path: PropertyPath)?
    /// The last time U was pressed (UU within half a second reveals changed properties), and M.
    /// The serial of the last reveal request shown (`SessionExtras.revealRequest`).
    var appliedRevealSerial = 0
    /// When L was last revealed (LL within half a second shows the waveform).
    var lastAudioLevelsReveal: TimeInterval?

    // MARK: What is drawn (untracked snapshots of the session)
    private(set) var shownProject = Project()
    private(set) var shownComposition: Composition?
    private(set) var shownSelection = Selection()
    private(set) var rows: [TimelineRow] = []
    var metrics = TimelineLayout(rowHeights: [], rowsHeight: 0, timeWidth: 0, pointsPerSecond: 60)
    let trees = PropertyTreeCache()
    let rowCache = RowCache()
    private var rowsNeedRebuild = true
    private var shownCompositionID: UUID?
    var palette: TimelinePalette?
    /// True when a visible row shows a value that changes with time (redraw the outline as the playhead moves).
    private var visibleValuesAnimate = false
    /// Layer summaries (every key time of a layer), kept while the layer is unchanged.
    let summaries = LayerSummaryCache()

    private var timeObservation: EngineObservation?
    private var statusObservation: EngineObservation?
    private var changeToken: UUID?
    /// What the panel did while following the session (the canvases count their own frames).
    var changeActivity = TimelineActivity()
    /// What the panel did, for the bench and tests (see `TimelineActivity`).
    public var activity: TimelineActivity {
        var result = changeActivity
        result.outlineFramesDrawn = outlineCanvas.presentedFrameCount
        result.timeFramesDrawn = timeCanvas.presentedFrameCount
        result.drawTime = outlineCanvas.drawTime + timeCanvas.drawTime
        return result
    }
    /// The cache strip as last drawn (the frames shown and their states), so a status update that
    /// leaves it the same redraws nothing.
    var drawnCacheStrip: CacheStripFacts?
    /// The strip `cacheDidChange` just read from the engine and asked a frame for: the frame draws
    /// it rather than reading the engine's cache states a second time (cleared by any edit).
    var freshCacheStrip: CacheStripFacts?
    /// Engine status reports waiting for one cache strip check (several arrive per drag step).
    let pendingCacheCheck = CoalescedFlag()
    /// What each visible property row showed when the outline was last drawn, so a change that leaves
    /// a row's value and navigator as drawn doesn't redraw the outline.
    var drawnPropertyFacts: [TimelineRow.ID: PropertyRowFacts] = [:]
    /// Waveforms of the layers whose waveform rows are on screen (see `TimelineWaveforms.swift`).
    lazy var waveforms: WaveformCache = {
        let services = session.services
        let cache = WaveformCache { layer, composition, project, range, columns in
            await services.layerWaveform(layer: layer, in: composition, project: project, range: range, columns: columns)
        }
        cache.onResult = { [weak self] in self?.requestTimeFrame() }
        return cache
    }()
    /// The layers whose waveform the time canvas drew in its last frame.
    var drawnWaveformLayers: Set<UUID> = []
    /// Tests: shows a context or value menu instead of popping it up (which would wait for a choice).
    var menuPresenter: ((NSMenu, CGPoint) -> Void)?
    /// Tests: where the cache strip's states come from instead of the engine.
    var cacheStatesOverride: ((Range<Int>) -> [FrameCacheState])?

    public init(session: EditorSession) {
        self.session = session
        toolbar = TimelineToolbarView()
        footer = TimelineFooterView()
        super.init(frame: NSRect(x: 0, y: 0, width: 1200, height: 360))
        wantsLayer = true
        layer?.masksToBounds = true
        for view in [outlineCanvas, timeCanvas, inputView, toolbar, footer] as [NSView] { addSubview(view) }
        emptyLabel.font = Theme.nsLabelFont
        emptyLabel.textColor = Theme.NS.muted
        emptyLabel.alignment = .left
        addSubview(emptyLabel)
        playheadLine.zPosition = 10
        playheadHead.zPosition = 11
        layer?.addSublayer(playheadLine)
        layer?.addSublayer(playheadHead)
        fieldEditor.panel = self

        inputView.panel = self
        toolbar.panel = self
        footer.panel = self
        outlineCanvas.background = { [weak self] in self?.currentPalette.outlineBackground ?? SIMD4(0, 0, 0, 1) }
        timeCanvas.background = { [weak self] in self?.currentPalette.timeBackground ?? SIMD4(0, 0, 0, 1) }
        outlineCanvas.build = { [weak self] writer in self?.buildOutline(&writer) }
        timeCanvas.build = { [weak self] writer in self?.buildTimeArea(&writer) }
        timeCanvas.check = { [weak self] in self?.cacheStripNeedsFrame() ?? false }

        timeObservation = session.preview.observeTime { [weak self] time in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.playheadDidMove(time) } }
        }
        let pendingCacheCheck = pendingCacheCheck
        statusObservation = session.preview.observeStatus { [weak self] _ in
            // A burst of reports (a draft, then the frame cached) is one check on the main thread.
            guard pendingCacheCheck.raise() else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    pendingCacheCheck.lower()
                    self?.cacheDidChange()
                }
            }
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Timeline")
        appliedRevealSerial = session.extras.revealRequest?.serial ?? 0
        // J and K (the session's) visit what this timeline shows.
        session.extras.visibleItemTimes = { [weak self] in self?.visibleItemTimes() }
        refresh()
        observeSession()
        changeToken = session.observeChanges { [weak self] change in self?.sessionDidChange(change) }
        focusVisibilityObservation = NotificationCenter.default.addObserver(forName: FocusVisibility.didChange, object: nil, queue: .main) { [weak self] note in
            let source = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, let window = self.window, source == ObjectIdentifier(window) else { return }
                self.requestFrames(time: false)
                self.toolbar.needsDisplay = true
            }
        }
    }

    isolated deinit {
        if let changeToken { session.removeChangeObserver(changeToken) }
        if let focusVisibilityObservation { NotificationCenter.default.removeObserver(focusVisibilityObservation) }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("TimelinePanelView is created in code") }

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { true }
    public override func becomeFirstResponder() -> Bool { window?.makeFirstResponder(inputView) ?? false }

    /// Follows the session's rarely changing facts (the selection, the open composition, reveal
    /// requests) so the panel stays current when another panel changes them. Observation fires before
    /// the change lands, so the refresh hops a turn. (The project is followed through
    /// `session.observeChanges`, which says what changed.)
    private func observeSession() {
        withObservationTracking {
            _ = session.selection
            _ = session.activeCompositionID
            _ = session.extras.revealRequest
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.refresh()
                    self.followRevealRequest()
                    self.observeSession()
                }
            }
        }
    }

    // MARK: Project

    /// Brings the panel up to date with the project now shown. The panel follows edits by itself
    /// (`session.observeChanges`); hosts and tests may still call this.
    public func projectDidChange(_ project: Project) { refresh() }

    /// Copies what the panel draws from the session and redraws what changed.
    func refresh() { BenchProbe.measure("timeline refresh") { refreshNow() } }

    private func refreshNow() {
        let project = session.project
        let composition = session.composition
        let selection = session.selection
        let changedComposition = composition?.id != shownCompositionID
        let projectChanged = changedComposition || project != shownProject
        let selectionChanged = selection != shownSelection
        guard projectChanged || selectionChanged || rowsNeedRebuild else { return }
        let previous = shownComposition
        shownProject = project
        shownComposition = composition
        shownSelection = selection
        if changedComposition {
            shownCompositionID = composition?.id
            outline = OutlineState()
            scrollY = 0
            graphRanges = nil
            focusedRow = nil
            if let composition, timeWidth > 40 { fitTime(composition) }
        }
        if projectChanged || rowsNeedRebuild {
            if rowsNeedRebuild || updateRowsIncrementally(from: previous, to: composition, layers: nil) == .needsRebuild { rebuildRows() }
        }
        emptyLabel.isHidden = composition != nil
        // The toolbar and footer show a few rarely changing facts: touch them only when those change.
        let facts = ChromeFacts(composition: composition?.id, hidesShy: composition?.hidesShyLayers ?? false,
                                motionBlur: composition?.motionBlurEnabled ?? false, graph: showsGraphEditor, mode: graphMode,
                                hasKeys: !selection.keyframes.isEmpty)
        if facts != shownChrome {
            shownChrome = facts
            toolbar.refresh()
            footer.refresh()
        }
        updatePlayhead()
        requestFrames()
    }

    /// Takes a change from the session's observation: the project, the composition and the selection
    /// as now shown (the incremental path in `sessionDidChange` keeps these in step).
    func adopt(project: Project, composition: Composition?) {
        shownProject = project
        shownComposition = composition
    }

    var isShowingSessionSelection: Bool { shownSelection == session.selection }
    var hasPendingRowRebuild: Bool { rowsNeedRebuild }
    var shownCompositionIDForChanges: UUID? { shownCompositionID }

    private struct ChromeFacts: Equatable {
        var composition: UUID?
        var hidesShy, motionBlur, graph: Bool
        var mode: GraphMode
        var hasKeys: Bool
    }
    private var shownChrome: ChromeFacts?

    /// Changes the session's selection and what the panel shows at once (so the next key or click acts
    /// on it, without waiting for the observation hop).
    func setSelection(_ selection: Selection) {
        session.selection = selection
        refresh()
    }

    /// Rebuilds the row list and the layout's row geometry from the shown composition.
    func rebuildRows() {
        rowsNeedRebuild = false
        guard let composition = shownComposition else {
            rows = []
            updateLayout()
            return
        }
        // Reveal filters and twirls of layers that are gone are dropped.
        let ids = Set(composition.layers.map(\.id))
        if outline.reveal.keys.contains(where: { !ids.contains($0) }) { outline.reveal = outline.reveal.filter { ids.contains($0.key) } }
        rows = TimelineRowBuilder.rows(for: composition, state: outline, trees: trees, cache: rowCache, stateRevision: outlineRevision)
        rowsNeedRebuild = false
        trees.prune(keeping: ids)
        rowCache.prune(keeping: ids)
        summaries.prune(keeping: ids)
        layerRowRanges = Self.rowRanges(rows, layerCount: composition.layers.count)
        rowsBuiltRevision = outlineRevision
        updateLayout()
        if let focusedRow, focusedRow >= rows.count { self.focusedRow = rows.isEmpty ? nil : rows.count - 1 }
    }

    /// Each layer's rows, by layer index (empty for a hidden layer), from the last full build.
    private(set) var layerRowRanges: [Range<Int>] = []
    private var rowsBuiltRevision = -1

    static func rowRanges(_ rows: [TimelineRow], layerCount: Int) -> [Range<Int>] {
        var counts = [Int](repeating: 0, count: layerCount)
        for row in rows where row.layerIndex < layerCount { counts[row.layerIndex] += 1 }
        var start = 0
        return counts.map { count in
            defer { start += count }
            return start..<(start + count)
        }
    }

    /// Shows a drag's edit. The session's change notification (`sessionDidChange`) brings the rows and
    /// canvases up to date with only the layers the edit touched.
    func previewEdit(_ composition: Composition, touching layers: Set<UUID>) {
        session.previewInteractiveEdit(composition)
    }

    enum RowUpdate { case unchanged, replaced, needsRebuild }

    /// After an edit that kept the same layers in the same order and the same outline state, rebuilds
    /// only the rows of layers that changed (`layers`, or every layer when nil) — and leaves the row
    /// list untouched when their rows came out the same (a key drag, a scrub).
    func updateRowsIncrementally(from old: Composition?, to new: Composition?, layers: Set<UUID>?) -> RowUpdate {
        guard let old, let new, old.id == new.id, rowsBuiltRevision == outlineRevision, old.layers.count == new.layers.count,
              layerRowRanges.count == new.layers.count, old.hidesShyLayers == new.hidesShyLayers, outline.search.isEmpty else { return .needsRebuild }
        var replaced = false
        let indices: [Int] = layers.map { ids in new.layers.indices.filter { ids.contains(new.layers[$0].id) } } ?? Array(new.layers.indices)
        for i in indices {
            let a = old.layers[i], b = new.layers[i]
            guard a.id == b.id else { return .needsRebuild }
            if a == b { continue }
            if new.hidesShyLayers && (a.switches.isShy || b.switches.isShy) {
                if a.switches.isShy != b.switches.isShy { return .needsRebuild }
                continue
            }
            var own: [TimelineRow] = []
            TimelineRowBuilder.layerRows(b, index: i, state: outline, search: "", trees: trees, into: &own)
            let range = layerRowRanges[i]
            guard own.count == range.count else { return .needsRebuild }
            if own.elementsEqual(rows[range]) { continue }
            rows.replaceSubrange(range, with: own)
            replaced = true
        }
        if replaced { updateLayout() }
        return replaced ? .replaced : .unchanged
    }

    /// Rebuilds rows now when twirl or reveal state changed (callers that change `outline` call this).
    func outlineDidChange() {
        if rowsNeedRebuild { rebuildRows() }
        requestFrames()
    }

    // MARK: Geometry (panel coordinates)

    var canvasTop: CGFloat { Theme.Timeline.toolbarHeight }
    var canvasHeight: CGFloat { max(bounds.height - canvasTop, 1) }
    var effectiveOutlineWidth: CGFloat {
        let desired = outlineWidth ?? columns.contentWidth
        return min(max(desired, Theme.Timeline.outlineMinWidth), max(bounds.width - (outlineWidth == nil ? 360 : 160), Theme.Timeline.outlineMinWidth))
    }
    var outlineFrame: CGRect { CGRect(x: 0, y: canvasTop, width: effectiveOutlineWidth, height: canvasHeight) }
    var dividerFrame: CGRect { CGRect(x: outlineFrame.maxX, y: canvasTop, width: Theme.Timeline.dividerWidth, height: canvasHeight) }
    var timeFrame: CGRect {
        let x = dividerFrame.maxX
        return CGRect(x: x, y: canvasTop, width: max(bounds.width - x, 1), height: canvasHeight)
    }
    var timeWidth: CGFloat { timeFrame.width }
    var rowsHeight: CGFloat { max(canvasHeight - Theme.Timeline.rulerHeight - Theme.Timeline.footerHeight, 0) }
    var rate: FrameRate { shownComposition?.frameRate ?? .fps30 }

    func updateLayout() {
        metrics = TimelineLayout(rowHeights: rows.map(\.height), scrollY: 0, rowsTop: Theme.Timeline.rulerHeight, rowsHeight: rowsHeight,
                                timeWidth: timeWidth, pointsPerSecond: pointsPerSecond, start: startTime)
        scrollY = min(max(scrollY, 0), metrics.maxScrollY)
        metrics.scrollY = scrollY
        updateAnimatedValueFlag()
    }

    /// Applies a scroll or zoom change to the cached layout (cheaper than rebuilding the row tops).
    private func viewStateDidChange() {
        metrics.rowsHeight = rowsHeight
        metrics.timeWidth = timeWidth
        scrollY = min(max(scrollY, 0), metrics.maxScrollY)
        metrics.scrollY = scrollY
        metrics.pointsPerSecond = pointsPerSecond
        metrics.start = startTime
        updateAnimatedValueFlag()
        fieldEditor.reposition()
        updatePlayhead()
        requestFrames()
    }

    public override func layout() {
        super.layout()
        toolbar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: Theme.Timeline.toolbarHeight)
        outlineCanvas.frame = outlineFrame
        timeCanvas.frame = timeFrame
        inputView.frame = CGRect(x: 0, y: canvasTop, width: bounds.width, height: canvasHeight)
        footer.frame = CGRect(x: 0, y: bounds.height - Theme.Timeline.footerHeight, width: outlineFrame.width, height: Theme.Timeline.footerHeight)
        emptyLabel.sizeToFit()
        // Under the column headers, in the outline (where the layers will appear).
        emptyLabel.frame = CGRect(x: Theme.space4, y: canvasTop + Theme.Timeline.rulerHeight + Theme.space5,
                                  width: max(outlineFrame.width - Theme.space4 * 2, 10), height: emptyLabel.frame.height)
        // A fitted ruler stays fitted as the panel grows or shrinks (the whole composition in view).
        if let composition = shownComposition, followsFit, timeWidth > 40 {
            fitTime(composition)
        }
        viewStateDidChange()
    }
    /// True while the time area shows the whole composition because it was fitted (not zoomed or
    /// scrolled by hand since): a resize refits it.
    private(set) var followsFit = true

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        palette = nil
        shownPlayhead = nil
        updatePlayhead()
        toolbar.needsDisplay = true
        requestFrames()
    }

    var currentPalette: TimelinePalette {
        if let palette { return palette }
        let made = TimelinePalette(appearance: effectiveAppearance)
        palette = made
        return made
    }

    func requestFrames(outline: Bool = true, time: Bool = true) {
        if outline { requestOutlineFrame() }
        if time { requestTimeFrame() }
    }

    func requestOutlineFrame() {
        changeActivity.outlineRequests += 1
        outlineCanvas.requestFrame()
    }

    func requestTimeFrame() {
        changeActivity.timeRequests += 1
        timeCanvas.requestFrame()
    }

    private func columnsDidChange() {
        fieldEditor.cancel()
        needsLayout = true
        toolbar.needsLayout = true
        footer.refresh()
        requestFrames(time: false)
    }

    private func graphEditorDidToggle() {
        graphRanges = nil
        toolbar.refresh()
        requestFrames(outline: false)
    }

    // MARK: Scrolling and zooming

    /// Scrolls the rows so content `y` is at the top.
    func scroll(toY y: CGFloat) {
        let clamped = min(max(y, 0), metrics.maxScrollY)
        guard clamped != scrollY else { return }
        scrollY = clamped
        viewStateDidChange()
    }

    /// Keeps row `index` in view.
    func scrollToReveal(row index: Int) {
        guard rows.indices.contains(index) else { return }
        let top = metrics.rowTops[index], bottom = metrics.rowTops[index + 1]
        if top < scrollY { scroll(toY: top) }
        else if bottom > scrollY + rowsHeight { scroll(toY: bottom - rowsHeight) }
    }

    var visibleDuration: MediaTime { metrics.duration(ofWidth: max(timeWidth - TimelineLayout.leadingInset * 2, 1)) }

    /// The furthest the left edge can scroll: the composition's end at the right edge.
    var maxStartTime: MediaTime {
        guard let composition = shownComposition else { return .zero }
        return max(.zero, composition.duration - visibleDuration)
    }

    func scrollTime(toStart time: MediaTime) {
        let clamped = min(max(time, .zero), maxStartTime)
        guard clamped != startTime else { return }
        startTime = clamped
        viewStateDidChange()
    }

    /// The most zoomed-out view shows the whole composition.
    var minPointsPerSecond: Double {
        guard let composition = shownComposition, composition.duration > .zero else { return TimelineLayout.minPointsPerSecond }
        return max(Double(timeWidth - TimelineLayout.leadingInset * 2) / composition.duration.seconds, TimelineLayout.minPointsPerSecond)
    }

    /// Zooms to `newValue` points per second, keeping the time under `anchorX` (time-area x) in place.
    func zoom(to newValue: Double, aboutX anchorX: CGFloat? = nil) {
        let clamped = min(max(newValue, minPointsPerSecond), TimelineLayout.maxPointsPerSecond(for: rate))
        guard clamped != pointsPerSecond else { return }
        let anchor = anchorX ?? playheadAnchorX()
        let zoomed = metrics.zoomed(to: clamped, about: anchor)
        followsFit = false
        pointsPerSecond = clamped
        metrics.pointsPerSecond = clamped
        startTime = min(zoomed.start, maxStartTime)
        viewStateDidChange()
    }

    private func playheadAnchorX() -> CGFloat {
        let x = metrics.x(for: session.currentTime)
        return x >= 0 && x <= timeWidth ? x : timeWidth / 2
    }

    func zoomIn() { zoom(to: pointsPerSecond * 1.5) }
    func zoomOut() { zoom(to: pointsPerSecond / 1.5) }

    /// True when the whole composition is in view.
    var isFitted: Bool { pointsPerSecond <= minPointsPerSecond * 1.0001 }

    /// `;` — the whole composition, or (when it already shows) frame level about the playhead.
    func toggleFit() {
        if isFitted { zoom(to: 24 * max(rate.fps, 1), aboutX: playheadAnchorX()) }
        else if let composition = shownComposition { fitTime(composition) }
    }

    func fitTime(_ composition: Composition) {
        followsFit = true
        pointsPerSecond = minPointsPerSecond
        startTime = .zero
        viewStateDidChange()
    }

    // MARK: Playhead

    private func playheadDidMove(_ time: MediaTime) {
        if session.preview.isPlaying { followPlayhead(time) }
        updatePlayhead()
        toolbar.showTime(time, rate: rate, frames: showsFrames)
        // Values at the playhead change only for animated rows; nothing else redraws.
        if visibleValuesAnimate { requestOutlineFrame() }
    }

    func cacheDidChange() {
        // The engine reports status after every edit and every frame it caches — several times per
        // drag step. The strip is checked once at the time canvas's next display refresh (or with the
        // frame already due there, which reads the states itself), and redrawn only when it would
        // differ. Off screen (tests, snapshots) it is checked now.
        if timeCanvas.isFramePending { return }
        if !timeCanvas.requestCheck(), cacheStripNeedsFrame() { requestTimeFrame() }
    }

    /// Reads the engine's cache states for the visible frames: true when the strip as drawn differs
    /// (the frame then draws what was read).
    func cacheStripNeedsFrame() -> Bool {
        guard let composition = shownComposition else { return false }
        let facts = cacheStripFacts(for: composition)
        changeActivity.cacheStripChecks += 1
        guard facts != drawnCacheStrip else { changeActivity.cacheStripSkips += 1; return false }
        freshCacheStrip = facts
        return true
    }

    /// Keeps the playhead in view while playing (a page at a time).
    private func followPlayhead(_ time: MediaTime) {
        let x = metrics.x(for: time)
        if x > timeWidth - 2 || x < 0 { scrollTime(toStart: time - metrics.duration(ofWidth: timeWidth * 0.05)) }
    }

    private struct PlayheadFacts: Equatable {
        var x: CGFloat
        var visible: Bool
        var bottom: CGFloat
        var appearance: NSAppearance.Name
    }
    private var shownPlayhead: PlayheadFacts?

    /// Moves the playhead layers (no canvas redraws when only the playhead moves).
    func updatePlayhead() {
        let area = timeFrame
        let x = area.minX + metrics.x(for: session.currentTime)
        let visible = shownComposition != nil && x >= area.minX - 1 && x <= area.maxX + 1
        let appearance = effectiveAppearance
        let scale = window?.backingScaleFactor ?? 2
        let pixelX = (x * scale).rounded() / scale
        let bottom = area.minY + Theme.Timeline.rulerHeight + rowsHeight
        let facts = PlayheadFacts(x: pixelX, visible: visible, bottom: bottom, appearance: appearance.name)
        guard facts != shownPlayhead else { return }
        shownPlayhead = facts
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let color = Theme.NS.playhead.cgColor(in: appearance)
        playheadLine.isHidden = !visible
        playheadHead.isHidden = !visible
        playheadLine.backgroundColor = color
        let headBottom = area.minY + Theme.Timeline.rulerHeight - Theme.Timeline.cacheStripHeight
        playheadLine.frame = CGRect(x: pixelX, y: headBottom, width: 1, height: max(bottom - headBottom, 0))
        let head = CGMutablePath()
        let size: CGFloat = 5.5
        let centre = pixelX + 0.5
        let top = area.minY + Theme.Timeline.workAreaHeight + 2
        head.move(to: CGPoint(x: centre - size, y: top))
        head.addLine(to: CGPoint(x: centre + size, y: top))
        head.addLine(to: CGPoint(x: centre + size, y: headBottom - 6))
        head.addLine(to: CGPoint(x: centre, y: headBottom))
        head.addLine(to: CGPoint(x: centre - size, y: headBottom - 6))
        head.closeSubpath()
        playheadHead.path = head
        playheadHead.fillColor = color
        CATransaction.commit()
    }

    /// The playhead's x in the panel's coordinates (nil when off screen), for tests and snapshots.
    var playheadX: CGFloat? { playheadLine.isHidden ? nil : playheadLine.frame.minX }

    func updateAnimatedValueFlag() {
        guard let composition = shownComposition else { visibleValuesAnimate = false; return }
        visibleValuesAnimate = metrics.visibleRows.contains { index in
            let row = rows[index]
            guard row.kind == .property, composition.layers.indices.contains(row.layerIndex),
                  let property = composition.layers[row.layerIndex].property(at: row.path) else { return false }
            return property.isAnimated || property.expression != nil
        }
    }

    // MARK: Lookups

    /// The layer a row belongs to, from the shown composition.
    func layer(of row: TimelineRow) -> Layer? {
        guard let composition = shownComposition, composition.layers.indices.contains(row.layerIndex),
              composition.layers[row.layerIndex].id == row.layerID else { return shownComposition?.layer(row.layerID) }
        return composition.layers[row.layerIndex]
    }

    func address(_ row: TimelineRow) -> PropertyAddress? {
        shownComposition.map { PropertyAddress(compositionID: $0.id, layerID: row.layerID, path: row.path) }
    }

    /// The keys shown as selected (a marquee in progress, or the session's selection).
    var displayedKeySelection: Set<KeyframeRef> { liveKeySelection ?? shownSelection.keyframes }

    /// The playhead, read from the engine (not observable).
    var currentTime: MediaTime { session.preview.currentTime }

    // MARK: Diagnostics, snapshots and the bench

    /// Frames both canvases have drawn (on screen or off).
    public var presentedFrameCount: Int { outlineCanvas.presentedFrameCount + timeCanvas.presentedFrameCount }

    /// True when nothing is scheduled: no canvas frame is waiting.
    public var isIdle: Bool { !outlineCanvas.isFramePending && !timeCanvas.isFramePending && gesture == nil }

    /// Draw offscreen only (tests and the snapshot runner): canvases never present to the screen.
    public var rendersOffscreen: Bool {
        get { outlineCanvas.rendersOffscreen }
        set {
            outlineCanvas.rendersOffscreen = newValue
            timeCanvas.rendersOffscreen = newValue
        }
    }

    /// The whole panel drawn off screen at `scale`, the Metal canvases included (`cacheDisplay` can't see
    /// Metal content, so each canvas's own offscreen image is drawn into the capture).
    public func snapshotImage(scale: CGFloat = 2) -> CGImage? {
        layoutSubtreeIfNeeded()
        let width = Int((bounds.width * scale).rounded()), height = Int((bounds.height * scale).rounded())
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: 0, y: bounds.height)
        context.scaleBy(x: 1, y: -1)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            context.setFillColor(Theme.NS.bg.cgColor)
            context.fill(bounds)
        }
        if let image = outlineCanvas.renderImage(scale: scale) { draw(image, in: outlineCanvas.frame, context: context) }
        if let image = timeCanvas.renderImage(scale: scale) { draw(image, in: timeCanvas.frame, context: context) }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            context.setFillColor(Theme.NS.line.cgColor)
            context.fill(dividerFrame)
        }
        for view in subviews where !view.isHidden && view !== outlineCanvas && view !== timeCanvas && view !== inputView {
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            rep.size = view.bounds.size
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let image = rep.cgImage else { continue }
            draw(image, in: view.frame, context: context)
        }
        if !playheadLine.isHidden {
            context.setFillColor(playheadLine.backgroundColor ?? .black)
            context.fill(playheadLine.frame)
            if let path = playheadHead.path {
                context.addPath(path)
                context.setFillColor(playheadHead.fillColor ?? .black)
                context.fillPath()
            }
        }
        return context.makeImage()
    }

    private func draw(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    /// CPU seconds to build and encode one frame of each canvas (release builds: the bench's number).
    public func measureFrame(scale: CGFloat = 2) -> (outline: Double, time: Double) {
        (outlineCanvas.measureFrame(scale: scale), timeCanvas.measureFrame(scale: scale))
    }
}

/// What a gesture draws over the canvases.
struct TimelineOverlay: Equatable {
    /// A marquee in time-canvas coordinates.
    var marquee: CGRect?
    /// The snap line, time-canvas x.
    var snapX: CGFloat?
    /// The insertion line for reordering layers or dropping footage, canvas y.
    var insertionY: CGFloat?
    /// A pick whip being dragged, in outline-canvas coordinates, and the row it is over.
    var pickWhip: PickWhipLine?
    /// A short readout near the pointer (the change in time while dragging), time-canvas coordinates.
    var readout: Readout?
    /// The row under the pointer.
    var hoverRow: Int?
    /// The layer row an effect or preset being dragged would apply to.
    var dropTargetRow: Int?

    struct PickWhipLine: Equatable {
        var from: CGPoint
        var to: CGPoint
        var targetRow: Int?
        var isValid: Bool
    }

    struct Readout: Equatable {
        var text: String
        var point: CGPoint
    }

    /// What the outline canvas draws of the overlay.
    struct OutlineParts: Equatable {
        var insertionY: CGFloat?
        var pickWhip: PickWhipLine?
        var hoverRow: Int?
        var dropTargetRow: Int?
    }

    /// What the time canvas draws of the overlay.
    struct TimeParts: Equatable {
        var marquee: CGRect?
        var snapX: CGFloat?
        var insertionY: CGFloat?
        var readout: Readout?
    }

    var outlineParts: OutlineParts { OutlineParts(insertionY: insertionY, pickWhip: pickWhip, hoverRow: hoverRow, dropTargetRow: dropTargetRow) }
    var timeParts: TimeParts { TimeParts(marquee: marquee, snapX: snapX, insertionY: insertionY, readout: readout) }
}

/// Every key time of a layer (composition time), for the summary on its row; rebuilt only when the
/// layer changes.
final class LayerSummaryCache {
    private var entries: [UUID: (layer: Layer, times: [MediaTime])] = [:]

    func times(for layer: Layer) -> [MediaTime] {
        if let entry = entries[layer.id], entry.layer == layer { return entry.times }
        var set = Set<MediaTime>()
        for (_, property) in layer.animatedProperties() { for key in property.keyframes { set.insert(layer.startTime + key.time) } }
        let times = set.sorted()
        entries[layer.id] = (layer, times)
        return times
    }

    func prune(keeping ids: Set<UUID>) {
        if entries.count > ids.count * 2 + 16 { entries = entries.filter { ids.contains($0.key) } }
    }
}
