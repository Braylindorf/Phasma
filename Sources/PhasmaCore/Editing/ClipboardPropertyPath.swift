import Foundation

/// A portable counterpart to an id-based path, used when a pasted layer has its own instances.
enum ClipboardPropertyPath: Hashable, Codable, Sendable {
    case mask(Int, String)
    case effect(String, Int, String)
    case shape([Int], [String], String)
    case text(Int, Int?, String)

    init?(matching path: PropertyPath, in layer: Layer) {
        let c = path.components
        guard let group = c.first, let name = c.last else { return nil }
        switch group {
        case "masks":
            guard c.count == 3, let index = layer.masks.firstIndex(where: { $0.id.uuidString == c[1] }) else { return nil }
            self = .mask(index, name)
        case "effects":
            guard c.count == 3, let index = layer.effects.firstIndex(where: { $0.id.uuidString == c[1] }) else { return nil }
            let type = layer.effects[index].typeID
            let occurrence = layer.effects[..<index].count { $0.typeID == type }
            self = .effect(type, occurrence, name)
        case "contents":
            guard c.count >= 3, var items = layer.source.shape?.contents else { return nil }
            var indices: [Int] = [], types: [String] = []
            for id in c.dropFirst().dropLast() {
                guard let index = items.firstIndex(where: { $0.id.uuidString == id }) else { return nil }
                let item = items[index]
                indices.append(index)
                types.append(item.unrecognizedTypeID ?? item.type.rawValue)
                items = item.items
            }
            self = .shape(indices, types, name)
        case "text":
            guard c.count == 4 || c.count == 6, c[1] == "animators", let data = layer.source.text,
                  let index = data.animators.firstIndex(where: { $0.id.uuidString == c[2] }) else { return nil }
            if c.count == 4 { self = .text(index, nil, name) }
            else {
                guard c[3] == "selectors",
                      let selector = data.animators[index].selectors.firstIndex(where: { $0.id.uuidString == c[4] }) else { return nil }
                self = .text(index, selector, name)
            }
        default: return nil
        }
    }

    func path(in layer: Layer) -> PropertyPath? {
        switch self {
        case .mask(let index, let name):
            guard layer.masks.indices.contains(index) else { return nil }
            return PropertyPath(["masks"]).appending(layer.masks[index].id).appending(name)
        case .effect(let type, let occurrence, let name):
            let effects = layer.effects.filter { $0.typeID == type }
            guard effects.indices.contains(occurrence) else { return nil }
            return PropertyPath(["effects"]).appending(effects[occurrence].id).appending(name)
        case .shape(let indices, let types, let name):
            guard indices.count == types.count, var items = layer.source.shape?.contents else { return nil }
            var result = PropertyPath(["contents"])
            for (index, type) in zip(indices, types) {
                guard items.indices.contains(index) else { return nil }
                let item = items[index]
                guard (item.unrecognizedTypeID ?? item.type.rawValue) == type else { return nil }
                result = result.appending(item.id)
                items = item.items
            }
            return result.appending(name)
        case .text(let index, let selector, let name):
            guard let data = layer.source.text, data.animators.indices.contains(index) else { return nil }
            let animator = data.animators[index]
            let base = PropertyPath(["text", "animators"]).appending(animator.id)
            guard let selector else { return base.appending(name) }
            guard animator.selectors.indices.contains(selector) else { return nil }
            return base.appending("selectors").appending(animator.selectors[selector].id).appending(name)
        }
    }
}
