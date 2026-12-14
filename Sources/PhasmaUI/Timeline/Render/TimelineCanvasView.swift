// OWNER: Timeline workstream. One view backed by a `CAMetalLayer`, drawn on demand: the outline and the
// time area are each one of these. Adapted from Kinema's `TimelineClipView` (itself from Spectra's
// `MetalLayerHost`): AppKit never asks a Metal-backed view to draw, so a change un-pauses a display link
// for exactly one tick; nothing ticks while nothing changes, and a frame skipped while the window is
// covered is drawn when it shows again.
import AppKit
import Metal
import PhasmaCore
import QuartzCore

@MainActor
final class TimelineCanvasView: NSView {
    /// Fills the scene for a frame (the panel provides it). Reads only untracked snapshots.
    var build: ((inout SceneWriter) -> Void)?
    var background: (() -> SIMD4<Float>)?
    /// Tests and snapshots: never present to a drawable; frames are drawn by `renderImage`.
    var rendersOffscreen = false
    private(set) var presentedFrameCount = 0
    private(set) var framesBuilt = 0
    /// CPU time spent building and encoding the last frame, seconds.
    private(set) var lastFrameCPUSeconds: Double = 0
    /// Main-thread time spent building, encoding and committing frames, all told.
    private(set) var drawTime: Duration = .zero

    let renderer: TimelineRenderer?
    private var scene = TimelineScene()
    private var link: CADisplayLink?
    private var frameRequested = false
    private var deferredWhileHidden = false
    private var occlusionObserver: (any NSObjectProtocol)?
    private var offscreenTarget: (any MTLTexture)?

    var metalLayer: CAMetalLayer? { layer as? CAMetalLayer }

