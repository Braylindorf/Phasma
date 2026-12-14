// OWNER: Interface workstream (U1, Round 5B). A row's moving preview in Effects & Presets: a backdrop
// (chosen against the words' own colour, dark for light-emitting effects) and a layer whose contents
// are the engine's frame as an IOSurface — no copy, no CPU read-back, nothing for SwiftUI to redraw.
// Until a poster arrives, or when the engine can't make previews, a quiet placeholder shows.
import AppKit
import PhasmaCore

@MainActor
final class EffectPosterView: NSView, EffectPreviewSurface {
    private(set) var effectID: String
    weak var player: EffectPreviewPlayer?
    /// Light-emitting (Energy): always the dark backdrop.
    var emitsLight = false { didSet { if emitsLight != oldValue { updateBackdrop() } } }
    /// The words previews are drawn with (the backdrop is chosen against their colour).
    var document: TextDocument? { didSet { if document != oldValue { updateBackdrop() } } }

    private let pictureLayer = CALayer()
    private let placeholderLayer = CALayer()
    private(set) var shownFrame: VideoFrame?
    private(set) var isPlaying = false
    private var isRegistered = false
    private var occlusionObserver: NSObjectProtocol?

    init(effectID: String) {
        self.effectID = effectID
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        guard let layer else { return }
        layer.cornerRadius = Theme.EffectsBrowser.posterRadius
        layer.masksToBounds = true
        pictureLayer.contentsGravity = .resizeAspect
        pictureLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        placeholderLayer.contentsGravity = .center
        placeholderLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        layer.addSublayer(pictureLayer)
        layer.addSublayer(placeholderLayer)
        updateBackdrop()
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// True once a poster (or a playing frame) shows.
    var hasPoster: Bool { shownFrame != nil }

    /// The row was reused for another effect.
    func setEffect(_ id: String) {
        guard id != effectID else { return }
        if isRegistered { player?.unregister(self) }
        isRegistered = false
        effectID = id
        show(nil)
        attach()
    }

    // MARK: Being on screen

    var wantsPoster: Bool { window != nil && !isHiddenOrHasHiddenAncestor && !bounds.isEmpty }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pictureLayer.frame = bounds
        placeholderLayer.frame = bounds
        CATransaction.commit()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let had = !bounds.isEmpty
        super.setFrameSize(newSize)
        needsLayout = true
        if !had { attach() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        guard let window else {
            if isRegistered { player?.unregister(self) }
            isRegistered = false
            return
        }
        occlusionObserver = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // A hidden window shows nothing: no preview plays into it.
                guard let self, let window = self.window, !window.occlusionState.contains(.visible) else { return }
                if self.player?.playingID == self.effectID { self.player?.stop() }
            }
        }
        attach()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        attach()
    }

    override func viewDidHide() {
        super.viewDidHide()
        if isRegistered { player?.unregister(self) }
        isRegistered = false
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        layer?.contentsScale = scale
        pictureLayer.contentsScale = scale
        placeholderLayer.contentsScale = scale
        updatePlaceholder()
    }

    /// Joins the player once on screen (it shows the poster it has, or makes one).
    func attach() {
        guard let player else { return }
        if !isRegistered, window != nil, !isHiddenOrHasHiddenAncestor {
            isRegistered = true
            player.register(self)
        } else if isRegistered, !hasPoster {
            player.loadPoster(for: self)
        }
    }

    func detach() {
        if isRegistered { player?.unregister(self) }
        isRegistered = false
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updatePlaceholder()
    }

    // MARK: EffectPreviewSurface

    func show(_ frame: VideoFrame?) {
        shownFrame = frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pictureLayer.contents = frame.flatMap { CVPixelBufferGetIOSurface($0.pixelBuffer)?.takeUnretainedValue() }
        placeholderLayer.isHidden = frame != nil
        CATransaction.commit()
    }

    func setPlaying(_ playing: Bool) {
        isPlaying = playing
    }

    func makeClock() -> (any PreviewClock)? { window == nil ? nil : DisplayLinkClock(view: self) }

    // MARK: Drawing

    private func updateBackdrop() {
        layer?.backgroundColor = Theme.EffectsBrowser.backdrop(for: document, emitsLight: emitsLight).cgColor
        updatePlaceholder()
    }

    /// A light "textformat" symbol on the backdrop: the quiet placeholder.
    private func updatePlaceholder() {
        let dark = Theme.EffectsBrowser.backdropIsDark(for: document, emitsLight: emitsLight)
        let tint = NSColor(white: dark ? 1 : 0, alpha: 0.35)
        guard let symbol = NSImage(systemSymbolName: emitsLight ? "sparkle" : "textformat", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .light)) else { return }
        placeholderLayer.contents = symbol.tinted(tint)
    }
}

extension EffectPosterView: OffscreenSnapshotting {
    /// Snapshots can't see an IOSurface in a layer: the backdrop, the frame (or the placeholder) are
    /// drawn into an image, with what the scroll view clips away left transparent.
    func snapshotImage(scale: CGFloat) -> CGImage? {
        guard bounds.width > 0, bounds.height > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * scale), pixelsHigh: Int(bounds.height * scale),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        // The size in points first: the context then draws in points at `scale` pixels each.
        rep.size = bounds.size
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        let cg = context.cgContext
        let rect = CGRect(origin: .zero, size: bounds.size)
        cg.saveGState()
        cg.addPath(CGPath(roundedRect: rect, cornerWidth: Theme.EffectsBrowser.posterRadius, cornerHeight: Theme.EffectsBrowser.posterRadius, transform: nil))
        cg.clip()
        cg.setFillColor(Theme.EffectsBrowser.backdrop(for: document, emitsLight: emitsLight).cgColor)
        cg.fill(rect)
        if let picture = shownFrame.flatMap({ PixelBuffers.cgImage(from: $0.pixelBuffer) }) {
            cg.interpolationQuality = .high
            let aspect = CGFloat(picture.width) / CGFloat(max(picture.height, 1))
            var fit = rect
            if rect.width / rect.height > aspect { fit.size.width = rect.height * aspect } else { fit.size.height = rect.width / aspect }
            fit.origin = CGPoint(x: rect.midX - fit.width / 2, y: rect.midY - fit.height / 2)
            cg.draw(picture, in: fit)
        } else if let symbol = placeholderLayer.contents as? NSImage {
            let size = symbol.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            symbol.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
            NSGraphicsContext.restoreGraphicsState()
        }
        cg.restoreGState()
        // What the scroll view clips away stays transparent (the runner draws the whole bounds).
        let visible = visibleRect
        if visible != bounds {
            let keep = CGRect(x: visible.minX, y: bounds.height - visible.maxY, width: visible.width, height: visible.height)
            let path = CGMutablePath()
            path.addRect(rect)
            path.addRect(keep)
            cg.addPath(path)
            cg.setBlendMode(.clear)
            cg.fillPath(using: .evenOdd)
        }
        context.flushGraphics()
        return rep.cgImage
    }
}

extension NSImage {
    /// The symbol drawn in one colour.
    func tinted(_ color: NSColor) -> NSImage {
        let image = NSImage(size: size, flipped: false) { rect in
            self.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        image.isTemplate = false
        return image
    }
}
