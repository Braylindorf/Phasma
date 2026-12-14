// OWNER: Shell workstream. View ▸ Show Playback Statistics: a compact live readout in the status bar
// ("29.9 / 30 fps · 1 dropped · Full") with a popover for the detail — delivered against presented
// frame rate, preparation time for uncached frames, cache hits, cached frames of the range, and memory
// by cache.
//
// Pulled, never pushed (contract: `PlaybackStatistics`). The numbers change every frame, so nothing
// here invalidates SwiftUI: `PlaybackStatisticsMonitor` reads `PreviewEngine.playbackStatistics` on its
// own timer four times a second, only while playing or caching and only while a readout is showing,
// plus once more when playback stops, and hands the snapshot to AppKit views that set their own text.
// The timer starts and stops from the session's rarely-changing `isPlaying` / `isCaching` facts.
import AppKit
import Observation
import PhasmaCore
import PhasmaEngine
import QuartzCore
import SwiftUI

/// What the viewer put on screen over the same window as the engine's delivered rate.
enum PresentedRate: Equatable {
    /// Frames per second the viewer presented.
    case rate(Double)
    /// Playing, but less than a full window has passed.
    case measuring
    /// The viewer's window is covered or hidden: the system draws nothing, so there is no sample.
    case covered
    /// No composition viewer is open.
    case noViewer
    /// Nothing has played yet.
    case idle
}

/// One reading of the readout: the engine's statistics and the viewer's presented rate.
struct PlaybackStatisticsSnapshot: Equatable {
    var statistics = PlaybackStatistics()
    var presented = PresentedRate.idle
    var shutter: SIMD2<Int>?
}

/// How the readout words its numbers (plain sentences and units, "—" for what isn't known yet).
enum PlaybackStatisticsFormat {
    static let unknown = "—"

    /// A measured rate, to a tenth: "29.9", or "—".
    static func measured(_ fps: Double?) -> String {
        guard let fps, fps.isFinite else { return unknown }
        return String(format: "%.1f", fps)
    }

    /// A composition's rate as people write it: "30", "29.97", "23.98", or "—" for none.
    static func rate(_ fps: Double) -> String {
        guard fps > 0, fps.isFinite else { return unknown }
        if abs(fps - fps.rounded()) < 0.005 { return String(format: "%.0f", fps) }
        var text = String(format: "%.2f", fps)
        while text.hasSuffix("0") { text.removeLast() }
        return text
    }

    /// The delivered resolution's name: Full, Half, Third, Quarter, or a percentage.
    static func resolution(_ scale: Double) -> String {
        let names: [(Double, String)] = [(1, "Full"), (0.5, "Half"), (1.0 / 3.0, "Third"), (0.25, "Quarter")]
        if let match = names.first(where: { abs($0.0 - scale) < 0.001 }) { return match.1 }
        return "\(Int((scale * 100).rounded()))%"
    }

    /// The status bar's line.
    static func summary(_ s: PlaybackStatistics, shutter: SIMD2<Int>? = nil) -> String {
        let resolution = resolution(s.deliveredScale)
        if s.isCaching { return "Caching \(s.cachedFrames) / \(s.rangeFrames) · \(resolution)" }
        let base = "\(measured(s.deliveredFramesPerSecond)) / \(rate(s.targetFramesPerSecond)) fps · \(s.droppedFrames) dropped · \(resolution)"
        guard let shutter, shutter.y > 1 else { return base }
        return base + " · Blur \(shutter.x)/\(shutter.y)"
    }

    static func presented(_ rate: PresentedRate) -> String {
        switch rate {
        case .rate(let fps): "\(measured(fps)) fps"
        case .measuring: "\(unknown) measuring"
        case .covered: "\(unknown) viewer covered, no sample"
        case .noViewer: "\(unknown) no viewer open"
        case .idle: unknown
        }
    }

    static func bytes(_ count: Int64) -> String {
        count <= 0 ? "0 MB" : ByteCountFormatter.string(fromByteCount: count, countStyle: .memory)
    }

