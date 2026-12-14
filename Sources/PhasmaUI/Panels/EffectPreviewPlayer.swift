// OWNER: Interface workstream (U1, Round 5B). Plays the moving previews in Effects & Presets: an
// effect (a text animation, or Energy) on a copy of the selected layer's words, drawn by the real
// engine (`TextRecipeAudition.frame(effect:…)`) at the backing-pixel size the row shows and 30 frames
// per second. One plays at a time, once through; every other row shows its poster.
//
// No stutter at the onset: the first `prebufferFrames` frames are rendered before anything moves,
// then frames are rendered ahead of the one on screen (`lookaheadFrames`) and shown by the display's
// own clock (a display link on the row's view), so each frame is held for exactly its share of the
// display's refreshes. A frame not ready when it is due holds the one on screen (counted as a stall)
// rather than skipping. Frames go straight into the row's layer as IOSurfaces: no SwiftUI view is
// invalidated while a preview plays (AGENTS.md, the SwiftUI observation rule), the display link runs
// only while a preview plays, and nothing renders unless a row is on screen or a preview was asked
// for, so an idle panel costs nothing. Stops on: the row leaving the screen, the layer selection
// changing, the main transport playing, the panel or window hiding. Reduce Motion: posters only.
import AppKit
import os
import PhasmaCore
import PhasmaEngine

/// Where preview frames come from: the engine's `TextRecipeAudition`, or a stand-in in tests.
protocol EffectPreviewSource: AnyObject, Sendable {
    func poster(effect typeID: String, document: TextDocument, size: PixelSize, context: WorkContext) async throws -> VideoFrame
    func frame(effect typeID: String, document: TextDocument, at time: MediaTime, size: PixelSize, context: WorkContext) async throws -> VideoFrame
}

extension TextRecipeAudition: EffectPreviewSource {}

/// What a row's preview shows: a poster or a playing frame, or the quiet placeholder (nil) when the
/// engine can't make previews (yet).
@MainActor
protocol EffectPreviewSurface: AnyObject {
    var effectID: String { get }
    /// True while the surface is on screen in a visible window (only those load posters).
    var wantsPoster: Bool { get }
    func show(_ frame: VideoFrame?)
    func setPlaying(_ playing: Bool)
    /// A clock that ticks with the display the surface is on (nil without one: a timer is used).
    func makeClock() -> (any PreviewClock)?
}

/// Calls `tick` with the time (CACurrentMediaTime's base, seconds) the next display refresh will be
/// seen, once per refresh, from `start` until `stop`.
@MainActor
protocol PreviewClock: AnyObject {
    func start(_ tick: @escaping @MainActor (CFTimeInterval) -> Void)
    func stop()
}

/// A display link on a view: it follows the display the view is on, and its refresh rate.
@MainActor
final class DisplayLinkClock: NSObject, PreviewClock {
    private weak var view: NSView?
    private var link: CADisplayLink?
    private var tick: (@MainActor (CFTimeInterval) -> Void)?

    init(view: NSView) { self.view = view }

    func start(_ tick: @escaping @MainActor (CFTimeInterval) -> Void) {
        stop()
        guard let view else { return }
        self.tick = tick
        let link = view.displayLink(target: self, selector: #selector(step(_:)))
        // Common modes: the preview keeps playing while the list scrolls (event tracking).
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func step(_ link: CADisplayLink) { tick?(link.targetTimestamp) }

    func stop() {
        link?.invalidate()
        link = nil
        tick = nil
    }
}

/// A 60 Hz timer for a surface without a display (headless sessions).
@MainActor
final class TimerClock: PreviewClock {
    private var timer: DispatchSourceTimer?

    func start(_ tick: @escaping @MainActor (CFTimeInterval) -> Void) {
        stop()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: 1.0 / 60, leeway: .milliseconds(1))
        timer.setEventHandler { MainActor.assumeIsolated { tick(CACurrentMediaTime() + 1.0 / 60) } }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }
}

/// How a preview went (tests and the bench read it).
struct EffectPreviewStatistics: Hashable, Sendable {
    /// Frames the preview has.
    var framesDue = 0
    /// Frames shown, each once.
    var framesPresented = 0
    /// Frames passed over because the main thread missed their refresh.
    var framesSkipped = 0
    /// Times a frame wasn't rendered when it was due (the one on screen was held).
    var stalls = 0
    /// From the request to the first frame moving on screen.
    var onset: Duration = .zero
}

@MainActor
final class EffectPreviewPlayer {
    let source: any EffectPreviewSource
    /// The clock previews play by: nil = the playing row's display link (a timer without one).
    /// Tests give a manual one, or a timer for windows that are on no display.
    var clockOverride: (() -> any PreviewClock)?
    /// Reduce Motion (tests set it): previews don't move; posters stay.
    var reduceMotion: () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static let frameRate = TextRecipeAudition.effectFrameRate
    static var frameCount: Int {
        max(Int(TextRecipeAudition.effectPreviewDuration.ticks / max(frameRate.frameDuration.ticks, 1)), 1)
    }

