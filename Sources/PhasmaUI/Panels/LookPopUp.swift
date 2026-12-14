// OWNER: Interface workstream (U2, Round 5B). The Look row's popup: a plain pop-up button listing an
// effect's looks, each with its one-line summary as the help on its menu item, and "Custom" (first,
// with a separator) while the values match no look. Choosing a look calls `choose` (one undoable
// edit, the session's); choosing the look already shown, or Custom, does nothing.
import AppKit
import SwiftUI

struct LookPopUp: NSViewRepresentable {
    var looks: [EffectLook]
    /// The look the values match, or nil ("Custom").
    var current: String?
    var choose: (EffectLook) -> Void

    static let customTitle = "Custom"

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.controlSize = .small
        button.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        button.target = context.coordinator
        button.action = #selector(Coordinator.chose(_:))
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.parent = self
        Self.fill(button, looks: looks, current: current)
    }

    /// Puts the items in `button` (rebuilt only when what they say changed) and selects the current one.
    static func fill(_ button: NSPopUpButton, looks: [EffectLook], current: String?) {
        let wanted = (current == nil ? [customTitle, "-"] : []) + looks.map(\.name)
        let have = button.itemArray.map { $0.isSeparatorItem ? "-" : $0.title }
        if wanted != have || zip(button.itemArray.filter { !$0.isSeparatorItem && $0.title != customTitle }, looks).contains(where: { $0.toolTip != $1.summary }) {
            button.removeAllItems()
            let menu = button.menu ?? NSMenu()
            if current == nil {
                let custom = NSMenuItem(title: customTitle, action: nil, keyEquivalent: "")
                custom.toolTip = "The values match no look: they are your own."
                menu.addItem(custom)
                menu.addItem(.separator())
            }
            for look in looks {
                let item = NSMenuItem(title: look.name, action: nil, keyEquivalent: "")
                item.toolTip = look.summary
                item.representedObject = look.name
                menu.addItem(item)
            }
            if button.menu !== menu { button.menu = menu }
        }
        let title = current ?? customTitle
        if button.titleOfSelectedItem != title { button.selectItem(withTitle: title) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor final class Coordinator: NSObject {
        var parent: LookPopUp
        init(parent: LookPopUp) { self.parent = parent }

        @objc func chose(_ sender: NSPopUpButton) {
            guard let name = sender.selectedItem?.representedObject as? String, name != parent.current,
                  let look = parent.looks.first(where: { $0.name == name }) else { return }
            parent.choose(look)
        }
    }
}