    /// The popover's rows: (label, value).
    static func details(_ snapshot: PlaybackStatisticsSnapshot) -> [(String, String)] {
        let s = snapshot.statistics
        let target = rate(s.targetFramesPerSecond)
        return [
            ("Delivered", s.deliveredFramesPerSecond == nil ? unknown : "\(measured(s.deliveredFramesPerSecond)) fps of \(target)"),
            ("Presented", presented(snapshot.presented)),
            ("Dropped", "\(s.droppedFrames) of \(s.deliveredFrames + s.droppedFrames) frames"),
            ("Preparing a frame", s.preparationMilliseconds.map { String(format: "%.1f ms uncached", $0) } ?? unknown),
            ("From the RAM preview", s.cacheHitFraction.map { "\(Int(($0 * 100).rounded()))%" } ?? unknown),
            ("Cached", "\(s.cachedFrames) of \(s.rangeFrames) frames"),
            ("Resolution", resolution(s.deliveredScale)),
            ("Preview frames", bytes(s.memory.previewBytes)),
            ("Decoded media", bytes(s.memory.mediaBytes)),
            ("Layer pictures", bytes(s.memory.layerBytes)),
            ("Textures", bytes(s.memory.texturePoolBytes)),
            ("Cache memory", bytes(s.memory.totalBytes)),
        ]
    }
}

/// Reads the playback statistics while a readout shows them (see the file comment).
@MainActor
final class PlaybackStatisticsMonitor {
    /// The viewer's presented-frame count and whether the system is drawing it now.
    struct PresentedSample {
        var count: Int
        var isVisible: Bool
    }

    private weak var session: EditorSession?
    /// Where the numbers come from (tests give their own).
    var read: () -> PlaybackStatistics
    private let readShutter: () -> SIMD2<Int>?
    /// The viewer's presented frames (tests give their own).
    var presentedSample: () -> PresentedSample?
    /// A monotonic clock in seconds (tests give their own).
    var now: () -> TimeInterval = { CACurrentMediaTime() }

    /// The latest reading.
    private(set) var snapshot = PlaybackStatisticsSnapshot()
    /// Times the timer has fired (tests: zero while idle).
    private(set) var wakeups = 0
    var isTimerRunning: Bool { timer != nil }

    private var timer: Timer?
    private var listeners: [ObjectIdentifier: (owner: Weak, handler: (PlaybackStatisticsSnapshot) -> Void)] = [:]
    private var samples: [(time: TimeInterval, count: Int)] = []

    private struct Weak { weak var object: AnyObject? }

    init(session: EditorSession) {
        self.session = session
        let preview = session.preview
        read = { preview.playbackStatistics }
        readShutter = { preview.deliveredPlaybackShutter }
        presentedSample = { [weak session] in
            guard let viewer = session?.viewerState.activeViewer?.viewer else { return nil }
            let window = viewer.window
            let visible = window?.occlusionState.contains(.visible) == true && window?.isVisible == true && !viewer.isHiddenOrHasHiddenAncestor
            return PresentedSample(count: viewer.presentedFrameCount, isVisible: visible)
        }
        observeFacts()
    }

    isolated deinit { timer?.invalidate() }

    /// Starts handing `owner` each reading (at once, then while playing). Held weakly.
    func addListener(_ owner: AnyObject, _ handler: @escaping (PlaybackStatisticsSnapshot) -> Void) {
        listeners[ObjectIdentifier(owner)] = (Weak(object: owner), handler)
        if timer != nil { handler(snapshot) }
        factsDidChange()
    }

    func removeListener(_ owner: AnyObject) {
        listeners[ObjectIdentifier(owner)] = nil
        factsDidChange()
    }

    private var hasListeners: Bool {
        listeners = listeners.filter { $0.value.owner.object != nil }
        return !listeners.isEmpty
    }

