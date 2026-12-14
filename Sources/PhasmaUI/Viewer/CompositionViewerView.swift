// OWNER: Viewer workstream. The Composition panel: the picture (PhasmaRender's `ViewerView`, fed by the
// preview's frames) and over it everything a person manipulates directly — selection boxes and
// handles, anchor points, motion paths, mask and shape paths, the pen and shape tools, text edited in
// place, guides, rulers and grids — with the footer's view controls.
//
// The workspace hosts it with `init(session:)`. It follows the project itself through
// `session.observeChanges` (one `SessionChange` per edit and per drag step) and rebuilds the overlay
// only when the change can have moved something it draws; the session's selection and tool are
// followed with observation tracking, the playhead with `preview.observeTime`, never through SwiftUI.
import AppKit
import Observation
import PhasmaCore
import PhasmaEngine
import PhasmaRender

public final class CompositionViewerView: NSView {
    public let session: EditorSession
    /// The Metal view that shows the picture. Overlays are drawn in views above it, positioned from
    /// its `pictureRect`.
    public let viewer = ViewerView()
    let overlay = ViewerOverlayView()
    let textInput = TextInputView()
    let controller: ViewerController
    let footer: ViewerFooterBar
    let topRuler = ViewerRulerView(.horizontal)
    let leftRuler = ViewerRulerView(.vertical)
    /// The square where the rulers meet.
    let rulerCorner = ViewerRulerCorner()

    private var frames: EngineObservation?
    private var times: EngineObservation?
    private let pictureWidth = PictureWidth()
    private let holdsSnapshot = SnapshotGate()
    private var caretTimer: Timer?
    /// True while the session's snapshot (F5) is shown in place of the picture.
    private(set) var isShowingSnapshot = false
    private var lastCompositionID: UUID?
    private var lastTool: Tool
    private var changeToken: UUID?
    /// The composition settings last applied to the picture view (assigned again only when they differ).
    private var appliedPicture: (size: PixelSize, background: RGBAColor, rate: FrameRate)?
    /// The stage's size and backing scale at the last layout (the overlay is rebuilt when they change).
    private var laidOutGeometry: (CGSize, CGFloat)?
    /// The composition's size as last applied to the picture (untracked: read in `layout()`).
    private var shownCompositionSize: PixelSize { appliedPicture?.size ?? PixelSize(width: 1920, height: 1080) }

    /// What the viewer did for the changes it followed, for the bench and tests: exclusive counts and
    /// main-thread time (the time is the viewer's own work only, never another panel's).
    public var activity: ViewerActivity { controller.activity }

    public init(session: EditorSession) {
        self.session = session
        controller = ViewerController(session: session)
        footer = ViewerFooterBar(target: Self.placeholderTarget)
        lastTool = session.tool
        super.init(frame: .zero)
        retarget(footer)
        wantsLayer = true
        clipsToBounds = true
        addSubview(viewer)
        addSubview(overlay)
        overlay.addSubview(textInput)
        addSubview(topRuler)
        addSubview(leftRuler)
        addSubview(rulerCorner)
        addSubview(footer)
        overlay.controller = controller
        textInput.controller = controller
        for ruler in [topRuler, leftRuler] {
            ruler.controller = controller
            ruler.overlay = overlay
        }
        controller.mappingProvider = { [unowned self] in self.mapping }
        controller.viewSize = { [unowned self] in self.overlay.bounds.size }
        controller.backingScale = { [unowned self] in self.backingScale }
        controller.onSceneChange = { [unowned self] scene in self.sceneDidChange(scene) }
        controller.onViewportChange = { [unowned self] _ in self.applyViewport() }
        controller.onTextEditingChange = { [unowned self] editing in self.textEditingDidChange(editing) }
        controller.onTextNeedsFocus = { [unowned self] in self.focusTextInput() }
        textInput.onFocusChange = { [unowned self] focused in self.updateCaretBlink(focused: focused) }
        textInput.layerToView = { [unowned self] in self.textLayerToView() }
        overlay.onPointerMove = { [unowned self] point in
            let p = point.map { self.mapping.composition($0) }
            self.topRuler.pointer = p?.x
            self.leftRuler.pointer = p?.y
        }
        session.viewerState.activeViewer = self

        let width = pictureWidth
        let gate = holdsSnapshot
        frames = session.preview.observeFrames { [sink = viewer.frameSink, weak self] preview in
            // While the snapshot shows, the picture stays on it.
            guard !gate.isHolding else { return }
            sink.enqueue(preview.frame)
            if width.update(preview.frame.size.width) {
                Task { @MainActor [weak self] in self?.applyViewport() }
            }
        }
        times = session.preview.observeTime { [weak self] _ in
            Task { @MainActor [weak self] in self?.timeDidChange() }
        }
        observeSession()
        changeToken = session.observeChanges { [weak self] change in self?.sessionDidChange(change) }
        projectDidChange(session.project)
    }

