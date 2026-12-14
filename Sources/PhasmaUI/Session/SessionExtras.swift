// OWNER: Shell workstream (W8). What the interface keeps about an open project beyond the document
// itself: the composition tabs and the breadcrumb back to where a nested composition was opened from,
// requests to reveal properties in the timeline, the render queue, recent effects, animation presets,
// the viewer snapshot and preview choices. One per session, made on first use. Observable, and like the
// session it changes rarely (never per frame).
import AppKit
import Observation
import PhasmaCore
import PhasmaEngine
import PhasmaMedia

/// A request for the timeline to show some properties of the selected layers (P, S, R, T, A, U, E, M),
/// as After Effects' reveal shortcuts do. The timeline (W9) follows `SessionExtras.revealRequest`; each
/// new request has a new `serial`, so the same reveal twice is two requests.
public struct PropertyRevealRequest: Hashable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case position, scale, rotation, opacity, anchorPoint
        /// U: properties with keyframes or expressions.
        case animated
        /// UU: properties that differ from their defaults.
        case modified
        /// E; MM: every mask property.
        case effects, masks
        /// M: mask paths. L: audio levels. F: mask feather.
        case maskPaths, audioLevels, maskFeather
        /// Exactly `paths` (Reveal in Timeline from the effect controls).
        case paths
    }

    public var kind: Kind
    public var layerIDs: Set<UUID>
    /// For `.paths`, and for the others the paths the reveal resolves to.
    public var paths: Set<PropertyPath>
    /// True with ⇧ held: add to what is already revealed.
    public var adding: Bool
    public var serial: Int
}

/// Where Time ▸ Preview plays: the work area or the whole composition.
public enum PreviewRange: String, Sendable, CaseIterable, Codable {
    case workArea, wholeComposition

    public var title: String { self == .workArea ? "Work Area" : "Entire Composition" }
}

/// Whether a footage item has a proxy, for the Project panel.
public enum ProxyState: Hashable, Sendable {
    case attached
    /// Attached, but the file isn't there: editing reads the original.
    case missing
}