    private func observeFacts() {
        guard let session else { return }
        let extras = session.extras
        withObservationTracking {
            _ = extras.isPlaying
            _ = extras.isCaching
            // Rare facts that change what an idle readout says (the rate, the resolution, the cache).
            _ = session.activeCompositionID
            _ = extras.resolution
            _ = extras.cacheBytes
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.observeFacts()
                    self?.factsDidChange()
                }
            }
        }
    }

    /// Playing, caching, the listeners or an idle fact changed: start or stop the timer, or take one
    /// reading while idle (tests call this directly instead of waiting for the observation's hop).
    func factsDidChange() {
        guard let extras = session?.extras else { return }
        let showing = hasListeners
        let running = (extras.isPlaying || extras.isCaching) && showing
        if !running, timer == nil, showing {
            sample(final: true)
        } else if running, timer == nil {
            samples = []
            let timer = Timer(timeInterval: Theme.Statistics.interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.wakeups += 1
                    self.sample(final: false)
                }
            }
            timer.tolerance = Theme.Statistics.interval / 4
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            sample(final: false)
        } else if !running, let timer {
            timer.invalidate()
            self.timer = nil
            // Playback stopped: one last reading, which keeps the last measured rates.
            sample(final: true)
        }
    }

    /// Takes one reading and hands it to the listeners. `final`: playback has stopped, so rates
    /// that are only measured while playing keep their last values.
    func sample(final: Bool) {
        var statistics = read()
        var presented = PresentedRate.idle
        if let sample = presentedSample() {
            if final {
                presented = snapshot.presented
            } else if !sample.isVisible {
                presented = .covered
                samples = []
            } else {
                let t = now()
                samples.append((t, sample.count))
                let window = Theme.Statistics.rateWindow
                while let first = samples.first, t - first.time > window + Theme.Statistics.interval { samples.removeFirst() }
                if let first = samples.first, t - first.time >= window * 0.95 {
                    presented = .rate(Double(sample.count - first.count) / (t - first.time))
                } else {
                    presented = .measuring
                }
            }
        } else {
            presented = .noViewer
        }
        if final {
            let last = snapshot.statistics
            if statistics.deliveredFramesPerSecond == nil { statistics.deliveredFramesPerSecond = last.deliveredFramesPerSecond }
            if statistics.preparationMilliseconds == nil { statistics.preparationMilliseconds = last.preparationMilliseconds }
            if statistics.cacheHitFraction == nil { statistics.cacheHitFraction = last.cacheHitFraction }
            if case .measuring = presented { presented = .idle }
        }
        let next = PlaybackStatisticsSnapshot(statistics: statistics, presented: presented, shutter: readShutter())
        snapshot = next
        for listener in listeners.values where listener.owner.object != nil { listener.handler(next) }
    }
}

@MainActor
private let statisticsMonitors = NSMapTable<EditorSession, PlaybackStatisticsMonitor>.weakToStrongObjects()

extension EditorSession {
    /// The playback statistics readout's reader for this session.
    var playbackStatisticsMonitor: PlaybackStatisticsMonitor {
        if let existing = statisticsMonitors.object(forKey: self) { return existing }
        let made = PlaybackStatisticsMonitor(session: self)
        statisticsMonitors.setObject(made, forKey: self)
        return made
    }
}

// MARK: The status bar's readout (AppKit)

/// The live line in the status bar. Draws its own text from the monitor's readings, so the numbers
/// changing never touches SwiftUI. Click it (or focus it and press Space) for the detail popover.
@MainActor
final class PlaybackStatisticsLabel: NSView {
    let monitor: PlaybackStatisticsMonitor
    private(set) var text = "" { didSet { if text != oldValue { needsDisplay = true; setAccessibilityValue(text) } } }
    private var hovering = false { didSet { if hovering != oldValue { needsDisplay = true } } }
    private var pressed = false { didSet { if pressed != oldValue { updatePress() } } }
    private(set) var popover: NSPopover?
    private var detail: PlaybackStatisticsDetailView?

    /// Wide enough for a busy line ("119.9 / 119.88 fps · 9999 dropped · Quarter · Blur 16/16") so the bar's
    /// layout never moves as the numbers change.
    static let width: CGFloat = {
        let sample = "119.9 / 119.88 fps · 9999 dropped · Quarter · Blur 16/16" as NSString
        return ceil(sample.size(withAttributes: [.font: Theme.Statistics.font]).width) + Theme.space2 * 2
    }()