    isolated deinit {
        if let changeToken { session.removeChangeObserver(changeToken) }
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) { fatalError("CompositionViewerView is created in code") }

    /// The footer is built before `self` exists; its controls are pointed here afterwards.
    private static let placeholderTarget = NSObject()

    private func retarget(_ view: NSView) {
        if let control = view as? NSControl, control.target === Self.placeholderTarget { control.target = self }
        for sub in view.subviews { retarget(sub) }
    }

    public override var isFlipped: Bool { true }

    var backingScale: CGFloat { window?.backingScaleFactor ?? 2 }

    // MARK: Layout

    public override func layout() {
        super.layout()
        let rulers = session.viewerState.showsRulers
        let r = rulers ? Theme.Viewer.rulerThickness : 0
        let footerHeight = Theme.Viewer.footerHeight
        footer.frame = CGRect(x: 0, y: bounds.height - footerHeight, width: bounds.width, height: footerHeight)
        let stage = CGRect(x: r, y: r, width: max(bounds.width - r, 0), height: max(bounds.height - footerHeight - r, 0))
        viewer.frame = stage
        overlay.frame = stage
        textInput.frame = overlay.bounds
        topRuler.isHidden = !rulers
        leftRuler.isHidden = !rulers
        rulerCorner.isHidden = !rulers
        rulerCorner.frame = CGRect(x: 0, y: 0, width: r, height: r)
        topRuler.frame = CGRect(x: r, y: 0, width: stage.width, height: r)
        leftRuler.frame = CGRect(x: 0, y: r, width: r, height: stage.height)
        // AppKit (macOS 26) records the observable state `layout()` reads and lays the view out again
        // when any of it changes. The viewport is applied from untracked facts (the composition size
        // as last applied), and the overlay scene — which reads the project, the selection and the
        // time — is rebuilt here only when the stage changed size; `sessionDidChange` rebuilds it for
        // edits. Otherwise every edit and every drag step would lay the viewer out and build its
        // scene a second time.
        let geometry = (stage.size, backingScale)
        let resized = laidOutGeometry.map { $0.0 != geometry.0 || $0.1 != geometry.1 } ?? true
        laidOutGeometry = geometry
        applyViewport(refreshingOverlay: resized)
    }