@MainActor @Observable
public final class SessionExtras {
    /// Compositions open as tabs, in tab order. The active one is always among them.
    public internal(set) var openCompositionIDs: [UUID] = []
    /// The compositions the active one was reached from by opening nested layers, outermost first
    /// (the viewer's breadcrumb). Empty when it was opened directly.
    public internal(set) var trail: [UUID] = []
    public internal(set) var revealRequest: PropertyRevealRequest?
    /// Bumped when an effect was applied: the workspace brings Effect Controls forward
    /// (`WorkspaceState.follow(_:)`), without taking the keyboard from where it is.
    public internal(set) var effectControlsRequest = 0
    /// The last effects applied, newest first.
    public internal(set) var recentEffectIDs: [String] = []
    /// Saved animation presets (kept in the app's settings, shared by every project).
    var presets: [SavedAnimationPreset] = []
    /// Composition ▸ Take Snapshot (⇧F5): the frame on screen when it was taken; F5 shows it.
    public internal(set) var snapshot: CGImage?
    /// The same snapshot as the frame itself, which the viewer shows in place of the picture (F5).
    @ObservationIgnored public internal(set) var snapshotFrame: VideoFrame?
    public var isShowingSnapshot = false
    /// Preview panel choices.
    public var previewRange: PreviewRange = .workArea
    /// Cache Before Playback: Space fills the RAM preview first, as After Effects' option does.
    public var cachesBeforePlayback = false
    /// Mirrors of the engine's play state and loop/mute, for menus and the Preview panel.
    public internal(set) var isPlaying = false
    public internal(set) var loops = true
    public internal(set) var isMuted = false
    public internal(set) var resolution: PreviewResolution = .full
    /// Problems with the frame on screen (offline media, expression errors), for the status bar.
    public internal(set) var diagnostics: [PlanDiagnostic] = []
    /// The preview engine's state for the status bar and the Preview panel: filling the RAM preview,
    /// frames dropped in the last playback, and the cache's memory (to the nearest megabyte, read when
    /// playing or caching stops — never per frame; the statistics readout shows the live figure).
    public internal(set) var isCaching = false
    public internal(set) var droppedFrames = 0
    public internal(set) var cacheBytes: Int64 = 0
    /// What J and K visit when a timeline is showing: the times of its visible keys and markers and
    /// the work area's ends (the timeline sets it). Nil without a timeline: every key of the selected
    /// layers (all layers with none selected) and the composition markers.
    @ObservationIgnored public var visibleItemTimes: (() -> [MediaTime]?)?
    /// Background work the interface's own commands run (imports, proxies, motion tracking), with
    /// progress, beside the session's `jobs` (which only the session's own file can add to).
    public internal(set) var jobs: [SessionJob] = []
    /// Reads SVG files (`SVG.importArtwork`); tests and the self-test put a hand-built reader here.
    @ObservationIgnored public var svgReader: SVGReader = { url, rate, duration in try SVG.importArtwork(at: url, frameRate: rate, duration: duration) }
    /// Follows a region through a movie (`EngineServices.track`); tests put a hand-built tracker here.
    @ObservationIgnored public var motionTracker: MotionTracker?
    /// Turns a track into Position keys (`EngineServices.positionKeyframes`); tests replace it.
    @ObservationIgnored public var trackBaker: TrackBaker
    /// The analysis in progress, and the request and layer timing the shown track was made from.
    @ObservationIgnored var trackingTask: Task<Void, Never>?
    @ObservationIgnored var trackingJobID: UUID?
    @ObservationIgnored var analysedTrack: AnalysedTrack?
    /// Mirrors File ▸ Proxy ▸ Use Proxies (the media library's setting) for menus and panels.
    public internal(set) var usesProxies = false
    /// Which footage has a proxy (attached, or attached but its file is missing), for the Project
    /// panel's badges. Updated after committed changes only.
    public internal(set) var proxyStates: [UUID: ProxyState] = [:]
    @ObservationIgnored var proxyObservation: UUID?
    /// Proxies being made, by asset id (cancellable from the Project panel's menu).
    public internal(set) var proxyJobs: [UUID: UUID] = [:]
    @ObservationIgnored var proxyTasks: [UUID: Task<Void, Never>] = [:]
    /// The render queue (the engine's).
    public let renderQueue: PhasmaEngine.RenderQueue
    @ObservationIgnored weak var owner: EditorSession?
    @ObservationIgnored private var reportedStates: [UUID: RenderJob.State] = [:]
    @ObservationIgnored var revealSerial = 0
    @ObservationIgnored var statusObservation: EngineObservation?
    /// The engine's last status said it was playing or caching.
    @ObservationIgnored private var statusWasBusy = false
    /// The trailing read of the cache's size that is due, if any (see `scheduleCacheReading`).
    @ObservationIgnored private var pendingCacheReading: DispatchWorkItem?
    var cacheReadingPending: Bool { pendingCacheReading != nil }
    /// How long a change to the cache waits before its size is read (coalescing a drag's frames).
    static let cacheReadingInterval: Duration = .milliseconds(500)
    @ObservationIgnored var presetStore: UserDefaults

