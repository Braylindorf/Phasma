// OWNER: lead (contract). The public API and its documented meaning are fixed.
import Foundation
import PhasmaAudio
import PhasmaCore
import PhasmaEval
import PhasmaMedia
import PhasmaRender

/// The shared machinery every preview and export uses: one media library (decoders, caches) and one
/// compositor. Making one registers every effect's descriptor in `EffectCatalog`.
public final class EngineServices: Sendable {
    public let media: MediaLibrary
    public let compositor: Compositor
    let renderGate = RenderGate()
    let analysis = AnalysisWork()

    let cacheLedger: EngineCacheLedger

    public init(media: MediaLibrary = MediaLibrary(), compositor: Compositor) {
        self.media = media
        self.compositor = compositor
        if let device = try? RenderDevice.shared() { media.setFootageCommandQueue(device.queue) }
        cacheLedger = EngineCacheLedger(cap: Int64(clamping: ProcessInfo.processInfo.physicalMemory / 4),
                                        media: media, compositor: compositor)
        LayerEffects.registerDescriptors()
        AudioEffects.registerDescriptors()
        ExpressionControls.registerDescriptors()
        TextEffects.registerDescriptors()
    }

    public convenience init() throws {
        self.init(compositor: try Compositor())
    }
}

/// The viewer's resolution menu.
public enum PreviewResolution: String, CaseIterable, Sendable {
    /// Full while frames arrive in time; drops to half or quarter while dragging or when playback
    /// can't keep up, and refines when things settle.
    case auto
    case full, half, third, quarter

    /// Rendered pixels per composition pixel. `auto` reports 1; the engine chooses per frame.
    public var scale: Double {
        switch self {
        case .auto, .full: 1
        case .half: 0.5
        case .third: 1.0 / 3.0
        case .quarter: 0.25
        }
    }
}

/// A frame the preview hands to the viewer.
public struct PreviewFrame: Sendable {
    public var frame: VideoFrame
    /// The composition time it shows (a frame boundary).
    public var time: MediaTime
    /// The resolution it was rendered at.
    public var scale: Double
    /// True for a draft (rendered for a drag or a scrub: lower resolution, no motion blur, perhaps a
    /// nearby source frame). The exact frame follows when things settle.
    public var isDraft: Bool
    /// The composition's size in composition pixels and its background colour, for the viewer.
    public var compositionSize: PixelSize
    public var backgroundColor: RGBAColor
    public var key: ContentKey

    public init(frame: VideoFrame, time: MediaTime, scale: Double, isDraft: Bool, compositionSize: PixelSize,
                backgroundColor: RGBAColor, key: ContentKey) {
        self.frame = frame
        self.time = time
        self.scale = scale
        self.isDraft = isDraft
        self.compositionSize = compositionSize
        self.backgroundColor = backgroundColor
        self.key = key
    }
}

/// What the cache holds for one frame of the composition: the timeline's cache strip.
public enum FrameCacheState: UInt8, Sendable {
    /// Nothing cached.
    case empty
    /// A frame is cached, but an edit since may have changed this frame and it hasn't been checked
    /// yet. It is not shown as exact until its key is confirmed.
    case unverified
    /// The exact frame is cached at less than the current preview resolution.
    case reduced
    /// The exact frame is cached at the current preview resolution: it will play in real time.
    case cached
}

/// Facts about the preview that change rarely (safe to mirror into SwiftUI).
public struct PreviewStatus: Hashable, Sendable {
    public var isPlaying = false
    /// True while the RAM preview is being filled before playback starts.
    public var isCaching = false
    /// Frames shown late or skipped since playback last started.
    public var droppedFrames = 0
    /// The resolution `auto` is currently delivering.
    public var deliveredScale = 1.0
    /// Problems with the frame on screen (offline media, expression errors), for the status bar.
    public var diagnostics: [PlanDiagnostic] = []

    public init() {}
}

/// Keeps an observer registered for as long as it is alive. Cancel it (or let it go) to stop the calls.
public final class EngineObservation: @unchecked Sendable {
    private let lock = NSLock()
    private var onCancel: (@Sendable () -> Void)?

