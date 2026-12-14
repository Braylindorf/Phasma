// OWNER: Interface workstream (A1; from the Shell's W8). The Composition panel around the viewer
// (`CompositionViewerView`, which owns the picture, the overlays and the footer with zoom, resolution,
// the view toggles, the snapshot and the playhead's timecode), plus what the workspace adds: the
// pointer probe that feeds the Info panel, and the empty state when no composition is open.
import AppKit
import Observation
import PhasmaCore
import PhasmaEngine
import PhasmaRender

/// The pixel under the pointer in the viewer, for the Info panel. Not observable: it changes on every
/// mouse move, so the Info panel's readout is an AppKit view that listens here.
@MainActor
public final class PointerReadout {
    public struct Sample: Equatable, Sendable {
        /// Composition pixels.
        public var position: CGPoint
        /// 0…255 per channel of the frame shown, straight from its pixels.
        public var red: Int, green: Int, blue: Int, alpha: Int
    }

    public private(set) var sample: Sample?
    private var listeners: [(Sample?) -> Void] = []

    public func listen(_ body: @escaping (Sample?) -> Void) {
        listeners.append(body)
        body(sample)
    }

    func post(_ sample: Sample?) {
        guard sample != self.sample else { return }
        self.sample = sample
        for listener in listeners { listener(sample) }
    }
}

@MainActor
public final class ViewerPanelView: NSView {
    public let session: EditorSession
    let state: WorkspaceState
    /// The composition viewer.
    public let viewer: CompositionViewerView
    public let pointer = PointerReadout()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "No composition is open.\nMake one with Composition ▸ New Composition (⌘N), or double-click one in the Project panel.")
    private var trackingArea: NSTrackingArea?

    init(session: EditorSession, state: WorkspaceState) {
        self.session = session
        self.state = state
        viewer = CompositionViewerView(session: session)
        super.init(frame: .zero)
        addSubview(viewer)
        emptyLabel.alignment = .center
        emptyLabel.font = Theme.nsBodyFont
        emptyLabel.textColor = Theme.NS.muted
        emptyLabel.isSelectable = false
        addSubview(emptyLabel)
        trackComposition()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("ViewerPanelView is created in code") }

    public override var isFlipped: Bool { true }

    public override func layout() {
        super.layout()
        viewer.frame = bounds
        emptyLabel.frame = NSRect(x: bounds.midX - 180, y: bounds.midY - 40, width: 360, height: 48)
    }

    /// The empty state follows whether a composition is open (a rare change).
    private func trackComposition() {
        withObservationTracking {
            emptyLabel.isHidden = session.activeCompositionID != nil
        } onChange: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.trackComposition() } }
        }
    }

    // MARK: Pointer probe

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    public override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        BenchProbe.measure("pointer readout") { probe(at: event.locationInWindow) }
    }

    public override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        pointer.post(nil)
    }

    /// Reads the shown frame's pixel under a window point (a single pixel of the IOSurface: no copy).
    func probe(at windowPoint: NSPoint) {
        let inner = viewer.viewer
        let p = inner.convert(windowPoint, from: nil)
        let rect = inner.pictureRect
        guard let composition = session.composition, rect.width > 0, rect.height > 0, rect.contains(p) else { pointer.post(nil); return }
        let u = (p.x - rect.minX) / rect.width
        let v = inner.isFlipped ? (p.y - rect.minY) / rect.height : (rect.maxY - p.y) / rect.height
        let position = CGPoint(x: (u * CGFloat(composition.size.width)).rounded(.down), y: (v * CGFloat(composition.size.height)).rounded(.down))
        var sample = PointerReadout.Sample(position: position, red: 0, green: 0, blue: 0, alpha: 0)
        if let frame = inner.currentFrame {
            let size = frame.size
            let x = min(max(Int(u * CGFloat(size.width)), 0), size.width - 1)
            let y = min(max(Int(v * CGFloat(size.height)), 0), size.height - 1)
            if let px = PixelBuffers.pixel(in: frame.pixelBuffer, x: x, y: y) {
                sample.red = Int(px.r)
                sample.green = Int(px.g)
                sample.blue = Int(px.b)
                sample.alpha = Int(px.a)
            }
        }
        pointer.post(sample)
    }
}

extension PreviewResolution {
    public var title: String {
        switch self {
        case .auto: "Auto"
        case .full: "Full"
        case .half: "Half"
        case .third: "Third"
        case .quarter: "Quarter"
        }
    }

    public var shortcut: Shortcut? {
        switch self {
        case .full: Shortcut("j")
        case .half: Shortcut("J")
        case .quarter: Shortcut("J", [.command, .option])
        case .auto: Shortcut("j", [.command, .option])
        case .third: nil
        }
    }
}
