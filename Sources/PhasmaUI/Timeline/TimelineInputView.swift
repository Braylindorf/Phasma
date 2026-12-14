// OWNER: Timeline workstream. The transparent layer over both canvases that takes the mouse, the trackpad,
// the keyboard and drops, and hands them to the panel (which owns the gesture state). It sets the cursor
// for what is under the pointer and exposes the visible rows to accessibility. Adapted from Kinema's
// timeline input view.
import AppKit
import PhasmaCore

@MainActor
final class TimelineInputView: NSView {
    weak var panel: TimelinePanelView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes(PhasmaPasteboard.dragTypes)
        setAccessibilityElement(true)
        setAccessibilityRole(.outline)
        setAccessibilityLabel("Layers and properties")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("created in code") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func becomeFirstResponder() -> Bool { panel?.requestFrames(time: false); return true }
    override func resignFirstResponder() -> Bool { panel?.requestFrames(time: false); return true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate],
                                       owner: self, userInfo: nil))
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func mouseDown(with event: NSEvent) { panel?.inputMouseDown(at: point(event), event: event) }
    override func mouseDragged(with event: NSEvent) { panel?.inputMouseDragged(to: point(event), event: event) }
    override func mouseUp(with event: NSEvent) { panel?.inputMouseUp(at: point(event), event: event) }
    override func rightMouseDown(with event: NSEvent) {
        if let menu = panel?.contextMenu(at: point(event)) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }

    override func mouseMoved(with event: NSEvent) {
        let p = point(event)
        panel?.inputMouseMoved(to: p)
        updateCursor(at: p)
    }

    override func mouseExited(with event: NSEvent) { panel?.overlay.hoverRow = nil }
    override func cursorUpdate(with event: NSEvent) { updateCursor(at: point(event)) }
    override func scrollWheel(with event: NSEvent) { panel?.inputScroll(event, at: point(event)) }
    override func magnify(with event: NSEvent) { panel?.inputMagnify(event, at: point(event)) }
    override func keyDown(with event: NSEvent) { if panel?.handleKey(event) != true { super.keyDown(with: event) } }
    override func cancelOperation(_ sender: Any?) { panel?.cancelGesture() }

    override func menu(for event: NSEvent) -> NSMenu? { panel?.contextMenu(at: point(event)) }

    func updateCursor(at point: CGPoint) {
        guard let panel, panel.gesture == nil else { return }
        cursor(for: panel.hit(point)).set()
    }

    private func cursor(for hit: TimelineHit) -> NSCursor {
        if case .value(_, let field) = hit, case .number = field.kind { return .resizeLeftRight }
        return switch hit {
        case .divider, .columnEdge: .resizeLeftRight
        case .bar(_, .start): .columnResize(directions: .right)
        case .bar(_, .end): .columnResize(directions: .left)
        case .bar(_, .slip): .resizeLeftRight
        case .workArea(.start), .workArea(.end), .zoomBar(.start), .zoomBar(.end): .resizeLeftRight
        case .parentWhip, .matteWhip, .expressionWhip: .pointingHand
        case .key, .summaryKey, .graphPoint, .graphHandle, .compMarker, .layerMarker: .pointingHand
        default: .arrow
        }
    }

    // MARK: Drops

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        panel?.dropUpdated(sender.draggingPasteboard, at: convert(sender.draggingLocation, from: nil)) ?? []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) { panel?.dropEnded() }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        panel?.performDrop(sender.draggingPasteboard, at: convert(sender.draggingLocation, from: nil)) ?? false
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) { panel?.dropEnded() }

    // MARK: Accessibility: the visible rows, from the shared layout

    override func accessibilityChildren() -> [Any]? {
        guard let panel else { return nil }
        return panel.metrics.visibleRows.map { index -> NSAccessibilityElement in
            let row = panel.rows[index]
            let element = NSAccessibilityElement()
            element.setAccessibilityParent(self)
            element.setAccessibilityRole(row.kind == .layer ? .row : .cell)
            element.setAccessibilityLabel(panel.accessibilityLabel(for: index))
            let rect = panel.metrics.rowRect(index, width: bounds.width)
            element.setAccessibilityFrameInParentSpace(rect)
            if row.kind == .layer || row.kind == .group { element.setAccessibilityDisclosed(row.isExpanded) }
            return element
        }
    }
}
