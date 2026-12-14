// OWNER: Timeline workstream. A headless timeline for tests: a session that never opens a sound device, a
// panel laid out offscreen, and synthetic mouse and key events sent through the panel's input layer.
import AppKit
import Foundation
import PhasmaCore
import PhasmaEngine
@testable import PhasmaUI

@MainActor
final class TimelineHarness {
    let session: EditorSession
    let panel: TimelinePanelView
    /// The end of the responder chain, as in the window (the menu bar's commands land here).
    let actions: WorkspaceActions
    private static var sharedServices: EngineServices?
    static let menu = MainMenu.build()

    static func services() throws -> EngineServices {
        if let sharedServices { return sharedServices }
        let made = try EngineServices()
        sharedServices = made
        return made
    }

    init(_ composition: Composition? = TimelineDemo.makeComposition(), size: CGSize = CGSize(width: 1500, height: 560)) throws {
        session = EditorSession(services: try Self.services(), usesAudioDevice: false)
        if let composition { session.addComposition(composition) }
        panel = TimelinePanelView(session: session)
        actions = WorkspaceActions(session: session)
        panel.nextResponder = actions
        panel.rendersOffscreen = true
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.frame = CGRect(origin: .zero, size: size)
        panel.layoutSubtreeIfNeeded()
        sync()
    }

    var composition: Composition { session.composition! }

    /// What the host does after every edit.
    /// What the host does after every edit, and the observation hop that shows a reveal request.
    func sync() {
        panel.projectDidChange(session.project)
        panel.followRevealRequest()
    }

    func layer(_ name: String) -> Layer { composition.layers.first { $0.name == name }! }

    func row(of layerName: String, path: PropertyPath? = nil) -> Int? {
        let id = layer(layerName).id
        return panel.rows.firstIndex { $0.layerID == id && (path == nil ? $0.kind == .layer : ($0.kind == .property && $0.path == path!)) }
    }

    /// Opens `layerName`'s Transform group so its properties have rows.
    func openTransform(_ layerName: String) {
        let id = layer(layerName).id
        panel.outline.expandedLayers.insert(id)
        panel.outline.expandedGroups.insert(GroupKey(layerID: id, path: PropertyPath(["transform"])))
        panel.outlineDidChange()
    }

    // MARK: Coordinates (input-view points: panel x, canvas y)

    func timePoint(_ time: MediaTime, row: Int) -> CGPoint {
        let span = panel.metrics.rowSpan(row)
        return CGPoint(x: panel.timeFrame.minX + panel.metrics.x(for: time), y: (span.top + span.bottom) / 2)
    }

    func rulerPoint(_ time: MediaTime) -> CGPoint {
        CGPoint(x: panel.timeFrame.minX + panel.metrics.x(for: time), y: Theme.Timeline.rulerHeight - 12)
    }

    func outlinePoint(x: CGFloat, row: Int) -> CGPoint {
        let span = panel.metrics.rowSpan(row)
        return CGPoint(x: x, y: (span.top + span.bottom) / 2)
    }

    /// The comp time of a key of `layerName`'s property.
    func keyTime(_ layerName: String, _ path: PropertyPath, _ index: Int) -> MediaTime {
        let layer = layer(layerName)
        return layer.startTime + layer.property(at: path)!.keyframes[index].time
    }

    // MARK: Events

    func mouseEvent(_ type: NSEvent.EventType, _ point: CGPoint, flags: NSEvent.ModifierFlags = [], clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                           eventNumber: 0, clickCount: clicks, pressure: 1)!
    }

    func press(_ point: CGPoint, flags: NSEvent.ModifierFlags = [], clicks: Int = 1) {
        panel.inputMouseDown(at: point, event: mouseEvent(.leftMouseDown, point, flags: flags, clicks: clicks))
    }

    func move(_ point: CGPoint, flags: NSEvent.ModifierFlags = []) {
        panel.inputMouseDragged(to: point, event: mouseEvent(.leftMouseDragged, point, flags: flags))
    }

    func release(_ point: CGPoint, flags: NSEvent.ModifierFlags = []) {
        panel.inputMouseUp(at: point, event: mouseEvent(.leftMouseUp, point, flags: flags))
        sync()
    }

    func click(_ point: CGPoint, flags: NSEvent.ModifierFlags = [], clicks: Int = 1) {
        press(point, flags: flags, clicks: clicks)
        release(point, flags: flags)
    }

    /// A drag in steps (each a mouse move), then release.
    func drag(from a: CGPoint, to b: CGPoint, flags: NSEvent.ModifierFlags = [], steps: Int = 6, releaseFlags: NSEvent.ModifierFlags? = nil) {
        press(a, flags: flags)
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            move(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), flags: flags)
        }
        release(b, flags: releaseFlags ?? flags)
    }

    /// Sends a key as the app receives it with the timeline focused: the menu bar's key equivalent
    /// first (through the responder chain from the input layer), else the input layer's `keyDown`.
    /// `code` is the virtual key code; `characters` what it types. Returns the menu action that took it.
    @discardableResult
    func key(_ characters: String, code: UInt16 = 0, flags: NSEvent.ModifierFlags = []) -> Selector? {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                     characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        let action = KeyRouting.send(event, to: panel.inputView, menu: Self.menu)
        sync()
        return action
    }

    /// A function key's character (F9, ⇧F3…), as AppKit reports it.
    static func function(_ key: Int) -> String { String(Character(UnicodeScalar(UInt32(key))!)) }

    static let keyCodes: [String: UInt16] = ["p": 35, "s": 1, "r": 15, "t": 17, "a": 0, "u": 32, "e": 14, "m": 46, "l": 37, "f": 3,
                                             "j": 38, "k": 40, "b": 11, "n": 45, "[": 33, "]": 30, ";": 41, "=": 24, "-": 27]

    func letter(_ c: String, flags: NSEvent.ModifierFlags = []) { key(flags.contains(.shift) ? c.uppercased() : c, code: Self.keyCodes[c] ?? 0, flags: flags) }

    func seconds(_ s: Double) -> MediaTime { composition.frameRate.round(MediaTime(seconds: s)) }
    func frames(_ n: Int) -> MediaTime { composition.frameRate.time(ofFrame: n) }
}