    init(session: EditorSession, presetStore: UserDefaults = .standard) {
        renderQueue = PhasmaEngine.RenderQueue(services: session.services)
        let services = session.services
        usesProxies = services.media.useProxies
        trackBaker = { result, request, layerID, compositionID, project in
            try services.positionKeyframes(for: result, of: request, layer: layerID, in: compositionID, project: project)
        }
        owner = session
        self.presetStore = presetStore
        presets = Self.loadPresets(from: presetStore)
        recentEffectIDs = presetStore.stringArray(forKey: Self.recentsKey) ?? []
        openCompositionIDs = session.activeCompositionID.map { [$0] } ?? []
        let preview = session.preview
        loops = preview.loops
        isMuted = preview.isMuted
        resolution = preview.resolution
        trackRenderQueue()
        noteProxies(in: session.project)
        proxyObservation = session.observeChanges { [weak self, weak session] change in
            guard change.phase == .committed, let self, let session else { return }
            self.noteProxies(in: session.project)
        }
        statusObservation = preview.observeStatus { [weak self] status in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.isPlaying != status.isPlaying { self.isPlaying = status.isPlaying }
                    if self.diagnostics != status.diagnostics { self.diagnostics = status.diagnostics }
                    if self.isCaching != status.isCaching { self.isCaching = status.isCaching }
                    if self.droppedFrames != status.droppedFrames { self.droppedFrames = status.droppedFrames }
                    // The cache grows with every frame cached — every frame of playback and every
                    // step of a drag or a scrub — so its size is read when playing or caching stops,
                    // and otherwise at most once per `cacheReadingInterval` (one trailing read),
                    // never per frame: the Preview panel and the statistics readout follow it.
                    // The live figure is the playback statistics readout's, on its own timer.
                    let wasBusy = self.statusWasBusy
                    self.statusWasBusy = status.isPlaying || status.isCaching
                    guard !self.statusWasBusy else { return }
                    if wasBusy {
                        self.pendingCacheReading?.cancel()
                        self.pendingCacheReading = nil
                        self.readCacheSize()
                    } else {
                        self.scheduleCacheReading()
                    }
                }
            }
        }
    }

    /// Reads the preview cache's memory now (to the nearest megabyte), assigning only on difference.
    func readCacheSize() {
        guard let preview = owner?.preview else { return }
        let bytes = (preview.cacheUsageBytes / 1_048_576) * 1_048_576
        if cacheBytes != bytes { cacheBytes = bytes }
    }

    /// Reads the cache's size once, `cacheReadingInterval` from now, however many frames are cached
    /// meanwhile: a drag caches a frame per step, and the panels that show the figure follow it.
    func scheduleCacheReading() {
        guard pendingCacheReading == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.performPendingCacheReading() }
        }
        pendingCacheReading = item
        let delay = Self.cacheReadingInterval.components
        let seconds = Double(delay.seconds) + Double(delay.attoseconds) / 1e18
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    /// Takes the due reading now (its time came; tests call it rather than wait).
    func performPendingCacheReading() {
        guard let item = pendingCacheReading else { return }
        item.cancel()
        pendingCacheReading = nil
        readCacheSize()
    }

    /// Recomputes `proxyStates` (assigning only when something differs).
    func noteProxies(in project: Project) {
        var states: [UUID: ProxyState] = [:]
        for asset in project.assets {
            guard let url = asset.proxyURL else { continue }
            states[asset.id] = FileManager.default.fileExists(atPath: url.path) ? .attached : .missing
        }
        if states != proxyStates { proxyStates = states }
    }

    /// Says in the status bar when a job finishes or fails (one sentence each).
    func trackRenderQueue() {
        let states = withObservationTracking {
            Dictionary(renderQueue.jobs.map { ($0.id, $0.state) }, uniquingKeysWith: { a, _ in a })
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.trackRenderQueue() } }
        }
        for job in renderQueue.jobs where reportedStates[job.id] != job.state && reportedStates[job.id] != nil {
            switch job.state {
            case .completed: owner?.statusMessage = "Rendered “\(job.destination.lastPathComponent)”."
            case .failed:
                let missing = owner.map { session in session.project.assets.filter(session.isMissing).map(\.name) } ?? []
                owner?.statusMessage = RenderFailure.sentence(destination: job.destination, error: job.error, missingFootage: missing)
            default: break
            }
        }
        reportedStates = states
    }

    static let presetsKey = "phasma.animationPresets"
    static let recentsKey = "phasma.recentEffects"

    static func loadPresets(from defaults: UserDefaults) -> [SavedAnimationPreset] {
        guard let data = defaults.data(forKey: presetsKey) else { return [] }
        return (try? JSONDecoder().decode([SavedAnimationPreset].self, from: data)) ?? []
    }

    func savePresets() {
        if let data = try? JSONEncoder().encode(presets) { presetStore.set(data, forKey: Self.presetsKey) }
    }

    func noteRecentEffect(_ id: String) {
        recentEffectIDs.removeAll { $0 == id }
        recentEffectIDs.insert(id, at: 0)
        if recentEffectIDs.count > 8 { recentEffectIDs.removeLast(recentEffectIDs.count - 8) }
        presetStore.set(recentEffectIDs, forKey: Self.recentsKey)
    }

    /// Keeps the tabs true to the project: drops compositions that are gone, adds the active one.
    func reconcile(project: Project, active: UUID?) {
        let existing = Set(project.compositions.map(\.id))
        var tabs = openCompositionIDs.filter(existing.contains)
        if let active, !tabs.contains(active) { tabs.append(active) }
        if tabs != openCompositionIDs { openCompositionIDs = tabs }
        let pruned = trail.filter(existing.contains)
        if pruned != trail { trail = pruned }
    }
}

nonisolated(unsafe) private var extrasKey: UInt8 = 0

extension EditorSession {
    /// The interface's state for this session (made on first use).
    public var extras: SessionExtras {
        if let existing = objc_getAssociatedObject(self, &extrasKey) as? SessionExtras { return existing }
        let made = SessionExtras(session: self)
        objc_setAssociatedObject(self, &extrasKey, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return made
    }

    /// Uses `defaults` for the presets and recent effects (tests and diagnostics use a throwaway suite).
    /// Call before anything reads `extras`.
    public func useSettingsStore(_ defaults: UserDefaults) {
        let made = SessionExtras(session: self, presetStore: defaults)
        objc_setAssociatedObject(self, &extrasKey, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }
}