    override init(frame: NSRect) {
        renderer = TimelineRenderer.shared()
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("created in code") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func makeBackingLayer() -> CALayer {
        let layer = CAMetalLayer()
        layer.device = renderer?.device.device
        layer.pixelFormat = TimelineRenderer.pixelFormat
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.framebufferOnly = true
        layer.isOpaque = true
        layer.maximumDrawableCount = 3
        layer.allowsNextDrawableTimeout = true
        layer.needsDisplayOnBoundsChange = true
        return layer
    }

    private var backingScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        frameRequested = false
        checkRequested = false
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        guard let window else { return }
        occlusionObserver = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window,
                                                                   queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.deferredWhileHidden, self.window?.occlusionState.contains(.visible) == true else { return }
                self.deferredWhileHidden = false
                self.requestFrame()
            }
        }
        requestFrame()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        requestFrame()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        requestFrame()
    }

    /// Asks for one frame at the next display refresh. Any number of requests before it collapse into one.
    func requestFrame() {
        requestCount += 1
        guard !rendersOffscreen, !frameRequested, window != nil else { return }
        frameRequested = true
        if link == nil {
            let created = displayLink(target: FrameTick(self), selector: #selector(FrameTick.tick))
            created.add(to: .main, forMode: .common)
            link = created
        }
        link?.isPaused = false
    }

    /// Every `requestFrame` call (tests check what a change asked to redraw).
    private(set) var requestCount = 0

    /// True while a frame is waiting for the display link (the link is otherwise paused).
    var isFramePending: Bool { frameRequested }

    /// Asked at the display refresh after `requestCheck`, when no frame was requested anyway: true
    /// draws one. (Whatever asked for the check decides there, once per refresh however often it asked.)
    var check: (() -> Bool)?
    private var checkRequested = false

    /// Asks `check` at the next display refresh whether to draw. Returns false when this view can't
    /// tick (off screen, or drawing offscreen for tests): the caller decides now instead.
    @discardableResult
    func requestCheck() -> Bool {
        guard !rendersOffscreen, window != nil else { return false }
        guard !checkRequested, !frameRequested else { return true }
        checkRequested = true
        if link == nil {
            let created = displayLink(target: FrameTick(self), selector: #selector(FrameTick.tick))
            created.add(to: .main, forMode: .common)
            link = created
        }
        link?.isPaused = false
        return true
    }

    fileprivate func tick() {
        link?.isPaused = true
        let draws = frameRequested || (checkRequested && check?() == true)
        frameRequested = false
        checkRequested = false
        if draws { present() }
    }

    override func updateLayer() { present() }

    private func present() { BenchProbe.measure("timeline draw") { presentNow() } }

    private func presentNow() {
        guard let renderer, let layer = metalLayer else { return }
        let scale = backingScale
        let width = (bounds.width * scale).rounded(), height = (bounds.height * scale).rounded()
        guard width >= 1, height >= 1 else { return }
        guard let window, window.occlusionState.contains(.visible) else { deferredWhileHidden = true; return }
        layer.contentsScale = scale
        let drawableSize = CGSize(width: width, height: height)
        if layer.drawableSize != drawableSize { layer.drawableSize = drawableSize }
        let started = DispatchTime.now().uptimeNanoseconds
        let clock = ContinuousClock.now
        defer { drawTime += ContinuousClock.now - clock }
        buildScene(scale: scale, renderer: renderer)
        guard let drawable = layer.nextDrawable(), let commandBuffer = renderer.device.queue.makeCommandBuffer() else { return }
        renderer.encode(scene, target: drawable.texture, commandBuffer: commandBuffer)
        commandBuffer.present(drawable)
        commandBuffer.commit()
        ActivityCounters.record(.timelineSubmission)
        lastFrameCPUSeconds = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9
        presentedFrameCount += 1
    }

    private func buildScene(scale: CGFloat, renderer: TimelineRenderer) {
        framesBuilt += 1
        var taken = TimelineScene()
        swap(&taken, &scene)
        taken.reset(background: (background?() ?? SIMD4(0, 0, 0, 1)).premultiplied())
        var writer = SceneWriter(scene: taken, scale: scale, atlas: renderer.labels, bounds: CGRect(origin: .zero, size: bounds.size))
        build?(&writer)
        scene = writer.scene
    }

    /// Renders one frame off screen at `scale` and returns it (waits for the GPU). Nil without Metal.
    func renderImage(scale: CGFloat) -> CGImage? {
        guard let renderer else { return nil }
        let width = Int((bounds.width * scale).rounded()), height = Int((bounds.height * scale).rounded())
        guard width > 0, height > 0 else { return nil }
        if offscreenTarget?.width != width || offscreenTarget?.height != height {
            offscreenTarget = renderer.makeOffscreenTarget(width: width, height: height)
        }
        guard let target = offscreenTarget, let commandBuffer = renderer.device.queue.makeCommandBuffer() else { return nil }
        let started = DispatchTime.now().uptimeNanoseconds
        buildScene(scale: scale, renderer: renderer)
        renderer.encode(scene, target: target, commandBuffer: commandBuffer)
        commandBuffer.commit()
        ActivityCounters.record(.timelineSubmission)
        lastFrameCPUSeconds = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9
        commandBuffer.waitUntilCompleted()
        presentedFrameCount += 1
        return TimelineRenderer.image(from: target)
    }

    /// Builds and encodes (but doesn't wait for) one frame into an offscreen target: the CPU cost of a
    /// frame, for the bench. Returns seconds.
    func measureFrame(scale: CGFloat) -> Double {
        guard let renderer else { return 0 }
        let width = Int((bounds.width * scale).rounded()), height = Int((bounds.height * scale).rounded())
        guard width > 0, height > 0 else { return 0 }
        if offscreenTarget?.width != width || offscreenTarget?.height != height {
            offscreenTarget = renderer.makeOffscreenTarget(width: width, height: height)
        }
        guard let target = offscreenTarget, let commandBuffer = renderer.device.queue.makeCommandBuffer() else { return 0 }
        let started = DispatchTime.now().uptimeNanoseconds
        buildScene(scale: scale, renderer: renderer)
        renderer.encode(scene, target: target, commandBuffer: commandBuffer)
        commandBuffer.commit()
        ActivityCounters.record(.timelineSubmission)
        let seconds = Double(DispatchTime.now().uptimeNanoseconds - started) / 1e9
        commandBuffer.waitUntilCompleted()
        return seconds
    }

    var lastSceneInstanceCount: Int { scene.instanceCount }

    isolated deinit {
        link?.invalidate()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
    }
}

/// The display link's target. The link retains it, so it holds the view weakly.
@MainActor
private final class FrameTick: NSObject {
    private weak var view: TimelineCanvasView?
    init(_ view: TimelineCanvasView) { self.view = view }
    @objc func tick() { view?.tick() }
}