    /// The pixel size previews are rendered at (the list sets it from its display: `setSize`).
    private(set) var size = Theme.EffectsBrowser.posterPixels(scale: 2)
    /// The text previews are drawn with.
    private(set) var document = TextRecipeAudition.sampleDocument
    /// The effect playing now, if any.
    var playingID: String? { playback?.id }
    var isPlaying: Bool { playback != nil }
    /// The current or last preview's figures.
    private(set) var statistics = EffectPreviewStatistics()
    /// Called when a preview ends by itself or is stopped (tests wait on it).
    var onPlaybackEnded: ((String, EffectPreviewStatistics) -> Void)?

    private final class WeakSurface { weak var surface: (any EffectPreviewSurface)?; init(_ s: any EffectPreviewSurface) { surface = s } }
    private var surfaces: [ObjectIdentifier: WeakSurface] = [:]
    /// Posters for the current document and size, by effect id.
    private var posters: [String: VideoFrame] = [:]
    /// Poster ids, oldest made first (the first let go past `posterKeep`).
    private var posterOrder: [String] = []
    private var posterTasks: [String: Task<Void, Never>] = [:]
    /// Effects the engine couldn't preview for this document (shown with the placeholder).
    private var unavailable: Set<String> = []
    private var playback: Playback?
    private var dwell: DispatchWorkItem?

    private final class Playback {
        let id: String
        let token: Int
        let count: Int
        var frames: [VideoFrame?]
        var clockStart: CFTimeInterval?
        var shown = -1
        var producer: Task<Void, Never>?
        var clock: (any PreviewClock)?
        var advance: CheckedContinuation<Void, Never>?
        let requested = ContinuousClock.now
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        init(id: String, token: Int, count: Int) {
            self.id = id
            self.token = token
            self.count = count
            frames = Array(repeating: nil, count: count)
        }
    }
    private var serial = 0

    init(source: any EffectPreviewSource) {
        self.source = source
    }

    /// Posters being made now (tests wait for none).
    var pendingPosterCount: Int { posterTasks.count }
    /// Frame `index` of the preview playing now is rendered and not yet passed (tests).
    func isBuffered(_ index: Int) -> Bool {
        guard let p = playback, p.frames.indices.contains(index) else { return false }
        return p.frames[index] != nil
    }
    /// The playing preview's clock has started (its prebuffer is full).
    var clockStarted: Bool { playback?.clock != nil }
    /// The index on screen in the playing preview (−1 before the first).
    var shownIndex: Int { playback?.shown ?? -1 }
    func hasPoster(_ id: String) -> Bool { posters[id] != nil }
    func isUnavailable(_ id: String) -> Bool { unavailable.contains(id) }

    // MARK: Surfaces

    func register(_ surface: any EffectPreviewSurface) {
        surfaces[ObjectIdentifier(surface)] = WeakSurface(surface)
        if let poster = posters[surface.effectID] { surface.show(poster) } else { loadPoster(for: surface) }
    }

    func unregister(_ surface: any EffectPreviewSurface) {
        surfaces[ObjectIdentifier(surface)] = nil
        let id = surface.effectID
        // The row left the screen: its preview stops.
        if playingID == id, !liveSurfaces.contains(where: { $0.effectID == id }) { stop() }
        if !liveSurfaces.contains(where: { $0.effectID == id }) {
            posterTasks.removeValue(forKey: id)?.cancel()
            // The poster is kept (a row scrolled away comes back without a render), up to a few dozen.
            trimPosters()
        }
    }

    /// Posters kept for rows not on screen, at most: about 7 MB at Retina size (176 × 88, 16-bit float).
    static let posterKeep = 48