    init(_ onCancel: @escaping @Sendable () -> Void) { self.onCancel = onCancel }

    public func cancel() {
        let action = lock.withLock { () -> (@Sendable () -> Void)? in
            defer { onCancel = nil }
            return onCancel
        }
        action?()
    }

    deinit { cancel() }
}

/// Previews one composition: shows the frame at the current time, scrubs, plays (with sound) and
/// keeps the RAM preview.
///
/// **How it stays fast.** Finished frames are kept in a frame cache keyed by the frame plan's content
/// key at the preview resolution, with a byte budget from physical memory (least recently used out
/// first; emptied on memory pressure). Because the key is content, an edit leaves every frame whose
/// picture didn't change valid — no dependency tracking to get wrong. After an edit the frames its
/// `ChangeSet` may touch are marked unverified, the current frame is re-planned first, and the rest
/// are re-keyed in the background. While dragging, frames are drafts (`.interactive`) and only the
/// newest request is rendered; when the pointer settles the exact frame follows. Playback plays cached
/// frames against the audio clock and renders ahead on a bounded number of frames in flight; idle time
/// fills the work area at utility priority. Nothing runs when nothing changes.
///
/// Thread-safe. Observers are called on engine threads: hop to the main actor yourself.
public final class PreviewEngine: @unchecked Sendable {
    public let services: EngineServices
    private let usesAudioDevice: Bool
    let lock = NSLock()
    let mediaWatch = MediaFileWatch()
    let activity = DispatchGroup()
    let delivery = DispatchQueue(label: "Phasma.preview.observers", qos: .userInitiated)
    private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .global(qos: .utility))
    let clockOverride: (any PreviewClock)?
    let renderOverride: (@Sendable (FramePlan) async throws -> VideoFrame)?
    let settle: @Sendable () async throws -> Void

    // Short state transactions only. Planning, decoding, rendering and observer calls are outside the lock.
    var current = Evaluator(project: Project())
    var mediaEvaluator: (base: Evaluator, media: MediaPlanning, evaluator: Evaluator)?
    var active: Composition?
    var time = MediaTime.zero
    var generation: UInt64 = 0
    var cacheEpoch: UInt64 = 0
    var pending: PreviewRequest?
    var foregroundRunning = false
    var settleTask: Task<Void, Never>?
    var idleTask: Task<Void, Never>?
    var transport: Task<Void, Never>?
    var output: AudioOutput?
    var chosenResolution = PreviewResolution.full
    var looping = true
    var wholeComposition = false
    var muted = false
    var interactive = false
    var autoScale = 1.0
    var renderCost = 0.0
    let cacheRegistration = UUID()
    var cache = FrameCache()
    var status = PreviewStatus()
    private var nextObserver = 0
    private var timeObservers: [Int: @Sendable (MediaTime) -> Void] = [:]
    private var frameObservers: [Int: @Sendable (PreviewFrame) -> Void] = [:]
    private var statusObservers: [Int: @Sendable (PreviewStatus) -> Void] = [:]
    private var statusPending = false

    /// `usesAudioDevice` false = never open a sound device (tests, diagnostics): playback keeps time
    /// from the host clock instead.
    public convenience init(services: EngineServices, usesAudioDevice: Bool = true) {
        self.init(services: services, usesAudioDevice: usesAudioDevice, clock: nil)
    }

    init(services: EngineServices, usesAudioDevice: Bool, clock: (any PreviewClock)?,
         render: (@Sendable (FramePlan) async throws -> VideoFrame)? = nil,
         settle: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .milliseconds(100)) }) {
        self.services = services
        self.usesAudioDevice = usesAudioDevice
        clockOverride = clock
        renderOverride = render
        self.settle = settle
        pressure.setEventHandler { [weak self] in
            self?.handleMemoryPressure()
        }
        pressure.resume()
        services.cacheLedger.attach(cacheRegistration, engine: self)
    }

    deinit {
        services.cacheLedger.detach(cacheRegistration)
        pressure.cancel()
        transport?.cancel()
        settleTask?.cancel()
        idleTask?.cancel()
    }

    /// Shows `compositionID` of `project` (nil = nothing). Call after every edit, with the edit's
    /// change set: the engine re-renders the current frame if its key changed, and re-checks the
    /// cached frames the change may have touched. A snapshot swap never blocks the caller.
    public func setProject(_ project: Project, compositionID: UUID?, changes: ChangeSet = .everything) {
        replaceProject(project, compositionID: compositionID, changes: changes, intent: nil)
    }

    /// Publishes a drag snapshot with `.interactive`. Pass `.preview` when the edit is committed
    /// or cancelled to request the exact picture immediately.
    public func setProject(_ project: Project, compositionID: UUID?, changes: ChangeSet = .everything, intent: RenderIntent) {
        replaceProject(project, compositionID: compositionID, changes: changes, intent: intent)
    }

    private func replaceProject(_ project: Project, compositionID: UUID?, changes: ChangeSet, intent: RenderIntent?) {
        let evaluator = Evaluator(project: project)
        let composition = compositionID.flatMap(project.composition)
        lock.withLock {
            let resume = status.isPlaying
            if active?.id != composition?.id || active?.frameRate != composition?.frameRate {
                cache.coverage.removeAll()
            } else if let composition {
                let rate = composition.frameRate
                for position in cache.coverage.keys where !changes.assetIDs.isEmpty ||
                    changes.mayAffect(composition.id, at: rate.time(ofFrame: position.index)) {
                    cache.coverage[position]?.verified = false
                }
            }
            if active == nil || composition == nil || current.project.assets != project.assets {
                mediaWatch.update(composition == nil ? [] : project.assets) { [weak self] in
                    self?.refreshChangedMedia()
                }
            }
            active = composition
            current = evaluator
            mediaEvaluator = nil
            time = composition.map { snapped(time, in: $0) } ?? .zero
            let draft = intent.map { $0 == .interactive } ?? interactive
            requestLocked(intent: draft ? .interactive : .preview)
            if resume && !draft { startLocked(fill: false) }
            signalStatusLocked()
        }
    }

    public var compositionID: UUID? { lock.withLock { active?.id } }

    /// The evaluator for the snapshot being previewed (the interface reads property values through it).
    public var evaluator: Evaluator { lock.withLock { current } }

    /// The composition time being shown: the playhead.
    public var currentTime: MediaTime { lock.withLock { time } }

    /// Moves the playhead to the frame containing `time` and shows it. `.interactive` while the
    /// person is dragging (answer fast with a draft; only the newest request is rendered), `.preview`
    /// when the move is final (the exact frame). Pauses playback.
    public func seek(to time: MediaTime, intent: RenderIntent = .preview) {
        lock.withLock {
            self.time = active.map { snapped(time, in: $0) } ?? time
            requestLocked(intent: intent)
            let target = self.time
            delivery.async(group: activity) { [weak self] in self?.deliverTime(target) }
        }
    }

    /// Starts playing from the playhead through the work area (looping when `loops`), in real time,
    /// with sound.
    public func play() { lock.withLock { startLocked(fill: false) } }

    public func pause() {
        lock.withLock {
            guard transport != nil else { return }
            requestLocked(intent: .preview)
        }
    }

    public var isPlaying: Bool { lock.withLock { status.isPlaying } }

    /// Renders the whole work area into the frame cache first, then plays it (After Effects' RAM
    /// preview). Reports `isCaching` while it fills. If the work area doesn't fit the cache budget at
    /// the current resolution, plays as much as fits and says so in `status.diagnostics`.
    public func cacheAndPlay() { lock.withLock { startLocked(fill: true) } }

    public var resolution: PreviewResolution {
        get { lock.withLock { chosenResolution } }
        set {
            lock.withLock {
                guard chosenResolution != newValue else { return }
                let resume = status.isPlaying
                chosenResolution = newValue
                requestLocked(intent: .preview)
                if resume { startLocked(fill: false) }
                signalStatusLocked()
            }
        }
    }

    /// True uses the composition's full duration for playback and RAM preview.
    /// The document's work area stays available when returning to work-area preview.
    public var previewsEntireComposition: Bool {
        get { lock.withLock { wholeComposition } }
        set {
            lock.withLock {
                guard wholeComposition != newValue else { return }
                wholeComposition = newValue
                if status.isCaching { startLocked(fill: true, replacing: true) }
                else if status.isPlaying { startLocked(fill: false, replacing: true) }
                else { requestLocked(intent: interactive ? .interactive : .preview) }
            }
        }
    }

    /// True = playback returns to the work area's start when it reaches its end.
    public var loops: Bool {
        get { lock.withLock { looping } }
        set {
            lock.withLock {
                guard looping != newValue else { return }
                looping = newValue
                // Restart from the displayed frame so sound and picture adopt the same transport
                // window even if the audio device has already rendered past the old loop boundary.
                if status.isPlaying { startLocked(fill: false, replacing: true) }
            }
        }
    }

    public var isMuted: Bool {
        get { lock.withLock { muted } }
        set {
            let output = lock.withLock { muted = newValue; return self.output }
            output?.volume = newValue ? 0 : 1
        }
    }

    /// Calls `handler` with the playhead time whenever it changes: on every seek, and on every
    /// displayed frame while playing. For AppKit views and layers, not for SwiftUI state.
    public func observeTime(_ handler: @escaping @Sendable (MediaTime) -> Void) -> EngineObservation {
        observe(\.timeObservers, handler)
    }

    /// Calls `handler` with each frame to show, in the order to show them. A frame for an older
    /// request never arrives after a newer one.
    public func observeFrames(_ handler: @escaping @Sendable (PreviewFrame) -> Void) -> EngineObservation {
        observe(\.frameObservers, handler)
    }

    /// Calls `handler` when the preview's status changes (play state, caching, diagnostics) or the
    /// cache's coverage changes (redraw the cache strip).
    public func observeStatus(_ handler: @escaping @Sendable (PreviewStatus) -> Void) -> EngineObservation {
        observe(\.statusObservers, handler)
    }

    private func observe<Value>(_ path: ReferenceWritableKeyPath<PreviewEngine, [Int: @Sendable (Value) -> Void]>,
                                _ handler: @escaping @Sendable (Value) -> Void) -> EngineObservation {
        let id = lock.withLock {
            nextObserver += 1
            self[keyPath: path][nextObserver] = handler
            return nextObserver
        }
        // ReferenceWritableKeyPath is immutable. Capture the removal as an engine-local operation.
        let removal: @Sendable (PreviewEngine) -> Void
        if path == \PreviewEngine.timeObservers { removal = { $0.timeObservers[id] = nil } }
        else if path == \PreviewEngine.frameObservers { removal = { $0.frameObservers[id] = nil } }
        else { removal = { $0.statusObservers[id] = nil } }
        return EngineObservation { [weak self] in
            guard let self else { return }
            lock.withLock { removal(self) }
        }
    }

    public var currentStatus: PreviewStatus { lock.withLock { status } }

    /// The cache state of each frame in `frames` (frame indices of the composition), for the cache strip.
    public func cacheStates(in frames: Range<Int>) -> [FrameCacheState] {
        lock.withLock {
            let scale = chosenResolution == .auto ? autoScale : chosenResolution.scale
            let reduced = [1.0, 0.5, 1 / 3.0, 0.25].filter { $0 < scale }
            return frames.map { index in
                func state(_ scale: Double) -> FrameCache.Coverage? {
                    guard let entry = cache.coverage[.init(index: index, scale: scale)], cache.contains(entry.key) else { return nil }
                    return entry
                }
                if let exact = state(scale) { return exact.verified ? .cached : .unverified }
                var unverified = false
                for candidate in reduced {
                    if let entry = state(candidate) {
                        if entry.verified { return .reduced }
                        unverified = true
                    }
                }
                return unverified ? .unverified : .empty
            }
        }
    }

    /// Requested byte limit for this frame cache. Nil lets the engine choose a share
    /// of the service's total cache budget from physical memory.
    public var cacheBudgetBytes: Int64? {
        get { lock.withLock { cache.override } }
        set { services.cacheLedger.request(newValue, for: cacheRegistration) }
    }

    func applyCacheAllowance(requested: Int64?, granted: Int64) {
        lock.withLock {
            guard cache.override != requested || cache.budget != granted else { return }
            cache.override = requested
            cache.budget = granted
            cache.evict(protect: active.map { workFrames($0, wholeComposition: wholeComposition) } ?? 0..<0,
                        around: active?.frameRate.frameIndex(at: time) ?? 0)
            signalStatusLocked()
            scheduleIdleLocked()
        }
    }

    /// What the frame cache holds now, in bytes.
    public var cacheUsageBytes: Int64 { lock.withLock { cache.bytes } }

    /// Live memory accounting across this RAM preview and its shared engine services.
    public var memoryCacheUsage: EngineMemoryUsage {
        let render = services.compositor.cacheUsage
        return EngineMemoryUsage(previewBytes: cacheUsageBytes, auditionBytes: services.cacheLedger.auditionBytes,
                                 mediaBytes: services.media.memoryCacheUsageBytes,
                                 layerBytes: render.layerCacheBytes, texturePoolBytes: render.poolBytes)
    }

    /// Empties the frame cache.
    public func purgeCache() {
        lock.withLock {
            cacheEpoch &+= 1
            idleTask?.cancel()
            idleTask = nil
            cache.purge()
            signalStatusLocked()
        }
    }

    func handleMemoryPressure() {
        purgeCache()
        services.compositor.purgeCaches()
        services.media.purgeMemoryCaches()
    }

    /// The exact frame of the previewed composition at `time`, at `scale`, bypassing nothing (it may
    /// come from the cache when its key matches). For snapshots, stills and tests.
    public func frame(at time: MediaTime, scale: Double = 1) async throws -> VideoFrame {
        activity.enter()
        defer { activity.leave() }
        let job = lock.withLock { active.map { snapshotLocked(at: snapped(time, in: $0), scale: scale, intent: .preview, composition: $0) } }
        guard let job else { throw PhasmaError("There is no composition to show.") }
        return try await prepare(job).picture.frame
    }

    func makeClockLocked(sampleRate: Double, hasSound: Bool) -> any PreviewClock {
        if let clockOverride { return clockOverride }
        let output = AudioOutput(mixer: AudioMixer(sampleRate: sampleRate), usesDevice: usesAudioDevice && hasSound)
        output.volume = muted ? 0 : 1
        self.output = output
        return OutputClock(output: output)
    }

    func signalStatusLocked() {
        guard !statusPending else { return }
        statusPending = true
        delivery.async(group: activity) { [weak self] in
            guard let self else { return }
            let (handlers, status) = lock.withLock {
                statusPending = false
                return (Array(statusObservers.values), self.status)
            }
            for handler in handlers { handler(status) }
        }
    }

    func deliverTime(_ time: MediaTime, ticket: UInt64? = nil) {
        let handlers = lock.withLock { ticket == nil || generation == ticket ? Array(timeObservers.values) : [] }
        for handler in handlers { handler(time) }
    }

    func show(_ prepared: PreparedPreview, job: PreviewRequest, playing: Bool, extras: [PlanDiagnostic] = []) {
        delivery.async(group: activity) { [weak self] in
            guard let self else { return }
            let handlers = lock.withLock { () -> [@Sendable (PreviewFrame) -> Void] in
                guard job.generation == generation else { return [] }
                if playing { time = prepared.picture.time }
                let diagnostics = prepared.diagnostics + extras
                if status.deliveredScale != job.scale || status.diagnostics != diagnostics {
                    status.deliveredScale = job.scale
                    status.diagnostics = diagnostics
                    signalStatusLocked()
                }
                return Array(frameObservers.values)
            }
            if playing { deliverTime(prepared.picture.time, ticket: job.generation) }
            for handler in handlers {
                guard lock.withLock({ generation == job.generation }) else { break }
                handler(prepared.picture)
            }
        }
    }
}
