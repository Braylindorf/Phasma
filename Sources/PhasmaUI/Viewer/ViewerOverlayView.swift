// OWNER: Viewer workstream. The AppKit view over the picture: draws the overlay scene, takes the
// mouse, keys, scrolling and pinches, and hands them to the `ViewerController`. Adapted from
// Kinema's MonitorOverlayView (same owner): drawn facts computed outside `draw` and compared.
import AppKit
import PhasmaCore

@MainActor
final class ViewerOverlayView: NSView {
    weak var controller: ViewerController?
    /// What is drawn. Set from outside drawing; a change marks the view for display.
    var scene = OverlayScene() { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Rasterising many antialiased marks is milliseconds of CPU: record the drawing on the main
        // thread and let Core Animation rasterise it on its own threads.
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.drawsAsynchronously = true
        // The overlay is the stage: a box that runs past it (a layer hanging off the composition, zoomed
        // in) must not draw into the footer, the rulers or the panels around the viewer.
        clipsToBounds = true
        setAccessibilityRole(.group)
        setAccessibilityLabel("Composition viewer")
        registerForDrops()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("ViewerOverlayView is created in code") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.clip(to: bounds)
        OverlayRenderer.draw(scene, in: ctx, bounds: bounds)
        ctx.restoreGState()
    }

    // MARK: Pointer

    private func pointer(_ event: NSEvent) -> PointerEvent {
        PointerEvent(location: convert(event.locationInWindow, from: nil), modifiers: event.modifierFlags,
                     clickCount: event.type == .leftMouseDown || event.type == .leftMouseUp ? event.clickCount : 1)
    }

    override func mouseDown(with event: NSEvent) {
        if window?.firstResponder !== self, controller?.textController == nil { window?.makeFirstResponder(self) }
        controller?.mouseDown(pointer(event))
        updateCursor(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseDragged(with event: NSEvent) { controller?.mouseDragged(pointer(event)) }

    override func mouseUp(with event: NSEvent) {
        controller?.mouseUp(pointer(event))
        updateCursor(at: convert(event.locationInWindow, from: nil))
    }

    override func rightMouseDown(with event: NSEvent) { super.rightMouseDown(with: event) }

    override func scrollWheel(with event: NSEvent) {
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
        controller?.scroll(dx: event.scrollingDeltaX * scale, dy: event.scrollingDeltaY * scale,
                           at: convert(event.locationInWindow, from: nil), modifiers: event.modifierFlags)
    }

    override func magnify(with event: NSEvent) {
        controller?.magnify(by: event.magnification, at: convert(event.locationInWindow, from: nil))
    }

    // MARK: Cursor

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        updateCursor(at: point)
        onPointerMove?(point)
    }

    override func mouseExited(with event: NSEvent) { onPointerMove?(nil) }

    /// The pointer's place over the overlay (nil: it left), for the rulers' marks.
    var onPointerMove: ((CGPoint?) -> Void)?
    override func cursorUpdate(with event: NSEvent) { updateCursor(at: convert(event.locationInWindow, from: nil)) }

    func updateCursor(at point: CGPoint) {
        guard let controller else { return }
        cursor(for: controller, at: point).set()
    }

    private func cursor(for controller: ViewerController, at point: CGPoint) -> NSCursor {
        switch controller.effectiveTool {
        case .hand: return controller.isDragging ? .closedHand : .openHand
        case .zoom: return NSEvent.modifierFlags.contains(.option) ? ViewerCursors.zoomOut : ViewerCursors.zoomIn
        case .pen: return ViewerCursors.pen
        case .rectangle, .roundedRectangle, .ellipse, .polygon, .star: return .crosshair
        case .text: return .iBeam
        case .rotate: return ViewerCursors.rotate
        case .anchorPoint: return ViewerCursors.anchor
        case .selection:
            if controller.textController != nil { return .iBeam }
            if controller.guide(at: point) != nil {
                return controller.guide(at: point)?.axis == .vertical ? .resizeLeftRight : .resizeUpDown
            }
            let p = controller.mapping.composition(point)
            if let (_, handle) = controller.handle(at: p, poses: controller.selectedPoses()) {
                switch handle {
                case .corner(let i): return NSCursor.frameResize(position: [.topLeft, .topRight, .bottomRight, .bottomLeft][i % 4], directions: .all)
                case .edge(let i): return NSCursor.frameResize(position: [.top, .right, .bottom, .left][i % 4], directions: .all)
                case .rotate: return ViewerCursors.rotate
                case .anchor, .body: return .openHand
                }
            }
            return .arrow
        }
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        guard let controller else { return super.keyDown(with: event) }
        if controller.keyDown(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers ?? "", modifiers: event.modifierFlags) {
            updateCursor(at: convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil))
            return
        }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        if controller?.keyUp(keyCode: event.keyCode) == true {
            updateCursor(at: convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil))
            return
        }
        super.keyUp(with: event)
    }

    // MARK: Edit menu (through the responder chain while the viewer has focus)

    /// ⌘A: every point of the paths being edited, or every unlocked layer.
    override func selectAll(_ sender: Any?) { controller?.selectAll() }

    /// ⌫: selected path points go. The viewer takes Delete only while path points are selected;
    /// otherwise the command passes up the chain to the session (layers, keys, effects, masks).
    @objc func delete(_ sender: Any?) { controller?.deleteSelectedVertices() }

    nonisolated override func responds(to selector: Selector!) -> Bool {
        guard selector == #selector(delete(_:)), Thread.isMainThread else { return super.responds(to: selector) }
        return MainActor.assumeIsolated { !(controller?.selectedVertices.isEmpty ?? true) }
    }
}

/// The viewer's tool cursors, drawn from SF Symbols (outlined so they read on light and dark pictures),
/// made once.
@MainActor
enum ViewerCursors {
    static let rotate = make("arrow.clockwise", hotSpot: CGPoint(x: 9, y: 9))
    static let zoomIn = make("plus.magnifyingglass", hotSpot: CGPoint(x: 7, y: 7))
    static let zoomOut = make("minus.magnifyingglass", hotSpot: CGPoint(x: 7, y: 7))
    static let pen = make("pencil.tip", hotSpot: CGPoint(x: 9, y: 17))
    static let anchor = make("scope", hotSpot: CGPoint(x: 9, y: 9))

    /// An 18 pt symbol in black over a white outline; `hotSpot` in points from the top-left.
    static func make(_ symbol: String, hotSpot: CGPoint) -> NSCursor {
        let size = NSSize(width: 18, height: 18)
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        guard let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else {
            return .crosshair
        }
        let image = NSImage(size: size, flipped: false) { rect in
            let g = glyph.size
            let origin = CGPoint(x: (rect.width - g.width) / 2, y: (rect.height - g.height) / 2)
            // The outline: the glyph tinted white, drawn around the centre.
            let outline = tinted(glyph, .white)
            for dx in [-1.0, 0, 1] { for dy in [-1.0, 0, 1] where dx != 0 || dy != 0 {
                outline.draw(in: CGRect(origin: CGPoint(x: origin.x + dx, y: origin.y + dy), size: g))
            } }
            tinted(glyph, .black).draw(in: CGRect(origin: origin, size: g))
            return true
        }
        return NSCursor(image: image, hotSpot: hotSpot)
    }

    private static func tinted(_ image: NSImage, _ color: NSColor) -> NSImage {
        NSImage(size: image.size, flipped: false) { rect in
            image.draw(in: rect)
            color.set()
            rect.fill(using: .sourceAtop)
            return true
        }
    }
}