    private func trimPosters() {
        guard posters.count > Self.posterKeep else { return }
        let shown = Set(liveSurfaces.map(\.effectID))
        for id in posterOrder where posters.count > Self.posterKeep && !shown.contains(id) {
            posters[id] = nil
        }
        posterOrder.removeAll { posters[$0] == nil }
    }

    private var liveSurfaces: [any EffectPreviewSurface] {
        surfaces = surfaces.filter { $0.value.surface != nil }
        return surfaces.values.compactMap(\.surface)
    }

    private func surfaces(for id: String) -> [any EffectPreviewSurface] { liveSurfaces.filter { $0.effectID == id } }

    /// A surface may have become showable (joined a window, got a size): load its poster if it has none.
    func loadPoster(for surface: any EffectPreviewSurface) {
        let id = surface.effectID
        if let poster = posters[id] { surface.show(poster); return }
        guard surface.wantsPoster, posterTasks[id] == nil, !unavailable.contains(id) else {
            if unavailable.contains(id) { surface.show(nil) }
            return
        }
        let document = self.document, size = self.size, source = self.source
        posterTasks[id] = Task(priority: .utility) { [weak self] in
            let result: Result<VideoFrame, any Error>
            do { result = .success(try await source.poster(effect: id, document: document, size: size, context: WorkContext())) }
            catch { result = .failure(error) }
            guard let self, !Task.isCancelled, self.document == document, self.size == size else { return }
            self.posterTasks[id] = nil
            switch result {
            case .success(let frame):
                self.posters[id] = frame
                self.posterOrder.removeAll { $0 == id }
                self.posterOrder.append(id)
                self.trimPosters()
                if self.playingID != id { for s in self.surfaces(for: id) { s.show(frame) } }
            case .failure(let error):
                // Previews not available (yet), or this one failed: a quiet placeholder, never an error.
                guard !(error is CancellationError) else { return }
                self.unavailable.insert(id)
                for s in self.surfaces(for: id) { s.show(nil) }
            }
        }
    }

    /// The words to preview on changed (another layer selected, the copy edited): posters are remade.
    func setDocument(_ next: TextDocument) {
        guard next != document else { return }
        stop()
        document = next
        remakePosters()
    }

    /// The rows show at another pixel size (another display): posters are remade at it.
    func setSize(_ next: PixelSize) {
        guard next != size, next.width > 0, next.height > 0 else { return }
        stop()
        size = next
        remakePosters()
    }

    /// Every poster is out of date: rows on screen keep theirs until the new one arrives (no flash).
    private func remakePosters() {
        for task in posterTasks.values { task.cancel() }
        posterTasks = [:]
        posters = [:]
        posterOrder = []
        unavailable = []
        for surface in liveSurfaces {
            if surface.wantsPoster { loadPoster(for: surface) } else { surface.show(nil) }
        }
    }

    // MARK: Playing

