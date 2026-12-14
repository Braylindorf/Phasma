// OWNER: Viewer workstream. Rulers along the top and left of the viewer, in composition pixels, with
// the pointer's position marked; guides are dragged out of them.
import AppKit
import PhasmaCore

@MainActor
final class ViewerRulerView: NSView {
    enum Orientation { case horizontal, vertical }

    let orientation: Orientation
    weak var controller: ViewerController?
    /// The overlay the controller's coordinates belong to.
    weak var overlay: NSView?
    /// The composition ↔ overlay mapping, and the ruler's offset from the overlay's origin.
    var mapping = ViewMapping(origin: .zero, scale: 1) { didSet { if mapping != oldValue { needsDisplay = true } } }
    var compositionSize = PixelSize(width: 0, height: 0) { didSet { if compositionSize != oldValue { needsDisplay = true } } }
    /// The pointer's composition position along this ruler, or nil.
    var pointer: Double? { didSet { if pointer != oldValue { needsDisplay = true } } }

    init(_ orientation: Orientation) {
        self.orientation = orientation
        super.init(frame: .zero)
        setAccessibilityRole(.ruler)
        setAccessibilityLabel(orientation == .horizontal ? "Horizontal ruler" : "Vertical ruler")
        toolTip = "Drag into the picture to add a guide"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("ViewerRulerView is created in code") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// A tick spacing in composition pixels that leaves at least `minimum` points between labels.
    static func step(scale: CGFloat, minimum: CGFloat = 50) -> Double {
        guard scale > 0 else { return 100 }
        let candidates: [Double] = [1, 2, 5, 10, 20, 25, 50, 100, 200, 250, 500, 1000, 2000, 5000, 10000]
        return candidates.first { CGFloat($0) * scale >= minimum } ?? 10000
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let appearance = effectiveAppearance
        ctx.setFillColor(Theme.Viewer.rulerBackground.cgColor(in: appearance))
        ctx.fill(bounds)
        let s = window?.backingScaleFactor ?? 2
        let horizontal = orientation == .horizontal
        // The overlay's coordinates along this ruler.
        let offset: CGFloat = overlay.map { o in horizontal ? convert(CGPoint.zero, from: o).x : convert(CGPoint.zero, from: o).y } ?? 0
        let length = horizontal ? bounds.width : bounds.height
        let thickness = horizontal ? bounds.height : bounds.width
        let origin = (horizontal ? mapping.origin.x : mapping.origin.y) + offset
        let scale = mapping.scale
        guard scale > 0 else { return }
        let major = Self.step(scale: scale)
        // Ten minor steps when that leaves them at least 4 points apart, else five, else two.
        let minor = [10.0, 5, 2].map { major / $0 }.first { CGFloat($0) * scale >= 4 && $0 >= 1 } ?? major
        let first = Double((-origin) / scale), last = Double((length - origin) / scale)
        let tick = CGMutablePath()
        var labels: [(CGFloat, String)] = []
        var v = (first / minor).rounded(.down) * minor
        while v <= last + minor {
            let at = OverlayRenderer.crisp(origin + CGFloat(v) * scale, s)
            let isMajor = abs((v / major).rounded() * major - v) < 1e-6
            let size: CGFloat = isMajor ? thickness * 0.6 : thickness * 0.25
            if horizontal {
                tick.move(to: CGPoint(x: at, y: thickness)); tick.addLine(to: CGPoint(x: at, y: thickness - size))
            } else {
                tick.move(to: CGPoint(x: thickness, y: at)); tick.addLine(to: CGPoint(x: thickness - size, y: at))
            }
            if isMajor { labels.append((at, String(Int(v.rounded())))) }
            v += minor
        }
        ctx.addPath(tick)
        ctx.setStrokeColor(Theme.Viewer.rulerTick.cgColor(in: appearance))
        ctx.setLineWidth(1 / s)
        ctx.strokePath()
        let attributes: [NSAttributedString.Key: Any] = [.font: Theme.Viewer.rulerFont,
                                                         .foregroundColor: Theme.Viewer.rulerText.resolved(in: appearance)]
        for (at, text) in labels {
            let string = NSAttributedString(string: text, attributes: attributes)
            // A label that would run off the end isn't drawn (half a number reads as a different one).
            if at + 3 + string.size().width > length { continue }
            if horizontal {
                string.draw(at: CGPoint(x: at + 3, y: 1))
            } else {
                ctx.saveGState()
                ctx.translateBy(x: 1, y: at - 3)
                ctx.rotate(by: -.pi / 2)
                string.draw(at: .zero)
                ctx.restoreGState()
            }
        }
        // The composition's extent, as a faint band.
        let a = origin, b = origin + CGFloat(horizontal ? compositionSize.width : compositionSize.height) * scale
        ctx.setFillColor(Theme.Viewer.rulerTick.cgColor(in: appearance).copy(alpha: 0.08) ?? .clear)
        ctx.fill(horizontal ? CGRect(x: a, y: 0, width: b - a, height: thickness) : CGRect(x: 0, y: a, width: thickness, height: b - a))
        if let pointer {
            let at = OverlayRenderer.crisp(origin + CGFloat(pointer) * scale, s)
            let mark = CGMutablePath()
            if horizontal { mark.move(to: CGPoint(x: at, y: 0)); mark.addLine(to: CGPoint(x: at, y: thickness)) }
            else { mark.move(to: CGPoint(x: 0, y: at)); mark.addLine(to: CGPoint(x: thickness, y: at)) }
            ctx.addPath(mark)
            ctx.setStrokeColor(Theme.Viewer.rulerPointer.cgColor(in: appearance))
            ctx.setLineWidth(1)
            ctx.strokePath()
        }
        // The edge against the picture.
        ctx.setFillColor(Theme.Viewer.rulerLine.cgColor(in: appearance))
        ctx.fill(horizontal ? CGRect(x: 0, y: thickness - 1 / s, width: length, height: 1 / s)
                            : CGRect(x: thickness - 1 / s, y: 0, width: 1 / s, height: length))
    }

    // MARK: Dragging out a guide

    private func overlayPoint(_ event: NSEvent) -> CGPoint {
        guard let overlay else { return .zero }
        return overlay.convert(event.locationInWindow, from: nil)
    }

    override func mouseDown(with event: NSEvent) {
        controller?.beginNewGuide(orientation == .horizontal ? .horizontal : .vertical, at: overlayPoint(event))
    }

    override func mouseDragged(with event: NSEvent) {
        controller?.mouseDragged(PointerEvent(location: overlayPoint(event), modifiers: event.modifierFlags))
    }

    override func mouseUp(with event: NSEvent) {
        controller?.mouseUp(PointerEvent(location: overlayPoint(event), modifiers: event.modifierFlags))
    }
}

extension NSColor {
    /// The color as it resolves in `appearance` (for attributed strings drawn outside AppKit's pass).
    func resolved(in appearance: NSAppearance) -> NSColor {
        NSColor(cgColor: cgColor(in: appearance)) ?? self
    }
}

/// The square where the two rulers meet: ruler surface with the edge line.
@MainActor
final class ViewerRulerCorner: NSView {
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let appearance = effectiveAppearance
        let s = window?.backingScaleFactor ?? 2
        ctx.setFillColor(Theme.Viewer.rulerBackground.cgColor(in: appearance))
        ctx.fill(bounds)
        ctx.setFillColor(Theme.Viewer.rulerLine.cgColor(in: appearance))
        ctx.fill(CGRect(x: bounds.maxX - 1 / s, y: 0, width: 1 / s, height: bounds.height))
        ctx.fill(CGRect(x: 0, y: bounds.maxY - 1 / s, width: bounds.width, height: 1 / s))
    }
}
