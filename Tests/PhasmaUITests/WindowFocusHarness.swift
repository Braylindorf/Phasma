// OWNER: Shell workstream. A real (never shown) window holding a composition viewer, a timeline and a
// stand-in for the Character panel on one session, for tests of where focus and pointer presses go.
// Presses are reported to `WindowInput` exactly as the app's event monitor does before AppKit
// dispatches them; then the test hands them to the view the press landed on.
import AppKit
import Foundation
import PhasmaCore
import PhasmaEngine
@testable import PhasmaUI

@MainActor
final class WindowFocusHarness {
    let session: EditorSession
    let window: NSWindow
    let viewer: CompositionViewerView
    let timeline: TimelinePanelView
    /// Stands in for the Character panel: a formatting region with a field in it.
    let formatting = NSView()
    let formattingField = NSTextField()
    static let menu = MainMenu.build()

    init() throws {
        session = EditorSession(services: try TimelineHarness.services(), usesAudioDevice: false)
        session.addComposition(Composition(name: "Main", size: PixelSize(width: 400, height: 200), duration: MediaTime(seconds: 4)))
        session.isSnappingEnabled = false
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1600, height: 1000), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 1600, height: 1000))
        viewer = CompositionViewerView(session: session)
        timeline = TimelinePanelView(session: session)
        let actions = WorkspaceActions(session: session)
        viewer.nextResponder = actions
        timeline.nextResponder = actions
        timeline.rendersOffscreen = true
        viewer.frame = NSRect(x: 0, y: 368, width: 1000, height: 632)
        timeline.frame = NSRect(x: 0, y: 0, width: 1600, height: 360)
        formatting.frame = NSRect(x: 1000, y: 368, width: 600, height: 632)
        formattingField.frame = NSRect(x: 20, y: 20, width: 120, height: 22)
        formatting.addSubview(formattingField)
        for view in [viewer, timeline, formatting] as [NSView] { content.addSubview(view) }
        window.contentView = content
        TextEditingFocus.addFormattingRegion(formatting)
        viewer.layout()
        timeline.layoutSubtreeIfNeeded()
        FocusVisibility.reset(window)
        TextEditingFocus.clearPendingPress()
        sync()
    }

    func close() {
        TextEditingFocus.removeFormattingRegion(formatting)
        window.close()
    }

    var composition: Composition { session.composition! }

    func sync() {
        viewer.projectDidChange(session.project)
        timeline.projectDidChange(session.project)
    }

    // MARK: Pointer presses, as the app dispatches them

    func mouseEvent(_ type: NSEvent.EventType, window point: CGPoint, clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                           eventNumber: 0, clickCount: clicks, pressure: 1)!
    }

    /// The event monitor's step for a press at `point` (window coordinates).
    func willPress(window point: CGPoint) {
        _ = WindowInput.willDispatch(mouseEvent(.leftMouseDown, window: point), in: window)
    }

    /// A key through the event monitor's step, then as AppKit routes it from the first responder.
    @discardableResult
    func key(_ characters: String, code: UInt16, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                                     context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        _ = WindowInput.willDispatch(event, in: window)
        return event
    }

    /// A click on the picture at composition point `p`: the monitor's step, the window giving the
    /// overlay focus, then the viewer's own handling.
    func clickViewer(_ p: Vec2, clicks: Int = 1) {
        let inOverlay = viewer.controller.mapping.view(p)
        willPress(window: viewer.overlay.convert(inOverlay, to: nil))
        // AppKit gives a clicked view that accepts focus the first responder before its mouseDown.
        window.makeFirstResponder(viewer.overlay)
        viewer.controller.mouseDown(PointerEvent(location: inOverlay, modifiers: [], clickCount: clicks))
        viewer.controller.mouseUp(PointerEvent(location: inOverlay, modifiers: [], clickCount: clicks))
    }

    /// The timeline point (input-view coordinates) of a layer row's name.
    func timelineRowPoint(_ row: Int) -> CGPoint {
        let span = timeline.metrics.rowSpan(row)
        return CGPoint(x: OutlineColumns.nameX + 30, y: (span.top + span.bottom) / 2)
    }

    /// A click on a timeline point (input-view coordinates), dispatched as the app does.
    func clickTimeline(_ point: CGPoint) {
        willPress(window: timeline.inputView.convert(point, to: nil))
        window.makeFirstResponder(timeline.inputView)
        let down = mouseEvent(.leftMouseDown, window: timeline.inputView.convert(point, to: nil))
        timeline.inputMouseDown(at: point, event: down)
        timeline.inputMouseUp(at: point, event: mouseEvent(.leftMouseUp, window: timeline.inputView.convert(point, to: nil)))
        sync()
    }

    func type(_ string: String) {
        viewer.textInput.insertText(string, replacementRange: NSRange(location: NSNotFound, length: 0))
    }
}