    /// The pointer rests on a row: it plays after a short dwell.
    func hoverBegan(_ id: String) {
        dwell?.cancel()
        guard !reduceMotion() else { return }
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.play(id) } }
        dwell = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Theme.EffectsBrowser.hoverDwell, execute: item)
    }

    func hoverEnded(_ id: String) {
        dwell?.cancel()
        dwell = nil
        if playingID == id { stop() }
    }

    /// Space: plays the row, or stops it while it plays.
    func toggle(_ id: String) {
        if playingID == id { stop() } else { play(id) }
    }

    /// Plays `id` once through on the current words. Anything playing stops first. Nothing moves
    /// under Reduce Motion or when the engine can't preview it.
    func play(_ id: String) {
        dwell?.cancel()
        dwell = nil
        guard !reduceMotion(), !unavailable.contains(id) else { return }
        stop()
        serial += 1
        let playback = Playback(id: id, token: serial, count: Self.frameCount)
        self.playback = playback
        statistics = EffectPreviewStatistics(framesDue: playback.count)
        for s in surfaces(for: id) { s.setPlaying(true) }
        let flag = playback.cancelled
        let context = WorkContext(isCancelled: { flag.withLock { $0 } })
        let document = self.document, size = self.size, source = self.source
        let step = Self.frameRate.frameDuration
        let lookahead = Theme.EffectsBrowser.lookaheadFrames
        playback.producer = Task(priority: .userInitiated) { [weak self, weak playback] in
            guard let count = playback?.count else { return }
            for index in 0..<count {
                // Keep at most `lookahead` frames ahead of the one on screen.
                while let p = playback, index > p.shown + lookahead, !Task.isCancelled {
                    await withCheckedContinuation { p.advance = $0 }
                }
                let frame: VideoFrame
                do {
                    frame = try await source.frame(effect: id, document: document, at: MediaTime(ticks: step.ticks * Int64(index)), size: size, context: context)
                } catch {
                    if !(error is CancellationError), !context.isCancelled() { self?.failed(id, token: playback?.token) }
                    return
                }
                guard let self, let p = playback, self.playback === p, !Task.isCancelled else { return }
                p.frames[index] = frame
                if p.clockStart == nil, index + 1 >= min(Theme.EffectsBrowser.prebufferFrames, count) { self.startClock(p) }
            }
        }
    }

    private func startClock(_ p: Playback) {
        guard p.clock == nil else { return }
        let clock = clockOverride?() ?? surfaces(for: p.id).lazy.compactMap { $0.makeClock() }.first ?? TimerClock()
        p.clock = clock
        clock.start { [weak self, weak p] target in
            guard let self, let p else { return }
            self.tick(p, at: target)
        }
    }

    /// One display refresh: shows the frame due at `target`, if it is ready.
    private func tick(_ p: Playback, at target: CFTimeInterval) {
        guard playback === p else { return }
        let fps = Double(Self.frameRate.numerator) / Double(max(Self.frameRate.denominator, 1))
        guard let start = p.clockStart else {
            // The first refresh after the prebuffer: frame 0 is seen at `target`.
            guard let first = p.frames[0] else { return }
            p.clockStart = target
            present(first, index: 0, in: p)
            statistics.onset = ContinuousClock.now - p.requested
            return
        }
        let due = Int(((target - start) * fps + 1e-6).rounded(.down))
        if due >= p.count {
            finish(p.id)
            return
        }
        guard due > p.shown else { return }
        if let frame = p.frames[due] {
            statistics.framesSkipped += due - p.shown - 1
            present(frame, index: due, in: p)
        } else {
            // Not rendered yet: hold the frame on screen and move the clock so the next one is due
            // at the next refresh after it arrives (the preview slows for a moment, never jumps).
            statistics.stalls += 1
            p.clockStart = target - (Double(p.shown) + 0.999) / fps
        }
    }

    private func present(_ frame: VideoFrame, index: Int, in p: Playback) {
        p.shown = index
        statistics.framesPresented += 1
        for s in surfaces(for: p.id) { s.show(frame) }
        // Frames before the one on screen are let go; the producer may render further ahead.
        for i in 0..<index where p.frames[i] != nil { p.frames[i] = nil }
        if let advance = p.advance {
            p.advance = nil
            advance.resume()
        }
    }

    private func failed(_ id: String, token: Int?) {
        guard let p = playback, p.token == token else { return }
        unavailable.insert(id)
        finish(id)
    }

    /// Stops the preview playing now. Its row goes back to its poster.
    func stop() {
        dwell?.cancel()
        dwell = nil
        guard let id = playingID else { return }
        finish(id)
    }

    private func finish(_ id: String) {
        guard let p = playback, p.id == id else { return }
        playback = nil
        p.cancelled.withLock { $0 = true }
        p.producer?.cancel()
        p.clock?.stop()
        p.clock = nil
        if let advance = p.advance {
            p.advance = nil
            advance.resume()
        }
        p.frames = []
        for s in surfaces(for: id) {
            s.setPlaying(false)
            if unavailable.contains(id) { s.show(nil) } else if let poster = posters[id] { s.show(poster) } else { loadPoster(for: s) }
        }
        onPlaybackEnded?(id, statistics)
    }

    /// Everything stops and every held frame is let go (the panel left the screen).
    func suspend() {
        stop()
        for task in posterTasks.values { task.cancel() }
        posterTasks = [:]
        posters = [:]
        posterOrder = []
    }
}

nonisolated(unsafe) private var auditionKey: UInt8 = 0

extension EditorSession {
    /// The engine's previews of text animations and effects for this session (made on first use).
    var textAudition: TextRecipeAudition {
        if let existing = objc_getAssociatedObject(self, &auditionKey) as? TextRecipeAudition { return existing }
        let made = TextRecipeAudition(services: services)
        objc_setAssociatedObject(self, &auditionKey, made, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return made
    }
}
