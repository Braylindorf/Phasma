// OWNER: Shell workstream. Whether keyboard focus rings show in a window — the app's version of CSS
// `:focus-visible`. A focused control is still focused after a click (its selection tint and the active
// panel's underline say so), but its ring shows only once the person navigates with the keyboard: Tab,
// ⇧Tab, ⌃Tab, or an arrow key that moves focus between rows or controls. A pointer press hides the rings
// again, even when the press leaves focus where it was. Typing, caret arrows and playhead shortcuts
// leave the mode as it is. With VoiceOver on, rings always show (its cursor moves focus without keys).
//
// One state per window, shared by AppKit and SwiftUI: AppKit views that draw a ring ask
// `FocusVisibility.showsRing(for:)` (in `drawFocusRingMask` or their own drawing) and redraw on
// `FocusVisibility.didChange`; SwiftUI views can read `FocusVisibility.of(window).showsFocusRing`, which
// is observable and changes only at those transitions (never per frame). Native text fields keep the
// system's ring while they are being typed in, as macOS does.
import AppKit
import Observation

@MainActor @Observable
public final class FocusVisibility {
    /// True once keyboard navigation has moved focus in this window, until the next pointer press.
    public private(set) var showsFocusRing = false

    @ObservationIgnored private weak var window: NSWindow?
    /// The key being dispatched now (cleared on the next main-queue turn), so a view that moves focus
    /// can tell a key from a click.
    @ObservationIgnored private var keyInFlight: (code: UInt16, generation: Int)?
    @ObservationIgnored private var generation = 0

    private init(window: NSWindow) { self.window = window }

    /// Posted with the window as the object when its rings appear or disappear.
    public static let didChange = Notification.Name("PhasmaFocusVisibilityDidChange")

    private static let states = NSMapTable<NSWindow, FocusVisibility>.weakToStrongObjects()

    /// The state for `window`.
    public static func of(_ window: NSWindow) -> FocusVisibility {
        if let existing = states.object(forKey: window) { return existing }
        let made = FocusVisibility(window: window)
        states.setObject(made, forKey: window)
        return made
    }

    /// Whether rings show in `window` now.
    public static func showsRing(in window: NSWindow?) -> Bool {
        guard let window else { return false }
        return of(window).showsFocusRing || NSWorkspace.shared.isVoiceOverEnabled
    }

    /// Whether `view` should draw its focus ring now: it has focus and rings show in its window.
    public static func showsRing(for view: NSView) -> Bool {
        guard let window = view.window, window.firstResponder === view else { return false }
        return showsRing(in: window)
    }

    // MARK: What changes it

    /// A pointer press in `window` (before it is dispatched): rings hide.
    public static func pointerPressed(in window: NSWindow) { of(window).set(false) }

    /// Keyboard navigation moved focus in `window` (a view moving focus between its rows calls this).
    public static func keyboardMovedFocus(in window: NSWindow) { of(window).set(true) }

    /// A key about to be dispatched in `window`: Tab, ⇧Tab and ⌃Tab move focus between controls.
    public static func keyWillDispatch(_ event: NSEvent, in window: NSWindow) {
        let state = of(window)
        state.generation += 1
        let mine = state.generation
        state.keyInFlight = (event.keyCode, mine)
        DispatchQueue.main.async { [weak state] in
            MainActor.assumeIsolated { if state?.keyInFlight?.generation == mine { state?.keyInFlight = nil } }
        }
        let mods = event.modifierFlags.intersection([.command, .option])
        guard event.keyCode == KeyCode.tab, mods.isEmpty else { return }
        // Tab typed into text (the viewer's in-place text, a script editor) moves nothing.
        let responder = window.firstResponder
        if let text = responder as? NSTextView, !text.isFieldEditor, !event.modifierFlags.contains(.control) { return }
        if (responder as? TypingResponder)?.isTyping == true { return }
        state.set(true)
    }

    /// True while an arrow key is being dispatched in `window` (a view's focus move is the keyboard's).
    public static func isDispatchingArrowKey(in window: NSWindow?) -> Bool {
        guard let window, let code = of(window).keyInFlight?.code else { return false }
        return KeyCode.arrows.contains(code)
    }

    /// Back to the launch state (tests).
    static func reset(_ window: NSWindow) {
        let state = of(window)
        state.keyInFlight = nil
        state.set(false)
    }

    private func set(_ shows: Bool) {
        guard shows != showsFocusRing else { return }
        showsFocusRing = shows
        guard let window else { return }
        if let view = window.firstResponder as? NSView {
            view.noteFocusRingMaskChanged()
            view.needsDisplay = true
            // A field being typed in: the field draws the ring, not its editor.
            if let field = (view as? NSText)?.delegate as? NSView { field.noteFocusRingMaskChanged() }
        }
        NotificationCenter.default.post(name: Self.didChange, object: window)
    }

    private enum KeyCode {
        static let tab: UInt16 = 48
        static let arrows: Set<UInt16> = [123, 124, 125, 126]
    }
}

/// Every key press and pointer press in the app, seen once before AppKit dispatches it (one local
/// event monitor, installed at launch): pointer presses hide focus rings and commit text edited in
/// the viewer when they land elsewhere (`TextEditingFocus`); keys may reveal focus rings, and plain
/// keys go to whatever is being typed in (`TypingKeys`). Tests call `willDispatch` directly.
@MainActor
enum WindowInput {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
            willDispatch(event, in: event.window)
        }
    }

    /// What happens before `event` is dispatched in `window`; returns the event to dispatch, or nil
    /// when it was handled here.
    static func willDispatch(_ event: NSEvent, in window: NSWindow?) -> NSEvent? {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            guard let window else { return event }
            FocusVisibility.pointerPressed(in: window)
            TextEditingFocus.pointerWillPress(at: event.locationInWindow, in: window)
            return event
        case .keyDown:
            if let window = window ?? NSApp?.keyWindow { FocusVisibility.keyWillDispatch(event, in: window) }
            return TypingKeys.handle(event)
        default:
            return event
        }
    }
}
