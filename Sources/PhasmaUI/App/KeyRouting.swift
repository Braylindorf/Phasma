// OWNER: Interface workstream (A1). How a key press travels, written down once: AppKit offers every key
// to the menu bar before the focused view, so a menu item's key equivalent wins; its action goes up the
// responder chain from the focused view to the first object that answers it (the timeline or the
// viewer while focused, else `WorkspaceActions` at the end of the chain), which validates it first.
// Keys no menu item owns reach the focused view's `keyDown`. Tests and the self-test use this to drive
// keys exactly as the app receives them; the app itself relies on AppKit doing the same.
import AppKit

@MainActor
public enum KeyRouting {
    /// The menu item whose key equivalent `event` presses, searching every submenu (alternates included).
    public static func item(for event: NSEvent, in menu: NSMenu) -> NSMenuItem? {
        guard let typed = key(of: event) else { return nil }
        for item in menu.items {
            if let sub = item.submenu, let found = Self.item(for: event, in: sub) { return found }
            guard !item.keyEquivalent.isEmpty, let own = key(of: item) else { continue }
            if own == typed { return item }
        }
        return nil
    }

    /// The first responder from `responder` up its chain that answers `action` (as
    /// `NSApp.target(forAction:)` finds it in a window).
    public static func target(for action: Selector, from responder: NSResponder?) -> NSResponder? {
        var current = responder
        while let r = current {
            if r.responds(to: action) { return r }
            current = r.nextResponder
        }
        return nil
    }

    /// Sends a key down as AppKit would: the menu item it presses (when its target validates it), else
    /// `keyDown` on `responder`. Returns what took it: the menu item's action, or nil for `keyDown`.
    @discardableResult
    public static func send(_ event: NSEvent, to responder: NSResponder, menu: NSMenu) -> Selector? {
        if let item = item(for: event, in: menu), let action = item.action, let target = target(for: action, from: responder) {
            let enabled = (target as? NSMenuItemValidation)?.validateMenuItem(item) ?? true
            if enabled {
                _ = target.perform(action, with: item)
                return action
            }
            // A disabled item still takes the key (AppKit beeps); nothing reaches the view.
            return action
        }
        responder.keyDown(with: event)
        return nil
    }

    // MARK: Matching

    private struct Key: Equatable {
        var characters: String
        var modifiers: NSEvent.ModifierFlags.RawValue
    }

    private static let relevant: NSEvent.ModifierFlags = [.command, .option, .control, .shift]

    private static func key(of event: NSEvent) -> Key? {
        guard var characters = event.charactersIgnoringModifiers, !characters.isEmpty else { return nil }
        if characters == "\u{7F}" { characters = "\u{8}" } // the Delete key is a menu's backspace
        return normalized(characters, event.modifierFlags.intersection(relevant))
    }

    private static func key(of item: NSMenuItem) -> Key? {
        var modifiers = item.keyEquivalentModifierMask.intersection(relevant)
        let k = item.keyEquivalent
        if k.count == 1, k.lowercased() != k { modifiers.insert(.shift) } // a capital letter implies ⇧
        return normalized(k, modifiers)
    }

    /// Letters compare in lower case with ⇧ as a modifier; function keys compare with every modifier;
    /// other symbols carry ⇧ in the character itself ("}" is ⇧]), so ⇧ is left out of their match.
    private static func normalized(_ characters: String, _ modifiers: NSEvent.ModifierFlags) -> Key {
        var mods = modifiers
        let scalar = characters.unicodeScalars.first?.value ?? 0
        let isFunction = (0xF700...0xF8FF).contains(scalar) || scalar == 8
        let isLetter = characters.count == 1 && characters.lowercased() != characters.uppercased()
        if isLetter {
            if characters.lowercased() != characters { mods.insert(.shift) }
            return Key(characters: characters.lowercased(), modifiers: mods.rawValue)
        }
        if !isFunction && characters != " " { mods.remove(.shift) }
        return Key(characters: characters, modifiers: mods.rawValue)
    }
}
