// OWNER: Timeline workstream (B1). Text on a path in the outline: Core's property tree gives the Path
// Options group (with First and Last Margin) only once a path is chosen. The timeline always shows the
// group on a text layer, as After Effects does, with a Path row (a menu of the layer's masks; None
// takes the text off its path) and — once on a path — the Reverse Path, Perpendicular To Path and
// Force Alignment switches before the margins. These rows aren't animatable properties: their values
// come from `TextPathOptions` and edits go through `session.editComposition`.
import AppKit
import PhasmaCore

enum TextPathRows {
    static let group = PropertyPath(["text", "pathOptions"])
    static let path = group.appending("path")
    static let reversed = group.appending("reversePath")
    static let perpendicular = group.appending("perpendicularToPath")
    static let forcesAlignment = group.appending("forceAlignment")

    static let switches: [(path: PropertyPath, name: String)] = [
        (reversed, "Reverse Path"), (perpendicular, "Perpendicular To Path"), (forcesAlignment, "Force Alignment"),
    ]

    static func isOption(_ path: PropertyPath) -> Bool {
        path == Self.path || switches.contains { $0.path == path }
    }

    /// The Path row's spec: a choice of None and the layer's masks, in order.
    static func pathSpec(for layer: Layer) -> PropertySpec {
        var spec = PropertySpec.choice("path", "Path", ["None"] + layer.masks.map(\.name))
        spec.isAnimatable = false
        return spec
    }

    static func switchSpec(_ id: String, _ name: String) -> PropertySpec {
        var spec = PropertySpec.toggle(id, name, default: false)
        spec.isAnimatable = false
        return spec
    }

    /// The tree with the Path Options rows a text layer shows.
    static func adding(to tree: [PropertyNode], for layer: Layer) -> [PropertyNode] {
        guard case .text(let data) = layer.source else { return tree }
        return tree.map { node in
            guard node.path == PropertyPath(["text"]) else { return node }
            var text = node
            var options = text.children.first { $0.path == group } ?? PropertyNode(path: group, name: "Path Options")
            var rows = [PropertyNode(path: path, name: "Path", content: .property(pathSpec(for: layer)))]
            if data.pathOptions != nil {
                rows += switches.map { PropertyNode(path: $0.path, name: $0.name, content: .property(switchSpec($0.path.last ?? "", $0.name))) }
            }
            options.children = rows + options.children
            if let index = text.children.firstIndex(where: { $0.path == group }) {
                text.children[index] = options
            } else {
                text.children.insert(options, at: min(1, text.children.count))
            }
            return text
        }
    }

    /// What a Path Options row shows.
    static func value(of path: PropertyPath, in layer: Layer) -> PropertyValue? {
        guard case .text(let data) = layer.source else { return nil }
        let options = data.pathOptions
        switch path {
        case Self.path:
            let index = options.flatMap { o in layer.masks.firstIndex { $0.id == o.maskID } }.map { $0 + 1 } ?? 0
            return .choice(index)
        case reversed: return .bool(options?.isReversed ?? false)
        case perpendicular: return .bool(options?.isPerpendicular ?? true)
        case forcesAlignment: return .bool(options?.forcesAlignment ?? false)
        default: return nil
        }
    }

    /// Applies a Path Options row's new value to a text layer.
    static func set(_ value: PropertyValue, of path: PropertyPath, in layer: inout Layer) {
        guard case .text(var data) = layer.source else { return }
        switch path {
        case Self.path:
            let index = value.choice ?? 0
            if index > 0, layer.masks.indices.contains(index - 1) {
                let mask = layer.masks[index - 1].id
                if data.pathOptions == nil { data.pathOptions = TextPathOptions(maskID: mask) } else { data.pathOptions?.maskID = mask }
            } else {
                data.pathOptions = nil
            }
        case reversed: data.pathOptions?.isReversed = value.bool ?? false
        case perpendicular: data.pathOptions?.isPerpendicular = value.bool ?? true
        case forcesAlignment: data.pathOptions?.forcesAlignment = value.bool ?? false
        default: return
        }
        layer.source = .text(data)
    }
}

extension TimelinePanelView {
    /// A click on a Path Options row's control: the Path menu or a switch. True when it was one.
    func handlePathOptionClick(row index: Int, at point: CGPoint) -> Bool {
        let row = rows[index]
        guard TextPathRows.isOption(row.path), let layer = layer(of: row), let current = TextPathRows.value(of: row.path, in: layer) else { return false }
        let layerID = layer.id
        func set(_ value: PropertyValue, _ name: String) {
            session.editComposition(name) { $0.updateLayer(layerID) { TextPathRows.set(value, of: row.path, in: &$0) } }
        }
        if row.path == TextPathRows.path {
            let menu = NSMenu()
            for (i, name) in (["None"] + layer.masks.map(\.name)).enumerated() {
                let item = MenuAction.item(name) { set(.choice(i), i == 0 ? "Remove Text Path" : "Set Text Path") }
                item.state = current.choice == i ? .on : .off
                menu.addItem(item)
            }
            popUp(menu, at: point)
        } else {
            set(.bool(!(current.bool ?? false)), "Change \(row.name)")
        }
        return true
    }
}