    init(monitor: PlaybackStatisticsMonitor) {
        self.monitor = monitor
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: Theme.statusHeight))
        wantsLayer = true
        focusRingType = .exterior
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Playback statistics")
        toolTip = "Playback statistics: delivered frame rate, target rate, dropped frames and resolution. Click for detail."
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("created in code") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: Self.width, height: NSView.noIntrinsicMetric) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            monitor.addListener(self) { [weak self] snapshot in self?.show(snapshot) }
        } else {
            monitor.removeListener(self)
            popover?.close()
        }
    }

    private func show(_ snapshot: PlaybackStatisticsSnapshot) {
        text = PlaybackStatisticsFormat.summary(snapshot.statistics, shutter: snapshot.shutter)
        detail?.show(snapshot)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let box = bounds.insetBy(dx: 0, dy: 3)
        let path = NSBezierPath(roundedRect: box, xRadius: Theme.radiusSmall, yRadius: Theme.radiusSmall)
        if pressed || popover?.isShown == true {
            Theme.NS.fg.withAlphaComponent(0.12).setFill()
            path.fill()
        } else if hovering {
            Theme.NS.fg.withAlphaComponent(0.06).setFill()
            path.fill()
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.Statistics.font, .foregroundColor: hovering ? Theme.NS.fg : Theme.NS.muted]
        let string = NSAttributedString(string: text, attributes: attributes)
        let size = string.size()
        let x = max(bounds.maxX - Theme.space2 - size.width, Theme.space2)
        string.draw(with: NSRect(x: x, y: (bounds.height - size.height) / 2, width: bounds.width - x - Theme.space2, height: size.height),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        guard FocusVisibility.showsRing(for: self) else { return }
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 3), xRadius: Theme.radiusSmall, yRadius: Theme.radiusSmall).fill()
    }

    // MARK: Input

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) { pressed = true }

    override func mouseUp(with event: NSEvent) {
        pressed = false
        if bounds.contains(convert(event.locationInWindow, from: nil)) { togglePopover() }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 49 || event.keyCode == 36 || event.keyCode == 76 { togglePopover() } else { super.keyDown(with: event) }
    }

    override func accessibilityPerformPress() -> Bool { togglePopover(); return true }

    private func updatePress() {
        guard let layer else { return }
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let scale: CGFloat = pressed && !reduce ? 0.97 : 1
        layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer.position = CGPoint(x: frame.midX, y: frame.midY)
        CATransaction.begin()
        CATransaction.setAnimationDuration(Theme.dur1)
        layer.setAffineTransform(CGAffineTransform(scaleX: scale, y: scale))
        CATransaction.commit()
        needsDisplay = true
    }

    /// Opens or closes the detail popover.
    func togglePopover() {
        if let popover, popover.isShown { popover.close(); return }
        let detail = PlaybackStatisticsDetailView()
        detail.show(monitor.snapshot)
        let controller = NSViewController()
        controller.view = detail
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = controller
        popover.contentSize = detail.fittingSize
        self.detail = detail
        self.popover = popover
        popover.show(relativeTo: bounds, of: self, preferredEdge: .minY)
        needsDisplay = true
    }
}

/// The popover's table of numbers, updated in place with each reading.
@MainActor
final class PlaybackStatisticsDetailView: NSView {
    private let grid = NSGridView()
    private var values: [NSTextField] = []
    private let heading = NSTextField(labelWithString: "Playback statistics")
    private let note = NSTextField(wrappingLabelWithString: "")

    init() {
        super.init(frame: .zero)
        heading.font = Theme.Statistics.headingFont
        heading.textColor = Theme.NS.fg
        note.font = Theme.nsSmallFont
        note.textColor = Theme.NS.muted
        note.preferredMaxLayoutWidth = Theme.Statistics.popoverWidth - Theme.space4 * 2
        note.stringValue = "Delivered is what the engine handed the viewer at each deadline; presented is what the viewer put on screen. Updated four times a second while playing."
        grid.rowSpacing = Theme.space1
        grid.columnSpacing = Theme.space3
        for (label, value) in PlaybackStatisticsFormat.details(PlaybackStatisticsSnapshot()) {
            let name = NSTextField(labelWithString: label)
            name.font = Theme.nsSmallFont
            name.textColor = Theme.NS.muted
            let field = NSTextField(labelWithString: value)
            field.font = Theme.Statistics.detailFont
            field.textColor = Theme.NS.fg
            field.lineBreakMode = .byTruncatingTail
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            grid.addRow(with: [name, field])
            values.append(field)
        }
        grid.column(at: 0).width = Theme.Statistics.labelColumn
        let stack = NSStackView(views: [heading, grid, note])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Theme.space3
        stack.edgeInsets = NSEdgeInsets(top: Theme.space4, left: Theme.space4, bottom: Theme.space4, right: Theme.space4)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(equalToConstant: Theme.Statistics.popoverWidth),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("created in code") }

    /// The values shown now, in row order (tests).
    var shownValues: [String] { values.map(\.stringValue) }

    func show(_ snapshot: PlaybackStatisticsSnapshot) {
        for (field, row) in zip(values, PlaybackStatisticsFormat.details(snapshot)) where field.stringValue != row.1 {
            field.stringValue = row.1
        }
    }
}

/// The readout in SwiftUI's status bar: a fixed-width AppKit view that updates itself.
struct PlaybackStatisticsReadout: NSViewRepresentable {
    let monitor: PlaybackStatisticsMonitor

    func makeNSView(context: Context) -> PlaybackStatisticsLabel { PlaybackStatisticsLabel(monitor: monitor) }
    func updateNSView(_ view: PlaybackStatisticsLabel, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PlaybackStatisticsLabel, context: Context) -> CGSize? {
        CGSize(width: PlaybackStatisticsLabel.width, height: proposal.height ?? Theme.statusHeight)
    }
}