    public override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        applyViewport()
    }

    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        viewer.stageColor = Theme.Viewer.stage.cgColor(in: effectiveAppearance)
        controller.refresh()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        viewer.stageColor = Theme.Viewer.stage.cgColor(in: effectiveAppearance)
        if window != nil { session.viewerState.activeViewer = self }
        applyViewport()
    }

    // MARK: The mapping

    /// Composition pixels ↔ overlay points, from where the picture really is.
    var mapping: ViewMapping {
        let size = shownCompositionSize
        let rect = viewer.convert(viewer.pictureRect, to: overlay)
        return ViewMapping(pictureRect: rect, compositionSize: size)
    }

    /// The viewport as `ViewerView` takes it: its `.scale` counts screen pixels per *frame* pixel, and
    /// frames may be rendered at a lower resolution than the composition.
    func applyViewport(refreshingOverlay: Bool = true) {
        let composition = shownCompositionSize
        let viewport = controller.viewport
        let size = overlay.bounds.size
        let backing = backingScale
        let frameWidth = pictureWidth.value ?? composition.width
        let ratio = frameWidth > 0 ? Double(composition.width) / Double(frameWidth) : 1
        let zoom: ViewerView.Zoom
        switch viewport.zoom {
        case .fit: zoom = .fit
        default:
            let ppp = viewport.pointsPerPixel(viewSize: size, compositionSize: composition, backingScale: backing)
            zoom = .scale(Double(ppp * backing) * ratio)
        }
        if viewer.zoom != zoom { viewer.zoom = zoom }
        // ViewerView's pan is y up; ours is y down.
        let pan = viewport.zoom == .fit ? .zero : CGPoint(x: viewport.pan.x, y: -viewport.pan.y)
        if viewer.panOffset != pan { viewer.panOffset = pan }
        footer.updateZoom(viewport.zoom, percent: viewport.percent(viewSize: size, compositionSize: composition, backingScale: backing))
        if refreshingOverlay { controller.refresh() }
        updateRulers()
    }

    // MARK: Following the session

    /// Brings everything up to date with the project now shown (a full refresh). The viewer follows
    /// edits by itself (`session.observeChanges`); hosts and tests may still call this.
    public func projectDidChange(_ project: Project) { BenchProbe.measure("viewer project change") { projectDidChangeNow(project) } }

    private func projectDidChangeNow(_ project: Project) {
        guard let composition = session.composition else {
            lastCompositionID = nil
            appliedPicture = nil
            viewer.display(nil)
            controller.compositionDidChange(.everything, composition: nil)
            return
        }
        if composition.id != lastCompositionID {
            lastCompositionID = composition.id
            pictureWidth.reset()
            controller.endTextEditing(commit: true)
            controller.viewport = Viewport()
        }
        applyOptions()
        if !applyPictureSettings(composition) { applyViewport() }
        controller.compositionDidChange(.everything, composition: composition)
    }

    /// One change to the shown project: the picture's settings when the composition's changed, and the
    /// overlay only when the change can have moved something it draws.
    private func sessionDidChange(_ change: SessionChange) {
        BenchProbe.measure("viewer change") {
            let started = ContinuousClock.now
            defer { controller.activity.changeTime += ContinuousClock.now - started }
            controller.activity.changes += 1
            guard let composition = session.composition, composition.id == lastCompositionID else {
                projectDidChangeNow(session.project)
                return
            }
            applyPictureSettings(composition)
            let damage = CompositionDamage.of(change, old: controller.shownComposition, new: composition)
            controller.compositionDidChange(damage, composition: composition)
        }
    }

    /// Gives the picture view the composition's size and background, touching it only when they
    /// differ (each of its setters asks for a Metal frame). Returns true when the viewport was applied.
    @discardableResult
    private func applyPictureSettings(_ composition: Composition) -> Bool {
        let settings = (size: composition.size, background: composition.backgroundColor, rate: composition.frameRate)
        if let applied = appliedPicture, applied.size == settings.size, applied.background == settings.background, applied.rate == settings.rate {
            return false
        }
        let sizeChanged = appliedPicture?.size != settings.size
        if appliedPicture?.background != settings.background {
            let color = settings.background
            viewer.pictureBackground = CGColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1)
            controller.activity.pictureRequests += 1
        }
        appliedPicture = settings
        viewer.setPictureSize(composition.size)
        footer.timeLabel.stringValue = Timecode.string(for: session.currentTime, rate: composition.frameRate)
        if sizeChanged { applyViewport() }
        return sizeChanged
    }

    private func observeSession() {
        withObservationTracking {
            _ = session.selection
            _ = session.tool
            _ = session.activeCompositionID
            // Not the project: the host calls `projectDidChange` after every edit and drag step, and
            // following it here too would build the overlay scene twice per change.
            let state = session.viewerState
            _ = state.showsTransparencyGrid; _ = state.showsSafeMargins; _ = state.showsGrid; _ = state.showsGuides
            _ = state.showsRulers; _ = state.showsLayerControls; _ = state.showsPaths; _ = state.locksGuides
            _ = state.showsCenterCross; _ = state.showsRuleOfThirds
            _ = state.pointPick; _ = state.gridSpacing; _ = state.gridSubdivisions
            let extras = session.extras
            _ = extras.isShowingSnapshot; _ = extras.snapshot; _ = extras.resolution
            _ = session.tracking
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.observeSession()
                self.stateDidChange()
            }
        }
    }

    /// Applies what observation would after the next main-queue hop (tests drive it directly).
    func sessionDidChangeForTests() { stateDidChange() }

    private func stateDidChange() { BenchProbe.measure("viewer session change") { stateDidChangeNow() } }

    private func stateDidChangeNow() {
        if session.composition?.id != lastCompositionID { projectDidChange(session.project) }
        if session.tool != lastTool {
            lastTool = session.tool
            controller.toolDidChange()
        }
        updateSnapshot()
        applyOptions()
        controller.selectionDidChange()
    }

    private func applyOptions() {
        let state = session.viewerState
        if viewer.showsTransparency != state.showsTransparencyGrid { viewer.showsTransparency = state.showsTransparencyGrid }
        var overlays: ViewerView.Overlays = []
        if state.showsSafeMargins { overlays.insert(.safeMargins) }
        if state.showsCenterCross { overlays.insert(.centerCross) }
        if state.showsRuleOfThirds { overlays.insert(.ruleOfThirds) }
        if viewer.overlays != overlays { viewer.overlays = overlays }
        footer.updateToggles(state, showingSnapshot: isShowingSnapshot, hasSnapshot: session.extras.snapshot != nil)
        footer.updateResolution(session.extras.resolution)
        if topRuler.isHidden == state.showsRulers { needsLayout = true }
    }

    private func timeDidChange() {
        if let composition = session.composition {
            footer.timeLabel.stringValue = Timecode.string(for: session.currentTime, rate: composition.frameRate)
        }
        controller.refresh()
    }

    private func sceneDidChange(_ scene: OverlayScene) {
        overlay.scene = scene
        updateRulers()
    }

    private func updateRulers() {
        guard session.viewerState.showsRulers else { return }
        let m = mapping
        let size = appliedPicture?.size ?? PixelSize(width: 0, height: 0)
        topRuler.mapping = m
        leftRuler.mapping = m
        topRuler.compositionSize = size
        leftRuler.compositionSize = size
    }

    // MARK: Text editing

    private func textEditingDidChange(_ editing: Bool) {
        if editing {
            TextEditingFocus.editingDidBegin(in: self)
            focusTextInput()
            // Without a window (headless) nothing reports focus: blink as if focused.
            updateCaretBlink(focused: window == nil || window?.firstResponder === textInput)
        } else {
            TextEditingFocus.editingDidEnd(in: self)
            updateCaretBlink(focused: false)
            textInput.inputContext?.discardMarkedText()
            // Ended here (Escape, a click on the picture, a tool): the viewer keeps the keys. Ended
            // because focus is moving elsewhere: whoever receives it keeps it.
            if window?.firstResponder === textInput, !textInput.isReleasingFocus { window?.makeFirstResponder(overlay) }
        }
    }

    /// Gives the text being edited the keys (after a click in it, or when editing begins).
    private func focusTextInput() {
        guard controller.textController != nil, let window, window.firstResponder !== textInput else { return }
        window.makeFirstResponder(textInput)
    }

    /// A press elsewhere in the window is about to be dispatched (`TextEditingFocus`): commit the text
    /// first so the press acts on the committed project.
    func endTextEditingForPress() { controller.endTextEditing(commit: true) }

    /// The caret blinks only while the text has the keys; it is hidden while focus is elsewhere (the
    /// Character panel's fields), and the timer stops with the edit.
    private func updateCaretBlink(focused: Bool) {
        let blinks = focused && controller.textController != nil
        guard blinks != (caretTimer != nil) else { return }
        caretTimer?.invalidate()
        caretTimer = nil
        guard blinks else { return }
        controller.caretVisible = true
        caretTimer = Timer.scheduledTimer(withTimeInterval: Theme.Viewer.caretBlink, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.controller.textController != nil else { return }
                self.controller.caretVisible.toggle()
                self.controller.refresh()
            }
        }
    }

    /// True while the caret's blink timer runs (tests).
    var isCaretBlinking: Bool { caretTimer != nil }

    private func textLayerToView() -> Affine2 {
        guard let text = controller.textController, let composition = session.composition else { return .identity }
        let world = Affine2(session.preview.evaluator.worldMatrix(of: text.layerID, in: composition.id, at: session.currentTime))
        return mapping.transform * world
    }

    // MARK: Snapshots

    /// The viewer as it looks — stage, picture and overlays, plus the rulers and footer — drawn
    /// offscreen (for the Shell's snapshot runner). Metal content comes from `ViewerView.snapshotImage()`.
    public func snapshotImage() async throws -> CGImage? {
        layoutSubtreeIfNeeded()
        let scale = backingScale
        let width = Int((bounds.width * scale).rounded()), height = Int((bounds.height * scale).rounded())
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Draw in y-down points.
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: scale, y: -scale)
        controller.refresh()
        if let picture = try await viewer.snapshotImage() {
            ctx.saveGState()
            let r = viewer.frame
            ctx.translateBy(x: r.minX, y: r.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(picture, in: CGRect(origin: .zero, size: r.size))
            ctx.restoreGState()
        }
        ctx.saveGState()
        ctx.translateBy(x: overlay.frame.minX, y: overlay.frame.minY)
        ctx.clip(to: CGRect(origin: .zero, size: overlay.bounds.size))
        OverlayRenderer.draw(controller.scene, in: ctx, bounds: overlay.bounds)
        ctx.restoreGState()
        for view in [topRuler, leftRuler, rulerCorner, footer] as [NSView] where !view.isHidden && view.bounds.width > 0 && view.bounds.height > 0 {
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let image = rep.cgImage else { continue }
            ctx.saveGState()
            ctx.translateBy(x: view.frame.minX, y: view.frame.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: CGRect(origin: .zero, size: view.frame.size))
            ctx.restoreGState()
        }
        return ctx.makeImage()
    }

    // MARK: Snapshot (F5): the session's frame shown in place of the picture

    private func updateSnapshot() {
        let extras = session.extras
        let show = extras.isShowingSnapshot && extras.snapshotFrame != nil
        guard show != isShowingSnapshot else { return }
        isShowingSnapshot = show
        holdsSnapshot.isHolding = show
        if show, let frame = extras.snapshotFrame {
            viewer.display(frame)
        } else {
            session.preview.seek(to: session.currentTime)
        }
    }

    // MARK: Commands the viewer answers while it has focus (the rest are the session's)

    /// Double-clicking a shape tool in the toolbar: a layer-sized mask or a composition-sized shape.
    public func makeFullSizeShape(with tool: Tool) { controller.makeFullSizeShape(tool) }

    @objc public func zoomIn(_ sender: Any?) { controller.zoom(by: 1) }
    @objc public func zoomOut(_ sender: Any?) { controller.zoom(by: -1) }
    @objc public func zoomToFit(_ sender: Any?) { controller.setViewport(Viewport(zoom: .fit)) }
    @objc public func zoomTo100(_ sender: Any?) { controller.setViewport(Viewport(zoom: .percent(1))) }
    public func zoomToFitUpTo100() { controller.setViewport(Viewport(zoom: .fitUpTo100)) }
    /// A zoom percentage (1 = 100%) about the view's centre.
    public func zoom(toPercent percent: Double) { controller.setViewport(Viewport(zoom: .percent(percent))) }

    @objc func chooseZoom(_ sender: NSPopUpButton) {
        switch sender.selectedItem?.representedObject {
        case let p as Double: zoom(toPercent: p)
        case let s as String where s == "fit100": zoomToFitUpTo100()
        default: zoomToFit(sender)
        }
    }

    @objc func chooseResolution(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String, let resolution = PreviewResolution(rawValue: raw) else { return }
        session.setPreviewResolution(resolution)
        pictureWidth.reset()
        session.preview.seek(to: session.currentTime)
    }
}

/// Whether the viewer is holding a snapshot (frames arriving are not shown). Written on the main
/// actor, read on the engine's thread.
nonisolated private final class SnapshotGate: @unchecked Sendable {
    private let lock = NSLock()
    private var holding = false
    var isHolding: Bool {
        get { lock.withLock { holding } }
        set { lock.withLock { holding = newValue } }
    }
}

/// The width of the frames arriving (they may be rendered at a fraction of the composition's size).
/// Written on the engine's thread, read on the main actor.
nonisolated private final class PictureWidth: @unchecked Sendable {
    private let lock = NSLock()
    private var width: Int?

    var value: Int? { lock.withLock { width } }

    /// Records a frame's width; true when it changed.
    func update(_ new: Int) -> Bool {
        lock.withLock {
            defer { width = new }
            return width != new
        }
    }

    func reset() { lock.withLock { width = nil } }
}
